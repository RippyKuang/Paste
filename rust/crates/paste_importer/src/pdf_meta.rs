use anyhow::Result;
use lopdf::{Document, Object};
use paste_model::{Author, PageMetrics};
use regex::Regex;
use std::sync::OnceLock;

#[derive(Debug, Clone, Default)]
pub struct PdfInspectResult {
    pub title: Option<String>,
    pub authors: Vec<Author>,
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
                    if !trimmed.is_empty() && !trimmed.eq_ignore_ascii_case("untitled") {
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

    // 2. Page dimensions (MediaBox / CropBox)
    let pages = doc.get_pages();
    for (idx, (&page_num, &page_id)) in pages.iter().enumerate() {
        let (w, h) = extract_page_size(&doc, page_id).unwrap_or((595.0, 842.0));
        res.pages.push(PageMetrics {
            page_index: idx as u32,
            width_pt: w,
            height_pt: h,
        });

        // Extract text for first 5 pages (fast DOI/arXiv & search preview)
        if idx < 5 {
            if let Ok(text) = doc.extract_text(&[page_num]) {
                if res.detected_doi.is_none() {
                    if let Some(cap) = doi_regex().captures(&text) {
                        let cleaned = cap[1]
                            .trim_end_matches(['.', ',', ';', ')', ']', '}'])
                            .to_string();
                        res.detected_doi = Some(cleaned);
                    }
                }
                if res.detected_arxiv_id.is_none() {
                    if let Some(cap) = arxiv_regex().captures(&text) {
                        res.detected_arxiv_id = Some(cap[1].to_string());
                    }
                }
                if !text.trim().is_empty() {
                    res.extracted_page_texts.push((idx as u32, text));
                }
            }
        }
    }

    Ok(res)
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
        current_id = dict
            .get(b"Parent")
            .ok()
            .and_then(|o| o.as_reference().ok());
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
