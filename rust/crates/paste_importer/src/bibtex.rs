use anyhow::{Result, anyhow};
use hayagriva::io::from_biblatex_str;
use paste_model::{Author, Item, ItemType, new_id};

/// Parse a BibTeX / BibLaTeX string into Paste `Item` records using `hayagriva`.
pub fn parse_bibtex(bib_str: &str) -> Result<Vec<Item>> {
    let lib = from_biblatex_str(bib_str)
        .map_err(|errs| anyhow!("BibTeX parse errors: {errs:?}"))?;

    let mut items = Vec::new();
    for entry in lib.iter() {
        let title = entry
            .title()
            .map(|t| t.value.to_str().to_string())
            .unwrap_or_else(|| entry.key().to_string());
        let mut item = Item::new(new_id(), title);
        item.citekey = entry.key().to_string();
        item.item_type = match entry.entry_type() {
            hayagriva::types::EntryType::Article => ItemType::Article,
            hayagriva::types::EntryType::Conference
            | hayagriva::types::EntryType::Proceedings => ItemType::Inproceedings,
            hayagriva::types::EntryType::Book => ItemType::Book,
            hayagriva::types::EntryType::Thesis => ItemType::Thesis,
            hayagriva::types::EntryType::Report => ItemType::Report,
            _ => ItemType::Misc,
        };
        if let Some(authors) = entry.authors() {
            item.authors = authors
                .iter()
                .map(|p| Author {
                    given: p.given_name.clone().unwrap_or_default(),
                    family: p.name.clone(),
                })
                .collect();
        }
        if let Some(date) = entry.date() {
            item.year = Some(date.year);
        }
        if let Some(parent) = entry.parents().first() {
            if let Some(t) = parent.title() {
                item.venue = t.value.to_str().to_string();
            }
        }
        if let Some(doi) = entry.doi() {
            item.doi = Some(doi.to_string());
        }
        if let Some(url) = entry.url() {
            item.url = Some(url.value.to_string());
        }
        if let Some(abs) = entry.abstract_() {
            item.abstract_text = abs.value.to_str().to_string();
        }
        items.push(item);
    }

    Ok(items)
}

/// Export items into standard BibTeX text.
pub fn export_bibtex(items: &[Item]) -> String {
    let mut out = String::new();
    for item in items {
        let ty = match item.item_type {
            ItemType::Note => continue,
            ItemType::Article => "article",
            ItemType::Inproceedings => "inproceedings",
            ItemType::Book => "book",
            ItemType::Thesis => "phdthesis",
            ItemType::Report => "techreport",
            ItemType::Preprint | ItemType::Misc => "misc",
        };
        let key = if item.citekey.is_empty() {
            item.generate_citekey()
        } else {
            item.citekey.clone()
        };
        out.push_str(&format!("@{ty}{{{key},\n"));
        out.push_str(&format!("  title = {{{}}},\n", item.title));
        if !item.authors.is_empty() {
            let authors = item
                .authors
                .iter()
                .map(|a| {
                    if a.given.is_empty() {
                        a.family.clone()
                    } else {
                        format!("{}, {}", a.family, a.given)
                    }
                })
                .collect::<Vec<_>>()
                .join(" and ");
            out.push_str(&format!("  author = {{{authors}}},\n"));
        }
        if let Some(y) = item.year {
            out.push_str(&format!("  year = {{{y}}},\n"));
        }
        if !item.venue.is_empty() {
            let field = match item.item_type {
                ItemType::Inproceedings => "booktitle",
                _ => "journal",
            };
            out.push_str(&format!("  {field} = {{{}}},\n", item.venue));
        }
        if let Some(ref doi) = item.doi {
            out.push_str(&format!("  doi = {{{doi}}},\n"));
        }
        if let Some(ref aid) = item.arxiv_id {
            out.push_str(&format!("  eprint = {{{aid}}},\n"));
        }
        if !item.abstract_text.is_empty() {
            out.push_str(&format!("  abstract = {{{}}},\n", item.abstract_text));
        }
        out.push_str("}\n\n");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_bibtex_entries_accurately() {
        let bib = r#"
@inproceedings{vaswani2017attention,
  title = {Attention Is All You Need},
  author = {Vaswani, Ashish and Shazeer, Noam and Parmar, Niki},
  booktitle = {Advances in Neural Information Processing Systems},
  year = {2017},
  doi = {10.48550/arXiv.1706.03762}
}
"#;
        let items = parse_bibtex(bib).unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].citekey, "vaswani2017attention");
        assert_eq!(items[0].title, "Attention Is All You Need");
        assert_eq!(items[0].authors.len(), 3);
        assert_eq!(items[0].authors[0].family, "Vaswani");
        assert_eq!(items[0].year, Some(2017));
        assert_eq!(items[0].doi.as_deref(), Some("10.48550/arXiv.1706.03762"));
    }
}
