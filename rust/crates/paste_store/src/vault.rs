use crate::{BlobStore, IndexDb};
use anyhow::{Context, Result, anyhow};
use lru::LruCache;
use parking_lot::Mutex;
use paste_crdt::{CanvasCrdt, CatalogCrdt, VersionVector};
use paste_model::{
    CanvasState, Collection, CollectionTreeNode, DocLink, FilterQuery, Highlight, ImageBlock, Item,
    NoteBlock, PageAction, ReadingStatus, SearchHit, SheetConfig, SmartFilter, SpatialAnchor, Stroke,
    StrokeTransform, Tag, new_id, now_ms,
};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::num::NonZeroUsize;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VaultDevice {
    pub device_id: String,
    pub peer_id: u64,
    pub device_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VaultManifest {
    pub schema_version: u32,
    pub vault_id: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ItemLinks {
    pub outgoing: Vec<DocLink>,
    pub backlinks: Vec<DocLink>,
}

/// Primary local-first vault coordinating:
/// - SHA-256 content-addressed immutable BlobStore
/// - Loro CRDT CatalogDoc & per-paper CanvasDoc cache
/// - Materialized SQLite + FTS5 projection IndexDb
/// - Open-format human-readable exports
pub struct PasteVault {
    root: PathBuf,
    device: VaultDevice,
    blobs: BlobStore,
    catalog: Mutex<CatalogCrdt>,
    canvases: Mutex<LruCache<String, CanvasCrdt>>,
    index: Mutex<IndexDb>,
}

impl PasteVault {
    pub fn open(vault_root: impl AsRef<Path>) -> Result<Self> {
        let root = vault_root.as_ref().to_path_buf();
        fs::create_dir_all(root.join("crdt").join("canvases"))?;
        fs::create_dir_all(root.join("exports").join("notes"))?;

        // Manifest
        let manifest_path = root.join("manifest.json");
        if !manifest_path.exists() {
            let m = VaultManifest {
                schema_version: 1,
                vault_id: new_id(),
                created_at: now_ms(),
            };
            fs::write(&manifest_path, serde_json::to_string_pretty(&m)?)?;
        }

        // Device identity
        let device_path = root.join("device.json");
        let device: VaultDevice = if device_path.exists() {
            serde_json::from_str(&fs::read_to_string(&device_path)?)?
        } else {
            let uuid = uuid::Uuid::new_v4();
            let bytes = uuid.as_bytes();
            let peer_id = u64::from_le_bytes(bytes[0..8].try_into().unwrap()) & 0x7FFF_FFFF_FFFF_FFFF;
            let d = VaultDevice {
                device_id: format!("dev_{}", &uuid.simple().to_string()[..12]),
                peer_id: peer_id.max(1),
                device_name: std::env::var("HOSTNAME")
                    .or_else(|_| std::env::var("USER"))
                    .unwrap_or_else(|_| "paste-device".into()),
            };
            fs::write(&device_path, serde_json::to_string_pretty(&d)?)?;
            d
        };

        let blobs = BlobStore::open(&root)?;

        // Load or create CatalogCrdt
        let catalog_path = root.join("crdt").join("catalog.loro");
        let catalog = if catalog_path.exists() {
            let bytes = fs::read(&catalog_path)?;
            let c = CatalogCrdt::with_peer_id(device.peer_id)?;
            c.import_bytes(&bytes)?;
            c
        } else {
            CatalogCrdt::with_peer_id(device.peer_id)?
        };

        let mut index = IndexDb::open(root.join("local_index.db"))?;
        let cols = catalog.list_collections();
        let items = catalog.list_items()?;
        let tags = catalog.list_tags();
        let filters = catalog.list_smart_filters();
        let links = catalog.list_doc_links();
        index.rebuild_catalog(&cols, &items, &tags, &filters, &links)?;

        let vault = Self {
            root,
            device,
            blobs,
            catalog: Mutex::new(catalog),
            canvases: Mutex::new(LruCache::new(NonZeroUsize::new(32).unwrap())),
            index: Mutex::new(index),
        };
        vault.reindex_existing_canvases()?;
        Ok(vault)
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn device(&self) -> &VaultDevice {
        &self.device
    }

    pub fn blobs(&self) -> &BlobStore {
        &self.blobs
    }

    fn catalog_file(&self) -> PathBuf {
        self.root.join("crdt").join("catalog.loro")
    }

    fn canvas_file(&self, item_id: &str) -> PathBuf {
        self.root
            .join("crdt")
            .join("canvases")
            .join(format!("{item_id}.loro"))
    }

    fn persist_and_project_catalog(&self, catalog: &CatalogCrdt) -> Result<()> {
        let snap = catalog.export_snapshot()?;
        write_file_atomic(&self.catalog_file(), &snap)?;
        let cols = catalog.list_collections();
        let items = catalog.list_items()?;
        let tags = catalog.list_tags();
        let filters = catalog.list_smart_filters();
        let links = catalog.list_doc_links();
        self.index
            .lock()
            .rebuild_catalog(&cols, &items, &tags, &filters, &links)?;
        Ok(())
    }

    /// Execute multiple catalog mutations under a single lock and persist/rebuild SQLite once
    /// when `mutated` is true. Avoids O(N^2) rebuilds during bulk imports like Zotero sync.
    pub fn with_catalog_batch<F, R>(&self, f: F) -> Result<R>
    where
        F: FnOnce(&CatalogCrdt) -> Result<(R, bool)>,
    {
        let catalog = self.catalog.lock();
        let (res, mutated) = f(&catalog)?;
        if mutated {
            self.persist_and_project_catalog(&catalog)?;
        }
        Ok(res)
    }

    fn reindex_existing_canvases(&self) -> Result<()> {
        let dir = self.root.join("crdt").join("canvases");
        if !dir.exists() {
            return Ok(());
        }
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            let path = entry.path();
            if path.extension().and_then(|s| s.to_str()) != Some("loro") {
                continue;
            }
            if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                if let Ok(bytes) = fs::read(&path) {
                    if let Ok(c) = CanvasCrdt::from_bytes(stem.to_string(), &bytes) {
                        let snap = c.snapshot();
                        let _ = self.index.lock().reindex_canvas(&snap);
                    }
                }
            }
        }
        Ok(())
    }

    // ---- Collections ----

    pub fn create_collection(
        &self,
        parent_id: Option<&str>,
        name: &str,
        icon: &str,
        color: &str,
        sort_order: i32,
    ) -> Result<Collection> {
        let catalog = self.catalog.lock();
        let id = new_id();
        let col = catalog.create_collection(&id, parent_id, name, icon, color, sort_order)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(col)
    }

    pub fn rename_collection(
        &self,
        col_id: &str,
        name: &str,
        icon: Option<&str>,
        color: Option<&str>,
    ) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.rename_collection(col_id, name, icon, color)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn move_collection(&self, col_id: &str, new_parent_id: Option<&str>) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.move_collection(col_id, new_parent_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn delete_collection(&self, col_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.delete_collection(col_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn get_collection_tree(&self) -> Result<Vec<CollectionTreeNode>> {
        self.index.lock().build_collection_tree()
    }

    // ---- Items & Memberships ----

    pub fn upsert_item(&self, mut item: Item) -> Result<Item> {
        if item.id.is_empty() {
            item.id = new_id();
        }
        if item.item_type == paste_model::ItemType::Note {
            anyhow::ensure!(item.pdf_sha256.is_none(), "独立笔记不能关联 PDF");
        } else if item.citekey.is_empty() {
            item.citekey = item.generate_citekey();
        }
        let catalog = self.catalog.lock();
        catalog.upsert_item(&item)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(item)
    }

    pub fn set_item_collection(&self, item_id: &str, collection_id: &str, member: bool) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.set_item_collection(item_id, collection_id, member)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn set_item_reading_status(&self, item_id: &str, status: ReadingStatus) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.set_item_reading_status(item_id, status)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn set_item_starred(&self, item_id: &str, starred: bool) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.set_item_starred(item_id, starred)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn delete_item(&self, item_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.soft_delete_item(item_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn restore_item(&self, item_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.restore_item(item_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn permanent_delete_item(&self, item_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.hard_delete_item(item_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn list_trashed_items(&self) -> Result<Vec<Item>> {
        let items = self.catalog.lock().list_items()?;
        Ok(items.into_iter().filter(|i| i.deleted).collect())
    }

    pub fn list_all_items(&self) -> Result<Vec<Item>> {
        let items = self.catalog.lock().list_items()?;
        Ok(items.into_iter().filter(|i| !i.deleted).collect())
    }

    /// Read both sets under one lock so restoring an item mid-scan can't hide it.
    pub fn list_items_including_trash(&self) -> Result<Vec<Item>> {
        self.catalog.lock().list_items()
    }

    pub fn get_item(&self, item_id: &str) -> Result<Option<Item>> {
        let items = self.catalog.lock().list_items()?;
        Ok(items
            .into_iter()
            .find(|i| i.id == item_id && !i.deleted))
    }

    pub fn query_items(&self, filter: &FilterQuery) -> Result<Vec<Item>> {
        let matching_ids = self.index.lock().query_item_ids(filter)?;
        let all = self.catalog.lock().list_items()?;
        let mut by_id: HashMap<String, Item> = all
            .into_iter()
            .filter(|i| !i.deleted)
            .map(|i| (i.id.clone(), i))
            .collect();
        let mut out = Vec::with_capacity(matching_ids.len());
        for id in matching_ids {
            if let Some(item) = by_id.remove(&id) {
                out.push(item);
            }
        }
        Ok(out)
    }

    pub fn full_text_search(&self, query: &str, limit: usize) -> Result<Vec<SearchHit>> {
        self.index.lock().search(query, limit)
    }

    // ---- Tags & Smart Filters & Links ----

    pub fn upsert_tag(&self, mut tag: Tag) -> Result<Tag> {
        if tag.id.is_empty() {
            tag.id = new_id();
        }
        let catalog = self.catalog.lock();
        catalog.upsert_tag(&tag)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(tag)
    }

    pub fn delete_tag(&self, tag_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.delete_tag(tag_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn list_tags(&self) -> Vec<Tag> {
        self.catalog.lock().list_tags()
    }

    pub fn set_item_tag(&self, item_id: &str, tag_id: &str, attached: bool) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.set_item_tag(item_id, tag_id, attached)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn upsert_smart_filter(&self, mut filter: SmartFilter) -> Result<SmartFilter> {
        if filter.id.is_empty() {
            filter.id = new_id();
        }
        let catalog = self.catalog.lock();
        catalog.upsert_smart_filter(&filter)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(filter)
    }

    pub fn delete_smart_filter(&self, filter_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.delete_smart_filter(filter_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn list_smart_filters(&self) -> Vec<SmartFilter> {
        self.catalog.lock().list_smart_filters()
    }

    pub fn add_doc_link(&self, mut link: DocLink) -> Result<DocLink> {
        if link.id.is_empty() {
            link.id = new_id();
        }
        if link.created_at == 0 {
            link.created_at = now_ms();
        }
        let catalog = self.catalog.lock();
        catalog.upsert_doc_link(&link)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(link)
    }

    pub fn delete_doc_link(&self, link_id: &str) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.delete_doc_link(link_id)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn list_doc_links(&self) -> Vec<DocLink> {
        self.catalog.lock().list_doc_links()
    }

    pub fn get_item_links(&self, item_id: &str) -> ItemLinks {
        let links = self.list_doc_links();
        let outgoing = links
            .iter()
            .filter(|l| l.src_item_id == item_id)
            .cloned()
            .collect();
        let backlinks = links
            .iter()
            .filter(|l| l.dst_item_id == item_id)
            .cloned()
            .collect();
        ItemLinks {
            outgoing,
            backlinks,
        }
    }

    // ---- Per-Paper Spatial Canvas Operations ----

    fn with_canvas<F, R>(&self, item_id: &str, persist: bool, f: F) -> Result<R>
    where
        F: FnOnce(&CanvasCrdt) -> Result<R>,
    {
        let mut cache = self.canvases.lock();
        if !cache.contains(item_id) {
            let path = self.canvas_file(item_id);
            let crdt = CanvasCrdt::with_peer_id(item_id.to_string(), self.device.peer_id)?;
            if path.exists() {
                let bytes = fs::read(&path)?;
                crdt.import_bytes(&bytes)?;
            }
            cache.put(item_id.to_string(), crdt);
        }
        let crdt = cache
            .get(item_id)
            .ok_or_else(|| anyhow!("canvas cache error"))?;
        let res = f(crdt)?;
        if persist {
            let snap = crdt.export_snapshot()?;
            write_file_atomic(&self.canvas_file(item_id), &snap)?;
        }
        Ok(res)
    }

    pub fn get_canvas(&self, item_id: &str) -> Result<CanvasState> {
        self.with_canvas(item_id, false, |c| Ok(c.snapshot()))
    }

    pub fn canvas_attachments(
        &self,
        item_id: &str,
    ) -> Result<paste_crdt::canvas::CanvasAttachments> {
        self.with_canvas(item_id, false, |c| Ok(c.attachments()))
    }

    pub fn update_pdf_page_count(&self, item_id: &str, count: u32) -> Result<()> {
        if count == 0 || !self.canvas_file(item_id).exists() {
            return Ok(());
        }
        let state = self.with_canvas(item_id, true, |c| {
            c.update_pdf_page_count(count)?;
            Ok(c.snapshot())
        })?;
        self.index.lock().reindex_canvas(&state)
    }

    pub fn edit_page(
        &self,
        item_id: &str,
        source_count: u32,
        target: &str,
        action: PageAction,
    ) -> Result<CanvasState> {
        let state = self.with_canvas(item_id, true, |c| {
            c.edit_page(source_count, target, action)?;
            Ok(c.snapshot())
        })?;
        self.index.lock().reindex_canvas(&state)?;
        Ok(state)
    }

    pub fn insert_pdfs(
        &self,
        item_id: &str,
        source_count: u32,
        after: &str,
        files: Vec<(PathBuf, u32)>,
    ) -> Result<CanvasState> {
        let files = files.into_iter().map(|(path, count)| {
            let (sha, _) = self.blobs.put_pdf_file(path)?;
            Ok((sha, count))
        }).collect::<Result<Vec<_>>>()?;
        let state = self.with_canvas(item_id, true, |c| {
            c.insert_pdfs(source_count, after, files)?;
            Ok(c.snapshot())
        })?;
        self.index.lock().reindex_canvas(&state)?;
        Ok(state)
    }

    pub fn edit_pages(
        &self,
        item_id: &str,
        source_count: u32,
        batch: paste_model::PageBatch,
    ) -> Result<CanvasState> {
        let state = self.with_canvas(item_id, true, |c| {
            c.edit_pages(source_count, batch)?;
            Ok(c.snapshot())
        })?;
        self.index.lock().reindex_canvas(&state)?;
        Ok(state)
    }

    pub fn set_sheet_config(&self, item_id: &str, cfg: &SheetConfig) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.set_sheet_config(cfg))
    }

    pub fn set_preamble(&self, item_id: &str, preamble: &str) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.set_preamble(preamble))
    }

    pub fn upsert_stroke(&self, item_id: &str, stroke: &Stroke) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.upsert_stroke(stroke))
    }

    pub fn update_stroke_transform(
        &self,
        item_id: &str,
        stroke_id: &str,
        transform: StrokeTransform,
    ) -> Result<()> {
        self.with_canvas(item_id, true, |c| {
            c.update_stroke_transform(stroke_id, transform)
        })
    }

    pub fn delete_stroke(&self, item_id: &str, stroke_id: &str) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.delete_stroke(stroke_id))
    }

    pub fn upsert_highlight(&self, item_id: &str, h: &Highlight) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.upsert_highlight(h))
    }

    pub fn delete_highlight(&self, item_id: &str, highlight_id: &str) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.delete_highlight(highlight_id))
    }

    pub fn upsert_note(&self, item_id: &str, note: &NoteBlock) -> Result<()> {
        let notes = self.with_canvas(item_id, true, |c| {
            c.upsert_note(note)?;
            Ok(c.snapshot().notes)
        })?;
        self.index.lock().reindex_item_notes(item_id, &notes)?;
        Ok(())
    }

    pub fn update_note_anchor(
        &self,
        item_id: &str,
        note_id: &str,
        anchor: &SpatialAnchor,
    ) -> Result<()> {
        let notes = self.with_canvas(item_id, true, |c| {
            c.update_note_anchor(note_id, anchor)?;
            Ok(c.snapshot().notes)
        })?;
        self.index.lock().reindex_item_notes(item_id, &notes)?;
        Ok(())
    }

    pub fn delete_note(&self, item_id: &str, note_id: &str) -> Result<()> {
        let notes = self.with_canvas(item_id, true, |c| {
            c.delete_note(note_id)?;
            Ok(c.snapshot().notes)
        })?;
        self.index.lock().reindex_item_notes(item_id, &notes)?;
        Ok(())
    }

    pub fn upsert_image(&self, item_id: &str, image: &ImageBlock) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.upsert_image(image))
    }

    pub fn delete_image(&self, item_id: &str, image_id: &str) -> Result<()> {
        self.with_canvas(item_id, true, |c| c.delete_image(image_id))
    }

    pub fn index_pdf_page_text(&self, item_id: &str, page_index: u32, text: &str) -> Result<()> {
        self.index.lock().index_pdf_page_text(item_id, page_index, text)
    }

    // ---- CRDT Sync Envelope Primitives (Phase 2 Google Drive Ready) ----

    pub fn with_index<F, R>(&self, f: F) -> Result<R>
    where
        F: FnOnce(&IndexDb) -> Result<R>,
    {
        let idx = self.index.lock();
        f(&idx)
    }

    pub fn manifest_bytes(&self) -> Result<Vec<u8>> {
        let p = self.root.join("manifest.json");
        Ok(fs::read(p)?)
    }

    pub fn catalog_vv_bytes(&self) -> Vec<u8> {
        self.catalog.lock().version_vector().encode()
    }

    /// Export strictly new catalog operations authored since `pushed_vv_bytes`,
    /// or `None` when `pushed_vv` already covers the current catalog version vector.
    pub fn export_catalog_delta_since(&self, pushed_vv_bytes: &[u8]) -> Result<Option<Vec<u8>>> {
        let pushed_vv = if pushed_vv_bytes.is_empty() {
            VersionVector::new()
        } else {
            VersionVector::decode(pushed_vv_bytes)
                .map_err(|e| anyhow!("invalid catalog pushed_vv: {e}"))?
        };
        let catalog = self.catalog.lock();
        let cur_vv = catalog.version_vector();
        if pushed_vv.includes_vv(&cur_vv) {
            return Ok(None);
        }
        let delta = catalog.export_updates_since(&pushed_vv)?;
        if delta.is_empty() {
            Ok(None)
        } else {
            Ok(Some(delta))
        }
    }

    pub fn export_catalog_snapshot(&self) -> Result<Vec<u8>> {
        self.catalog.lock().export_snapshot()
    }

    pub fn import_catalog_bytes(&self, bytes: &[u8]) -> Result<()> {
        let catalog = self.catalog.lock();
        catalog.import_bytes(bytes)?;
        self.persist_and_project_catalog(&catalog)?;
        Ok(())
    }

    pub fn list_local_canvas_ids(&self) -> Result<Vec<String>> {
        let mut ids = std::collections::BTreeSet::new();
        let dir = self.root.join("crdt").join("canvases");
        if dir.is_dir() {
            for entry in fs::read_dir(dir)? {
                let entry = entry?;
                let path = entry.path();
                if path.extension().and_then(|s| s.to_str()) == Some("loro") {
                    if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                        if !stem.starts_with('.') {
                            ids.insert(stem.to_string());
                        }
                    }
                }
            }
        }
        Ok(ids.into_iter().collect())
    }

    pub fn canvas_vv_bytes(&self, item_id: &str) -> Result<Vec<u8>> {
        self.with_canvas(item_id, false, |c| Ok(c.version_vector().encode()))
    }

    pub fn export_canvas_delta_since(
        &self,
        item_id: &str,
        pushed_vv_bytes: &[u8],
    ) -> Result<Option<Vec<u8>>> {
        let pushed_vv = if pushed_vv_bytes.is_empty() {
            VersionVector::new()
        } else {
            VersionVector::decode(pushed_vv_bytes)
                .map_err(|e| anyhow!("invalid canvas pushed_vv: {e}"))?
        };
        self.with_canvas(item_id, false, |c| {
            let cur_vv = c.version_vector();
            if pushed_vv.includes_vv(&cur_vv) {
                return Ok(None);
            }
            let delta = c.export_updates_since(&pushed_vv)?;
            if delta.is_empty() {
                Ok(None)
            } else {
                Ok(Some(delta))
            }
        })
    }

    pub fn export_canvas_snapshot(&self, item_id: &str) -> Result<Vec<u8>> {
        self.with_canvas(item_id, false, |c| c.export_snapshot())
    }

    pub fn import_canvas_bytes(&self, item_id: &str, bytes: &[u8]) -> Result<()> {
        let state = self.with_canvas(item_id, true, |c| {
            c.import_bytes(bytes)?;
            Ok(c.snapshot())
        })?;
        self.index.lock().reindex_canvas(&state)
    }

    /// List immutable local blob files as `(kind, filename, full_path)` tuples.
    pub fn list_local_blobs(&self) -> Result<Vec<(String, String, PathBuf)>> {
        let mut out: Vec<_> = self
            .blobs
            .local_pdfs()?
            .into_iter()
            .map(|(name, path)| ("pdf".to_owned(), name, path))
            .collect();
        let images = self.root.join("blobs").join("img");
        if !images.is_dir() {
            return Ok(out);
        }
        for entry in fs::read_dir(images)? {
            let entry = entry?;
            if entry.file_type()?.is_file()
                && let Some(name) = entry.file_name().to_str()
                && !name.starts_with('.')
            {
                out.push(("img".to_owned(), name.to_owned(), entry.path()));
            }
        }
        Ok(out)
    }

    /// Build open-format human-readable exports (`exports/library.bib` +
    /// `exports/notes/<citekey>/notes.typ` + `metadata.json`), writing them locally
    /// and returning `(rel_path, bytes)` entries ready for cloud upload.
    pub fn generate_open_exports_bundle(&self) -> Result<Vec<(String, Vec<u8>)>> {
        let mut bundle = Vec::new();
        let bib = self.build_bibtex_string()?;
        let bib_path = self.root.join("exports").join("library.bib");
        write_file_atomic(&bib_path, bib.as_bytes())?;
        bundle.push(("exports/library.bib".to_string(), bib.into_bytes()));

        let items = self.list_all_items()?;
        for item in items {
            if item.deleted {
                continue;
            }
            if !self.canvas_file(&item.id).exists() {
                continue;
            }
            let Ok(canvas) = self.get_canvas(&item.id) else {
                continue;
            };
            if canvas.notes.is_empty() {
                continue;
            }
            let raw_key = if item.item_type == paste_model::ItemType::Note {
                format!("note_{}", item.id)
            } else if item.citekey.trim().is_empty() {
                item.generate_citekey()
            } else {
                item.citekey.clone()
            };
            let safe_key: String = raw_key
                .chars()
                .map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' })
                .collect();
            let safe_key = if safe_key.is_empty() {
                item.id.clone()
            } else {
                safe_key
            };

            let mut notes_doc = String::new();
            notes_doc.push_str(&format!("// Paste Open Export — {}\n", item.title));
            if !canvas.preamble.trim().is_empty() {
                notes_doc.push_str(canvas.preamble.trim());
                notes_doc.push_str("\n\n");
            }
            for (idx, note) in canvas.notes.iter().enumerate() {
                notes_doc.push_str(&format!(
                    "// --- Note #{} (Page {}, {:?}) ---\n",
                    idx + 1,
                    note.anchor.page_index + 1,
                    note.format
                ));
                notes_doc.push_str(&note.content);
                notes_doc.push_str("\n\n");
            }

            let meta_bytes = serde_json::to_vec_pretty(&item)?;
            let notes_dir = self.root.join("exports").join("notes").join(&safe_key);
            fs::create_dir_all(&notes_dir)?;
            write_file_atomic(&notes_dir.join("notes.typ"), notes_doc.as_bytes())?;
            write_file_atomic(&notes_dir.join("metadata.json"), &meta_bytes)?;

            bundle.push((
                format!("exports/notes/{safe_key}/notes.typ"),
                notes_doc.into_bytes(),
            ));
            bundle.push((format!("exports/notes/{safe_key}/metadata.json"), meta_bytes));
        }

        Ok(bundle)
    }

    // ---- Open-Format Readable Bibliography & Notes Export ----

    pub fn build_bibtex_string(&self) -> Result<String> {
        let items = self.list_all_items()?;
        let mut out = String::new();
        for item in &items {
            let entry_type = match item.item_type {
                paste_model::ItemType::Note => continue,
                paste_model::ItemType::Article => "article",
                paste_model::ItemType::Inproceedings => "inproceedings",
                paste_model::ItemType::Book => "book",
                paste_model::ItemType::Thesis => "phdthesis",
                paste_model::ItemType::Report => "techreport",
                paste_model::ItemType::Preprint | paste_model::ItemType::Misc => "misc",
            };
            let key = if item.citekey.is_empty() {
                item.generate_citekey()
            } else {
                item.citekey.clone()
            };
            out.push_str(&format!("@{entry_type}{{{key},\n"));
            out.push_str(&format!("  title = {{{}}},\n", escape_bib(&item.title)));
            if !item.authors.is_empty() {
                let authors_str = item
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
                out.push_str(&format!("  author = {{{}}},\n", escape_bib(&authors_str)));
            }
            if let Some(y) = item.year {
                out.push_str(&format!("  year = {{{y}}},\n"));
            }
            if !item.venue.is_empty() {
                let field = match item.item_type {
                    paste_model::ItemType::Inproceedings => "booktitle",
                    _ => "journal",
                };
                out.push_str(&format!("  {field} = {{{}}},\n", escape_bib(&item.venue)));
            }
            if let Some(ref doi) = item.doi {
                out.push_str(&format!("  doi = {{{}}},\n", escape_bib(doi)));
            }
            if let Some(ref url) = item.url {
                out.push_str(&format!("  url = {{{}}},\n", escape_bib(url)));
            }
            if !item.abstract_text.is_empty() {
                out.push_str(&format!(
                    "  abstract = {{{}}},\n",
                    escape_bib(&item.abstract_text)
                ));
            }
            out.push_str("}\n\n");
        }
        Ok(out)
    }

    pub fn write_open_exports(&self) -> Result<PathBuf> {
        let bib = self.build_bibtex_string()?;
        let bib_path = self.root.join("exports").join("library.bib");
        write_file_atomic(&bib_path, bib.as_bytes())?;
        Ok(bib_path)
    }
}

