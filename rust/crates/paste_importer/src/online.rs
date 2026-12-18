use anyhow::{Result, anyhow};
use paste_model::{Author, Item, ItemType};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::{LazyLock, OnceLock};
use std::time::Duration;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EnrichedMetadata {
    pub title: Option<String>,
    pub authors: Vec<Author>,
    pub year: Option<i32>,
    pub venue: Option<String>,
    pub doi: Option<String>,
    pub arxiv_id: Option<String>,
    pub abstract_text: Option<String>,
    pub url: Option<String>,
    pub item_type: Option<ItemType>,
}

impl EnrichedMetadata {
    pub fn apply_to(&self, item: &mut Item) {
        if let Some(ref t) = self.title {
            if !t.trim().is_empty() {
                item.title = t.trim().to_string();
            }
        }
        if !self.authors.is_empty() {
            item.authors = self.authors.clone();
        }
        if self.year.is_some() {
            item.year = self.year;
        }
        if let Some(ref v) = self.venue {
            if !v.trim().is_empty() {
                item.venue = v.trim().to_string();
            }
        }
        if self.doi.is_some() {
            item.doi = self.doi.clone();
        }
        if self.arxiv_id.is_some() {
            item.arxiv_id = self.arxiv_id.clone();
        }
        if let Some(ref abs) = self.abstract_text {
            if !abs.trim().is_empty() {
                item.abstract_text = abs.trim().to_string();
            }
        }
        if self.url.is_some() {
            item.url = self.url.clone();
        }
        if let Some(ty) = self.item_type {
            item.item_type = ty;
        }
        item.citekey = item.generate_citekey();
    }
}

fn http_client() -> Result<reqwest::blocking::Client> {
    static CLIENT: OnceLock<reqwest::blocking::Client> = OnceLock::new();
    if let Some(client) = CLIENT.get() {
        return Ok(client.clone());
    }
    let client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(3))
        .timeout(Duration::from_secs(5))
        .user_agent("PasteAcademicReader/0.2")
        .build()?;
    Ok(CLIENT.get_or_init(|| client).clone())
}

/// Fetch authoritative paper metadata from Crossref by DOI.
pub fn fetch_by_doi(doi: &str) -> Result<EnrichedMetadata> {
    if let Some(id) = arxiv_id(doi) {
        return fetch_by_arxiv(&id);
    }
    let cleaned = doi
        .trim()
        .trim_start_matches("https://doi.org/")
        .trim_start_matches("http://doi.org/")
        .trim_start_matches("doi:");
    let url = format!("https://api.crossref.org/works/{cleaned}");
    let resp = http_client()?.get(&url).send()?.error_for_status()?;
    let json: serde_json::Value = resp.json()?;
    let msg = json
        .get("message")
        .ok_or_else(|| anyhow!("missing Crossref message"))?;

    let title = msg
        .get("title")
        .and_then(|v| v.as_array())
        .and_then(|a| a.first())
        .and_then(|s| s.as_str())
        .map(|s| s.to_string());

    let authors = msg
        .get("author")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .map(|a| Author {
                    given: a
                        .get("given")
                        .and_then(|s| s.as_str())
                        .unwrap_or_default()
                        .to_string(),
                    family: a
                        .get("family")
                        .and_then(|s| s.as_str())
                        .unwrap_or_default()
                        .to_string(),
                })
                .filter(|a| !a.family.is_empty() || !a.given.is_empty())
                .collect()
        })
        .unwrap_or_default();

    let year = msg
        .get("published-print")
        .or_else(|| msg.get("published-online"))
        .or_else(|| msg.get("issued"))
        .and_then(|p| p.get("date-parts"))
        .and_then(|dp| dp.as_array())
        .and_then(|outer| outer.first())
        .and_then(|inner| inner.as_array())
        .and_then(|y| y.first())
        .and_then(|v| v.as_i64())
        .map(|y| y as i32);

    let venue = msg
        .get("container-title")
        .and_then(|v| v.as_array())
        .and_then(|a| a.first())
        .and_then(|s| s.as_str())
        .map(|s| s.to_string());

    let abstract_text = msg
        .get("abstract")
        .and_then(|s| s.as_str())
        .map(strip_xml_tags);

    let item_type = msg.get("type").and_then(|s| s.as_str()).map(|t| match t {
        "proceedings-article" => ItemType::Inproceedings,
        "book" | "monograph" => ItemType::Book,
        "posted-content" => ItemType::Preprint,
        "dissertation" => ItemType::Thesis,
        "report" => ItemType::Report,
        _ => ItemType::Article,
    });

    Ok(EnrichedMetadata {
        title,
        authors,
        year,
        venue,
        doi: Some(cleaned.to_string()),
        arxiv_id: None,
        abstract_text,
        url: msg.get("URL").and_then(|s| s.as_str()).map(str::to_string),
        item_type,
    })
}

