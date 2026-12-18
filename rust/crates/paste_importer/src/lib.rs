pub mod bibtex;
pub mod online;
pub mod pdf_meta;
pub mod zotero;

pub use bibtex::{export_bibtex, parse_bibtex};
pub use online::{EnrichedMetadata, fetch_by_arxiv, fetch_by_doi};
pub use pdf_meta::{PdfInspectResult, inspect_pdf_bytes};
pub use zotero::{
    ZoteroDetectResult, ZoteroImportSummary, detect_zotero_data_dir, import_zotero_data_dir,
};

use anyhow::Result;
use paste_model::{Item, PageMetrics, new_id};
use paste_store::PasteVault;
use std::path::Path;

/// Import a local PDF file into the vault:
/// 1. Stores immutable bytes into content-addressed `blobs/pdf/<sha256>.pdf`.
/// 2. Extracts embedded PDF metadata, page dimensions, and first-page DOI / arXiv IDs.
/// 3. Optionally enriches metadata from Crossref / arXiv when `fetch_online` is true.
/// 4. Inserts the literature item into the CRDT catalog + FTS5 index (optionally assigning collections).
pub fn import_pdf_to_vault(
    vault: &PasteVault,
    pdf_path: impl AsRef<Path>,
    collection_ids: Vec<String>,
    fetch_online: bool,
) -> Result<(Item, Vec<PageMetrics>)> {
    let path = pdf_path.as_ref();
    let bytes = std::fs::read(path)?;
    let fallback_title = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Untitled Paper")
        .replace(['_', '-'], " ");

    import_pdf_bytes_to_vault(vault, &bytes, &fallback_title, collection_ids, fetch_online)
}

pub fn import_pdf_bytes_to_vault(
    vault: &PasteVault,
    bytes: &[u8],
    fallback_title: &str,
    collection_ids: Vec<String>,
    fetch_online: bool,
) -> Result<(Item, Vec<PageMetrics>)> {
    let (sha256, _) = vault.blobs().put_pdf(bytes)?;
    let inspected = inspect_pdf_bytes(bytes).unwrap_or_default();

    let title = inspected
        .title
        .clone()
        .filter(|t| !t.trim().is_empty())
        .unwrap_or_else(|| fallback_title.to_string());

    let mut item = Item::new(new_id(), title);
    item.pdf_sha256 = Some(sha256);
    item.page_count = inspected.pages.len() as u32;
    item.authors = inspected.authors.clone();
    item.doi = inspected.detected_doi.clone();
    item.arxiv_id = inspected.detected_arxiv_id.clone();
    item.collection_ids = collection_ids;

    if fetch_online {
        let enriched = item
            .doi
            .as_deref()
            .and_then(|doi| fetch_by_doi(doi).ok())
            .or_else(|| {
                item.arxiv_id
                    .as_deref()
                    .and_then(|aid| fetch_by_arxiv(aid).ok())
            });
        if let Some(meta) = enriched {
            meta.apply_to(&mut item);
        }
    }

    if item.citekey.is_empty() {
        item.citekey = item.generate_citekey();
    }

    let saved = vault.upsert_item(item)?;

    // Index extracted text from initial pages for immediate FTS5 search
    for (pidx, text) in &inspected.extracted_page_texts {
        if !text.trim().is_empty() {
            let _ = vault.index_pdf_page_text(&saved.id, *pidx, text);
        }
    }

    Ok((saved, inspected.pages))
}

/// Attach or replace a PDF file on an existing literature item (updating SHA-256, page count, and FTS5 index).
pub fn attach_pdf_to_item(
    vault: &PasteVault,
    item_id: &str,
    pdf_path: impl AsRef<Path>,
) -> Result<Item> {
    let mut item = vault
        .get_item(item_id)?
        .ok_or_else(|| anyhow::anyhow!("item not found: {item_id}"))?;
    anyhow::ensure!(
        item.item_type != paste_model::ItemType::Note,
        "独立笔记不能关联 PDF"
    );
    let bytes = std::fs::read(pdf_path.as_ref())?;
    let (sha256, _) = vault.blobs().put_pdf(&bytes)?;
    let inspected = inspect_pdf_bytes(&bytes).unwrap_or_default();

    item.pdf_sha256 = Some(sha256);
    item.page_count = inspected.pages.len() as u32;
    if item.doi.is_none() {
        item.doi = inspected.detected_doi.clone();
    }
    if item.arxiv_id.is_none() {
        item.arxiv_id = inspected.detected_arxiv_id.clone();
    }
    let saved = vault.upsert_item(item)?;
    vault.update_pdf_page_count(&saved.id, saved.page_count)?;

    for (pidx, text) in &inspected.extracted_page_texts {
        if !text.trim().is_empty() {
            let _ = vault.index_pdf_page_text(&saved.id, *pidx, text);
        }
    }

    Ok(saved)
}

/// Zotero-style "Add Item by Identifier" (Magic Wand):
/// Accepts BibTeX (`@...`), DOI (`10.xxxx/...` or `doi.org/...`), or arXiv ID (`2011.13456`, `arXiv:...`, `arxiv.org/...`).
pub fn create_items_by_identifier(
    vault: &PasteVault,
    raw_identifier: &str,
    collection_ids: Vec<String>,
) -> Result<Vec<Item>> {
    let trimmed = raw_identifier.trim();
    if trimmed.is_empty() {
        anyhow::bail!("identifier cannot be empty");
    }

    if trimmed.starts_with('@') {
        let parsed = parse_bibtex(trimmed)?;
        let mut saved = Vec::with_capacity(parsed.len());
        for mut item in parsed {
            item.collection_ids = collection_ids.clone();
            saved.push(vault.upsert_item(item)?);
        }
        return Ok(saved);
    }

    let is_doi = trimmed.starts_with("10.")
        || trimmed.to_ascii_lowercase().contains("doi.org/")
        || trimmed.to_ascii_lowercase().starts_with("doi:");

    let meta = if is_doi {
        fetch_by_doi(trimmed)?
    } else {
        fetch_by_arxiv(trimmed)?
    };

    let mut item = Item::new(new_id(), trimmed.to_string());
    meta.apply_to(&mut item);
    item.collection_ids = collection_ids;
    let saved = vault.upsert_item(item)?;
    Ok(vec![saved])
}