fn escape_bib(s: &str) -> String {
    s.replace('{', "\\{").replace('}', "\\}")
}

fn write_file_atomic(dest: &Path, bytes: &[u8]) -> Result<()> {
    let parent = dest
        .parent()
        .with_context(|| format!("no parent for {}", dest.display()))?;
    fs::create_dir_all(parent)?;
    let tmp = parent.join(format!(".tmp_{}", uuid::Uuid::new_v4()));
    fs::write(&tmp, bytes)?;
    fs::rename(&tmp, dest)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::{Author, NoteFormat, NoteStyle, SpatialAnchor};
    use tempfile::tempdir;

    #[test]
    fn vault_end_to_end_collections_fts5_and_persistence() {
        let dir = tempdir().unwrap();
        let vault_path = dir.path().join("vault");

        let (item_id, col_root_id, col_sub_id) = {
            let vault = PasteVault::open(&vault_path).unwrap();

            let c_root = vault
                .create_collection(None, "AI Research", "folder", "#4F46E5", 0)
                .unwrap();
            let c_sub = vault
                .create_collection(Some(&c_root.id), "扩散模型", "sparkles", "#7C3AED", 0)
                .unwrap();
            let c_math = vault
                .create_collection(None, "Stochastic Calculus", "sigma", "#059669", 1)
                .unwrap();

            let (pdf_sha, _) = vault.blobs().put_pdf(b"%PDF-1.4 fake pdf bytes").unwrap();

            let mut item = Item::new(new_id(), "Score-Based Generative Modeling through SDEs".into());
            item.authors = vec![Author {
                given: "Yang".into(),
                family: "Song".into(),
            }];
            item.year = Some(2021);
            item.venue = "ICLR".into();
            item.pdf_sha256 = Some(pdf_sha.clone());
            item.reading_status = ReadingStatus::Reading;
            item.collection_ids = vec![c_sub.id.clone(), c_math.id.clone()];
            let item = vault.upsert_item(item).unwrap();

            // Add a bilingual Typst note block in the right A3 margin
            vault
                .upsert_note(
                    &item.id,
                    &NoteBlock {
                        id: "note_sde_1".into(),
                        format: NoteFormat::Typst,
                        anchor: SpatialAnchor {
                            page_index: 2,
                            x_pt: 550.0,
                            y_pt: 140.0,
                            width_pt: 360.0,
                            min_height_pt: None,
                            target_rect: None,
                            show_connector: true,
                        },
                        content: "逆向扩散 Fokker-Planck 推导：$ dif x = [f(x,t) - g(t)^2 nabla_x log p_t(x)] dif t $".into(),
                        style: NoteStyle::default(),
                        created_at: now_ms(),
                        updated_at: now_ms(),
                    },
                )
                .unwrap();

            // Verify recursive collection query finds item under parent AI Research!
            let found_under_parent = vault
                .query_items(&FilterQuery {
                    collection_id: Some(c_root.id.clone()),
                    include_subcollections: true,
                    ..Default::default()
                })
                .unwrap();
            assert_eq!(found_under_parent.len(), 1);
            assert_eq!(found_under_parent[0].id, item.id);
            assert_eq!(found_under_parent[0].collection_ids.len(), 2);

            // Verify FTS5 Chinese + English search across Typst note source!
            let hits_cn = vault.full_text_search("逆向扩散", 10).unwrap();
            assert!(!hits_cn.is_empty());
            assert_eq!(hits_cn[0].source, "note");
            assert_eq!(hits_cn[0].page_index, Some(2));

            let hits_math = vault.full_text_search("Fokker-Planck", 10).unwrap();
            assert!(!hits_math.is_empty());

            // Verify short 2-char Chinese query fallback
            let hits_short = vault.full_text_search("推导", 10).unwrap();
            assert!(!hits_short.is_empty());

            // Verify open BibTeX export
            let bib = vault.build_bibtex_string().unwrap();
            assert!(bib.contains("@article{song2021score"));
            assert!(bib.contains("Score-Based Generative Modeling"));

            (item.id, c_root.id, c_sub.id)
        };

        // Re-open vault from disk: everything must survive intact!
        let vault2 = PasteVault::open(&vault_path).unwrap();
        let tree = vault2.get_collection_tree().unwrap();
        assert_eq!(tree.len(), 2);
        let root_node = tree.iter().find(|n| n.collection.id == col_root_id).unwrap();
        assert_eq!(root_node.children[0].collection.id, col_sub_id);
        let canvas = vault2.get_canvas(&item_id).unwrap();
        assert_eq!(canvas.notes.len(), 1);
        assert!(canvas.notes[0].content.contains("Fokker-Planck"));
    }
}