pub fn arxiv_id(raw: &str) -> Option<String> {
    static ID: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
        r"(?i)^(?:arxiv:\s*|(?:https?://)?(?:www\.|export\.)?arxiv\.org/(?:abs|pdf|html)/|(?:(?:https?://)?doi\.org/|doi:\s*)?10\.48550/arxiv\.)?(\d{4}\.\d{4,5}|[a-z.-]+/\d{7})(v\d+)?(?:\.pdf)?(?:$|[?#])"
    ).unwrap()
    });
    ID.captures(raw.trim())
        .map(|c| format!("{}{}", &c[1], c.get(2).map_or("", |v| v.as_str())).to_ascii_lowercase())
}

pub fn fetch_by_arxiv(arxiv_id: &str) -> Result<EnrichedMetadata> {
    let id = self::arxiv_id(arxiv_id).ok_or_else(|| anyhow!("无效的 arXiv 编号"))?;
    let client = http_client()?;
    let page = client
        .get(format!("https://arxiv.org/abs/{id}"))
        .send()
        .and_then(|r| r.error_for_status()?.text());
    if let Ok(html) = page
        && let Some(meta) = parse_abstract_page(&id, &html)
    {
        return Ok(meta);
    }
    let xml = client
        .get("https://export.arxiv.org/api/query")
        .query(&[("id_list", &id)])
        .send()?
        .error_for_status()?
        .text()?;
    parse_atom(&id, &xml)
}

fn parse_abstract_page(id: &str, html: &str) -> Option<EnrichedMetadata> {
    static META: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"(?i)<meta\s+name="citation_([a-z_]+)"\s+content="([^"]*)""#).unwrap()
    });
    let mut meta = EnrichedMetadata {
        url: Some(format!("https://arxiv.org/abs/{id}")),
        arxiv_id: Some(id.to_owned()),
        venue: Some("arXiv".into()),
        item_type: Some(ItemType::Preprint),
        ..EnrichedMetadata::default()
    };
    for pair in META.captures_iter(html) {
        let v = collapse_ws(&html_unescape(&pair[2]));
        if v.is_empty() {
            continue;
        }
        match &pair[1] {
            "title" => meta.title = Some(v),
            "author" => {
                let (family, given) = v.split_once(',').unwrap_or((&v, ""));
                meta.authors.push(Author {
                    family: family.trim().into(),
                    given: given.trim().into(),
                });
            }
            "date" => meta.year = v.get(..4).and_then(|y| y.parse().ok()),
            "abstract" => meta.abstract_text = Some(v),
            "doi" => meta.doi = Some(v),
            _ => {}
        }
    }
    (meta.title.is_some() && !meta.authors.is_empty()).then_some(meta)
}

