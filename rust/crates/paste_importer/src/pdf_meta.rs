use anyhow::Result;
use lopdf::{Document, Object};
use paste_model::{Author, PageMetrics};
use regex::Regex;
use std::sync::OnceLock;

#[derive(Debug, Clone, Default)]
pub struct PdfInspectResult {
    pub title: Option<String>,
    pub authors: Vec<Author>,
    pub year: Option<i32>,
    pub detected_doi: Option<String>,
    pub detected_arxiv_id: Option<String>,
    pub pages: Vec<PageMetrics>,
    pub extracted_page_texts: Vec<(u32, String)>,
}

fn doi_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"(?i)\b(10\.\d{4,9}/[-._;()/:A-Z0-9]+)").unwrap())
}

fn arxiv_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)arXiv[:\s]+(\d{4}\.\d{4,5}(?:v\d+)?|[a-z-]+(?:\.[A-Z]{2})?/\d{7})")
            .unwrap()
    })
}

/// Inspect PDF bytes locally without external dependencies:
/// extracts Info dict title/author, per-page dimensions in `pt`, and scans early pages for DOI/arXiv IDs.
pub fn inspect_pdf_bytes(bytes: &[u8]) -> Result<PdfInspectResult> {
    let doc = Document::load_mem(bytes)?;
    let mut res = PdfInspectResult::default();

    // 1. Info dictionary metadata
    if let Ok(info_ref) = doc.trailer.get(b"Info") {
        if let Ok(info_dict) = resolve_dict(&doc, info_ref) {
            if let Ok(t) = info_dict.get(b"Title") {
                if let Some(s) = decode_pdf_string(t) {
                    let trimmed = s.trim();
                    if !trimmed.is_empty()
                        && !trimmed.eq_ignore_ascii_case("untitled")
                        && !trimmed.to_lowercase().ends_with(".pdf")
                        && crate::online::arxiv_id(trimmed).is_none()
                    {
                        res.title = Some(trimmed.to_string());
                    }
                }
            }
            if let Ok(a) = info_dict.get(b"Author") {
                if let Some(s) = decode_pdf_string(a) {
                    res.authors = split_authors(&s);
                }
            }
        }
    }
    if let Ok(catalog) = doc.catalog()
        && let Ok(metadata) = catalog.get(b"Metadata")
        && let Ok((_, object)) = doc.dereference(metadata)
        && let Ok(stream) = object.as_stream()
        && let Ok(data) = stream.get_plain_content()
        && let Ok(xml) = std::str::from_utf8(&data)
    {
        read_xmp(xml, &mut res);
    }

    // 2. Page dimensions (MediaBox / CropBox)
    let pages = doc.get_pages();
    for (idx, (&page_num, &page_id)) in pages.iter().enumerate() {
        let (w, h) = extract_page_size(&doc, page_id).unwrap_or((595.0, 842.0));
        res.pages.push(PageMetrics {
            page_index: idx as u32,
            width_pt: w,
            height_pt: h,
        });

        // Keep the first font runs separate for the title and byline. Skip
        // unsupported fonts instead of discarding the entire page of text.
        if idx < 5 {
            let chunks: Vec<_> = doc
                .extract_text_chunks(&[page_num])
                .into_iter()
                .flatten()
                .collect();
            let text = chunks.concat();
            if idx == 0 {
                read_front_matter(&chunks, &text, &mut res);
            }
            if !text.trim().is_empty() {
                res.extracted_page_texts.push((idx as u32, text));
            }
        }
    }

    Ok(res)
}

fn read_xmp(xml: &str, res: &mut PdfInspectResult) {
    let Ok(doc) = roxmltree::Document::parse(xml) else {
        return;
    };
    for node in doc.descendants().filter(|node| node.is_element()) {
        match node.tag_name().name() {
            "title" if res.title.is_none() => {
                res.title = node
                    .descendants()
                    .filter_map(|n| n.is_text().then(|| n.text()).flatten())
                    .map(str::trim)
                    .find(|s| {
                        !s.is_empty()
                            && !s.eq_ignore_ascii_case("untitled")
                            && !s.to_ascii_lowercase().ends_with(".pdf")
                            && crate::online::arxiv_id(s).is_none()
                    })
                    .map(str::to_owned);
            }
            "creator" if res.authors.is_empty() => {
                for name in node
                    .descendants()
                    .filter(|n| n.tag_name().name() == "li")
                    .filter_map(|n| n.text())
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    if let Some((family, given)) = name.split_once(',')
                        && !given.contains(',')
                    {
                        res.authors.push(Author {
                            family: family.trim().into(),
                            given: given.trim().into(),
                        });
                    } else {
                        res.authors.extend(split_authors(name));
                    }
                }
            }
            "doi" | "DOI" | "identifier" if res.detected_doi.is_none() => {
                res.detected_doi = node
                    .text()
                    .and_then(|s| doi_regex().find(s))
                    .map(|m| m.as_str().to_owned());
            }
            "publicationDate" => {
                res.year = node
                    .text()
                    .and_then(|s| s.get(..4))
                    .and_then(|y| y.parse().ok())
            }
            _ => {}
        }
    }
}

