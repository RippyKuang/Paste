use anyhow::{Result, anyhow};
use paste_model::{Author, Item, ItemType};
use regex::Regex;
use serde::{Deserialize, Serialize};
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
    Ok(reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(12))
        .user_agent("PasteAcademicReader/0.1 (mailto:paste-reader@example.org)")
        .build()?)
}

/// Fetch authoritative paper metadata from Crossref by DOI.
pub fn fetch_by_doi(doi: &str) -> Result<EnrichedMetadata> {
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

/// Fetch paper metadata from arXiv Atom API by arXiv ID (e.g. `1706.03762` or `2006.11239v2`).
pub fn fetch_by_arxiv(arxiv_id: &str) -> Result<EnrichedMetadata> {
    let cleaned = arxiv_id
        .trim()
        .trim_start_matches("arXiv:")
        .trim_start_matches("https://arxiv.org/abs/")
        .trim_start_matches("https://arxiv.org/pdf/")
        .trim_end_matches(".pdf");
    let url = format!("https://export.arxiv.org/api/query?id_list={cleaned}");
    let xml = http_client()?.get(&url).send()?.error_for_status()?.text()?;

    let entry_re = Regex::new(r"(?s)<entry>(.*?)</entry>")?;
    let entry = entry_re
        .captures(&xml)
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