fn parse_atom(cleaned: &str, xml: &str) -> Result<EnrichedMetadata> {
    let entry_re = Regex::new(r"(?s)<entry>(.*?)</entry>")?;
    let entry = entry_re
        .captures(xml)
        .and_then(|c| c.get(1))
        .map(|m| m.as_str())
        .ok_or_else(|| anyhow!("no arXiv entry found for {cleaned}"))?;

    let title = capture_tag(entry, "title").map(|s| collapse_ws(&s));
    let abstract_text = capture_tag(entry, "summary").map(|s| collapse_ws(&s));
    let published = capture_tag(entry, "published");
    let year = published
        .as_deref()
        .and_then(|p| p.get(0..4))
        .and_then(|y| y.parse::<i32>().ok());

    let author_re = Regex::new(r"(?s)<author>\s*<name>(.*?)</name>")?;
    let authors: Vec<Author> = author_re
        .captures_iter(entry)
        .filter_map(|c| c.get(1).map(|m| m.as_str().trim()))
        .map(|full| {
            let parts: Vec<&str> = full.split_whitespace().collect();
            if parts.len() <= 1 {
                Author {
                    given: String::new(),
                    family: full.to_string(),
                }
            } else {
                Author {
                    given: parts[..parts.len() - 1].join(" "),
                    family: parts[parts.len() - 1].to_string(),
                }
            }
        })
        .collect();

    Ok(EnrichedMetadata {
        title,
        authors,
        year,
        venue: Some("arXiv".into()),
        doi: None,
        arxiv_id: Some(cleaned.to_string()),
        abstract_text,
        url: Some(format!("https://arxiv.org/abs/{cleaned}")),
        item_type: Some(ItemType::Preprint),
    })
}

fn capture_tag(xml: &str, tag: &str) -> Option<String> {
    let re = Regex::new(&format!(r"(?s)<{tag}[^>]*>(.*?)</{tag}>")).ok()?;
    re.captures(xml)
        .and_then(|c| c.get(1))
        .map(|m| html_unescape(m.as_str()))
}

fn strip_xml_tags(s: &str) -> String {
    let re = Regex::new(r"<[^>]+>").unwrap();
    collapse_ws(&html_unescape(&re.replace_all(s, " ")))
}

fn collapse_ws(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn html_unescape(s: &str) -> String {
    s.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_bare_arxiv_numbers_versions_and_viewer_links() {
        for input in [
            "https://arxiv.org/pdf/2007.03465v1.pdf?download=1#page=3",
            "arXiv:2007.03465v1",
            "2007.03465v1.pdf",
            "https://arxiv.org/abs/2007.03465v1",
        ] {
            assert_eq!(arxiv_id(input).as_deref(), Some("2007.03465v1"));
        }
        assert_eq!(
            arxiv_id("https://doi.org/10.48550/arXiv.2007.03465").as_deref(),
            Some("2007.03465")
        );
        assert!(arxiv_id("https://unrelated.example/pdf/2007.03465").is_none());
        assert!(arxiv_id("2007.03465&foo=1").is_none());
    }

    #[test]
    fn abstract_page_and_atom_extract_consistent_author_names() {
        let html = r#"<meta name="citation_title" content="A &amp; B"/>
            <meta name="citation_date" content="2020/07/06"/>
            <meta name="citation_author" content="Zhou, Boyu"/>
            <meta name="citation_author" content="Pan, Jie"/>
            <meta name="citation_abstract" content="Paper abstract."/>"#;
        let atom = r#"<feed><title>Query</title><entry>
           <title>A &amp; B</title><published>2020-07-06T05:43:47Z</published>
           <author><name>Boyu Zhou</name></author><author><name>Jie Pan</name></author>
           <summary>Paper abstract.</summary></entry></feed>"#;
        let id = "2007.03465";
        let page = parse_abstract_page(id, html).unwrap();
        let other = parse_atom(id, atom).unwrap();
        assert_eq!(page.title.as_deref(), Some("A & B"));
        assert_eq!(page.title, other.title);
        assert_eq!(page.authors, other.authors);
        assert_eq!(page.abstract_text, other.abstract_text);
        assert_eq!(page.year, other.year);
        assert!(parse_abstract_page(id, "not an arXiv page").is_none());
    }
}