fn read_front_matter(chunks: &[String], text: &str, res: &mut PdfInspectResult) {
    let lower = text.to_ascii_lowercase();
    let front = lower.split("references").next().unwrap_or_default();
    if let Some(cap) = arxiv_regex().captures(front) {
        res.detected_arxiv_id = Some(cap[1].to_string());
        let rest = &front[cap.get(0).unwrap().end()..];
        res.year = res.year.or_else(|| {
            rest.chars()
                .take(60)
                .collect::<String>()
                .split_whitespace()
                .find_map(|w| w.parse::<i32>().ok().filter(|y| (1991..=2100).contains(y)))
        });
    }
    if res.detected_doi.is_none()
        && let Some(cap) = doi_regex().captures(&text[..front.len()])
    {
        res.detected_doi = Some(
            cap[1]
                .trim_end_matches(['.', ',', ';', ')', ']', '}'])
                .to_string(),
        );
    }
    if res.title.is_some() && !res.authors.is_empty() {
        return;
    }
    // Several publishers leave the PDF Info dictionary empty. Only trust a
    // title/byline pair close to an abstract, with a plausible list of names.
    let lines: Vec<_> = chunks
        .iter()
        .flat_map(|s| s.lines())
        .map(str::trim)
        .filter(|s| {
            !s.is_empty()
                && !s.chars().all(|c| c.is_ascii_digit())
                && !s.to_ascii_lowercase().starts_with("arxiv:")
        })
        .take(10)
        .collect();
    let Some(end) = lines
        .iter()
        .position(|s| s.to_ascii_lowercase().starts_with("abstract"))
    else {
        return;
    };
    for n in 1..end.min(4) {
        let byline = lines[n];
        if byline.len() > 600 || byline.contains(['@', ':', '(', '/']) {
            continue;
        }
        let names = byline
            .replace(", and ", ", ")
            .replace(" and ", ", ")
            .replace(';', ",");
        let names: Vec<_> = names.split(',').map(str::trim).collect();
        if !names.iter().all(|name| {
            let words: Vec<_> = name.split_whitespace().collect();
            (2..=5).contains(&words.len())
                && words.iter().all(|word| {
                    word.starts_with(char::is_uppercase)
                        && word
                            .chars()
                            .all(|c| c.is_alphabetic() || ".-’'".contains(c))
                })
        }) {
            continue;
        }
        if names.len() == 1 && n + 1 != end {
            continue;
        }
        let title = lines[..n]
            .join(" ")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        if !(10..=450).contains(&title.len()) || title.contains('@') {
            continue;
        }
        res.title.get_or_insert(title);
        if res.authors.is_empty() {
            res.authors = split_authors(&names.join(";"));
        }
        break;
    }
}

fn resolve_dict<'a>(doc: &'a Document, obj: &'a Object) -> Result<&'a lopdf::Dictionary> {
    match obj {
        Object::Reference(id) => Ok(doc.get_object(*id)?.as_dict()?),
        Object::Dictionary(d) => Ok(d),
        _ => anyhow::bail!("not a dictionary"),
    }
}

fn decode_pdf_string(obj: &Object) -> Option<String> {
    match obj {
        Object::String(bytes, _) => {
            if bytes.len() >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
                let u16s: Vec<u16> = bytes[2..]
                    .chunks_exact(2)
                    .map(|c| u16::from_be_bytes([c[0], c[1]]))
                    .collect();
                Some(String::from_utf16_lossy(&u16s))
            } else {
                Some(String::from_utf8_lossy(bytes).to_string())
            }
        }
        _ => None,
    }
}

fn extract_page_size(doc: &Document, page_id: lopdf::ObjectId) -> Option<(f32, f32)> {
    let mut current_id = Some(page_id);
    let mut depth = 0;
    while let Some(oid) = current_id {
        if depth > 16 {
            break;
        }
        depth += 1;
        let dict = doc.get_object(oid).ok()?.as_dict().ok()?;
        for key in [b"CropBox".as_slice(), b"MediaBox".as_slice()] {
            if let Ok(box_obj) = dict.get(key) {
                let resolved = match box_obj {
                    Object::Reference(r) => doc.get_object(*r).ok()?,
                    other => other,
                };
                if let Ok(arr) = resolved.as_array() {
                    if arr.len() == 4 {
                        let x0 = obj_f32(&arr[0])?;
                        let y0 = obj_f32(&arr[1])?;
                        let x1 = obj_f32(&arr[2])?;
                        let y1 = obj_f32(&arr[3])?;
                        let mut w = (x1 - x0).abs();
                        let mut h = (y1 - y0).abs();
                        if let Ok(rot) = dict.get(b"Rotate").and_then(|o| o.as_i64()) {
                            if rot % 180 != 0 {
                                std::mem::swap(&mut w, &mut h);
                            }
                        }
                        if w > 10.0 && h > 10.0 {
                            return Some((w, h));
                        }
                    }
                }
            }
        }
        current_id = dict.get(b"Parent").ok().and_then(|o| o.as_reference().ok());
    }
    None
}

fn obj_f32(obj: &Object) -> Option<f32> {
    match obj {
        Object::Real(f) => Some(*f),
        Object::Integer(i) => Some(*i as f32),
        _ => None,
    }
}

pub fn split_authors(raw: &str) -> Vec<Author> {
    let sep = if raw.contains(';') {
        ';'
    } else if raw.contains(" and ") {
        '\x1F'
    } else {
        ','
    };
    let normalized = if sep == '\x1F' {
        raw.replace(" and ", "\x1F")
    } else {
        raw.to_string()
    };
    normalized
        .split(sep)
        .filter_map(|part| {
            let p = part.trim();
            if p.is_empty() {
                return None;
            }
            if let Some((fam, giv)) = p.split_once(',') {
                Some(Author {
                    given: giv.trim().to_string(),
                    family: fam.trim().to_string(),
                })
            } else {
                let words: Vec<&str> = p.split_whitespace().collect();
                match words.len() {
                    0 => None,
                    1 => Some(Author {
                        given: String::new(),
                        family: words[0].to_string(),
                    }),
                    _ => Some(Author {
                        given: words[..words.len() - 1].join(" "),
                        family: words[words.len() - 1].to_string(),
                    }),
                }
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_dublin_core_and_publisher_xmp() {
        let mut found = PdfInspectResult::default();
        read_xmp(
            r#"<rdf:RDF xmlns:rdf="urn:rdf" xmlns:dc="urn:dc" xmlns:prism="urn:prism">
           <dc:title><rdf:Alt><rdf:li>A &amp; B</rdf:li></rdf:Alt></dc:title>
           <dc:creator><rdf:Seq><rdf:li>Doe, Jane</rdf:li><rdf:li>Li Ming</rdf:li></rdf:Seq></dc:creator>
           <prism:doi>10.1000/test</prism:doi><prism:publicationDate>2019-01-01</prism:publicationDate>
        </rdf:RDF>"#,
            &mut found,
        );
        assert_eq!(found.title.as_deref(), Some("A & B"));
        assert_eq!(found.authors.len(), 2);
        assert_eq!(found.authors[0].display_name(), "Jane Doe");
        assert_eq!(found.detected_doi.as_deref(), Some("10.1000/test"));
        assert_eq!(found.year, Some(2019));
    }

    #[test]
    fn reads_title_and_byline_from_font_runs_without_info_dictionary() {
        let chunks = [
            "1 ",
            "RAPTOR: Robust and Perception-aware Trajectory ",
            "Replanning for Quadrotor Fast Flight ",
            "Boyu Zhou, Jie Pan, Fei Gao, and Shaojie Shen ",
            "Abstract ",
            "First paragraph.",
            "arXiv:2007.03465v1  [cs.RO]  6 Jul 2020\n",
        ]
        .map(String::from);
        let mut found = PdfInspectResult::default();
        read_front_matter(&chunks, &chunks.concat(), &mut found);
        assert_eq!(
            found.title.as_deref(),
            Some(
                "RAPTOR: Robust and Perception-aware Trajectory Replanning for Quadrotor Fast Flight"
            )
        );
        assert_eq!(found.year, Some(2020));
        assert_eq!(found.detected_arxiv_id.as_deref(), Some("2007.03465v1"));
        assert_eq!(
            found
                .authors
                .iter()
                .map(Author::display_name)
                .collect::<Vec<_>>(),
            ["Boyu Zhou", "Jie Pan", "Fei Gao", "Shaojie Shen"]
        );
    }

    #[test]
    fn references_cannot_supply_the_paper_identifier() {
        let chunks = [
            "A short report",
            "References",
            "doi:10.1234/another arXiv:2501.00002",
        ]
        .map(String::from);
        let mut found = PdfInspectResult::default();
        read_front_matter(&chunks, &chunks.join("\n"), &mut found);
        assert!(found.detected_doi.is_none() && found.detected_arxiv_id.is_none());
        assert!(found.title.is_none() && found.authors.is_empty());
    }
}
