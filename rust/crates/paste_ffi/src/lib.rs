use anyhow::{Result, anyhow};
use base64::Engine as _;
use paste_importer::{
    attach_pdf_to_item, create_items_by_identifier, detect_zotero_data_dir, export_bibtex,
    import_pdf_to_vault, import_zotero_data_dir, parse_bibtex,
};
use paste_model::{
    DocLink, FilterQuery, Highlight, ImageBlock, Item, NoteBlock, ReadingStatus, SheetConfig,
    SmartFilter, SpatialAnchor, Stroke, StrokeTransform, Tag, new_id,
};
use paste_store::PasteVault;
use paste_sync::{SyncConfig, SyncCoordinator};
use paste_typst::export::ExportLayout;
use paste_typst::{RenderMeta, RenderRequest, TypstEngine};
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};
use std::io::Write;
use std::path::PathBuf;
use std::slice;
use std::sync::Arc;

pub struct PasteEngine {
    vault: Arc<PasteVault>,
    sync: SyncCoordinator,
    typst: TypstEngine,
    pdf_export: parking_lot::Mutex<Option<std::thread::JoinHandle<Result<()>>>>,
}

impl PasteEngine {
    pub fn open(vault_path: &str) -> Result<Self> {
        let root = PathBuf::from(vault_path);
        let vault = Arc::new(PasteVault::open(&root)?);
        let sync = SyncCoordinator::new(vault.clone());
        let typst = TypstEngine::new(Some(root));
        Ok(Self { vault, sync, typst, pdf_export: Default::default() })
    }

    pub fn invoke(&self, method: &str, args: Value) -> Result<Value> {
        match method {
            // ---- System / Vault ----
            "vault_info" => Ok(json!({
                "root": self.vault.root().to_string_lossy(),
                "device": self.vault.device(),
            })),

            // ---- Collections (Zotero Hierarchical Tree) ----
            "get_collection_tree" => Ok(serde_json::to_value(self.vault.get_collection_tree()?)?),
            "create_collection" => {
                let parent_id = args.get("parentId").and_then(Value::as_str);
                let name = req_str(&args, "name")?;
                let icon = args.get("icon").and_then(Value::as_str).unwrap_or("folder");
                let color = args
                    .get("color")
                    .and_then(Value::as_str)
                    .unwrap_or("#4F46E5");
                let sort_order = args.get("sortOrder").and_then(Value::as_i64).unwrap_or(0) as i32;
                let col = self
                    .vault
                    .create_collection(parent_id, name, icon, color, sort_order)?;
                Ok(serde_json::to_value(col)?)
            }
            "rename_collection" => {
                let id = req_str(&args, "id")?;
                let name = req_str(&args, "name")?;
                let icon = args.get("icon").and_then(Value::as_str);
                let color = args.get("color").and_then(Value::as_str);
                self.vault.rename_collection(id, name, icon, color)?;
                Ok(json!(true))
            }
            "move_collection" => {
                let id = req_str(&args, "id")?;
                let new_parent_id = args.get("newParentId").and_then(Value::as_str);
                self.vault.move_collection(id, new_parent_id)?;
                Ok(json!(true))
            }
            "delete_collection" => {
                let id = req_str(&args, "id")?;
                self.vault.delete_collection(id)?;
                Ok(json!(true))
            }

            // ---- Literature Items ----
            "record_read" => {
                let id = req_str(&args, "id")?;
                self.vault.with_index(|index| index.record_read(id))?;
                Ok(json!(true))
            }
            "recent_item_ids" => {
                let ids = self.vault.with_index(|index| index.recent_item_ids())?;
                Ok(json!(ids))
            }
            "query_items" => {
                let filter: FilterQuery = if args.is_null() || args.as_object().map(|o| o.is_empty()).unwrap_or(false) {
                    FilterQuery::default()
                } else {
                    serde_json::from_value(args)?
                };
                let items = self.vault.query_items(&filter)?;
                Ok(serde_json::to_value(items)?)
            }
            "get_item" => {
                let id = req_str(&args, "id")?;
                Ok(serde_json::to_value(self.vault.get_item(id)?)?)
            }
            "upsert_item" => {
                let item: Item = serde_json::from_value(args)?;
                let saved = self.vault.upsert_item(item)?;
                Ok(serde_json::to_value(saved)?)
            }
            "delete_item" => {
                let id = req_str(&args, "id")?;
                self.vault.delete_item(id)?;
                Ok(json!(true))
            }
            "list_trashed_items" => {
                let items = self.vault.list_trashed_items()?;
                Ok(serde_json::to_value(items)?)
            }
            "restore_item" => {
                let id = req_str(&args, "id")?;
                self.vault.restore_item(id)?;
                Ok(json!(true))
            }
            "permanent_delete_item" => {
                let id = req_str(&args, "id")?;
                self.vault.permanent_delete_item(id)?;
                Ok(json!(true))
            }
            "attach_pdf" => {
                let item_id = req_str(&args, "itemId")?;
                let path = req_str(&args, "path")?;
                let saved = attach_pdf_to_item(&self.vault, item_id, path)?;
                Ok(serde_json::to_value(saved)?)
            }
            "create_by_identifier" => {
                let identifier = req_str(&args, "identifier")?;
                let collection_ids: Vec<String> = args
                    .get("collectionIds")
                    .and_then(|v| serde_json::from_value(v.clone()).ok())
                    .unwrap_or_default();
                let saved = create_items_by_identifier(&self.vault, identifier, collection_ids)?;
                Ok(serde_json::to_value(saved)?)
            }
            "set_item_collection" => {
                let item_id = req_str(&args, "itemId")?;
                let collection_id = req_str(&args, "collectionId")?;
                let member = args.get("member").and_then(Value::as_bool).unwrap_or(true);
                self.vault
                    .set_item_collection(item_id, collection_id, member)?;
                Ok(json!(true))
            }
            "set_item_reading_status" => {
                let item_id = req_str(&args, "itemId")?;
                let status = ReadingStatus::from_str_lossy(req_str(&args, "status")?);
                self.vault.set_item_reading_status(item_id, status)?;
                Ok(json!(true))
            }
            "set_item_starred" => {
                let item_id = req_str(&args, "itemId")?;
                let starred = args.get("starred").and_then(Value::as_bool).unwrap_or(false);
                self.vault.set_item_starred(item_id, starred)?;
                Ok(json!(true))
            }
            "get_blob_path" => {
                let kind = req_str(&args, "kind")?;
                let sha = req_str(&args, "sha256")?;
                let path = match kind {
                    "pdf" => self.vault.blobs().pdf_path(sha),
                    "img" => {
                        let ext = args.get("ext").and_then(Value::as_str).unwrap_or("png");
                        self.vault.blobs().image_path(sha, ext)
                    }
                    _ => return Err(anyhow!("unknown blob kind: {kind}")),
                };
                Ok(json!({
                    "path": path.to_string_lossy(),
                    "exists": path.exists(),
                }))
            }

            // ---- Tags, Smart Filters, Full-Text Search & Links ----
            "list_tags" => Ok(serde_json::to_value(self.vault.list_tags())?),
            "upsert_tag" => {
                let tag: Tag = serde_json::from_value(args)?;
                Ok(serde_json::to_value(self.vault.upsert_tag(tag)?)?)
            }
            "delete_tag" => {
                self.vault.delete_tag(req_str(&args, "id")?)?;
                Ok(json!(true))
            }
            "set_item_tag" => {
                let item_id = req_str(&args, "itemId")?;
                let tag_id = req_str(&args, "tagId")?;
                let attached = args.get("attached").and_then(Value::as_bool).unwrap_or(true);
                self.vault.set_item_tag(item_id, tag_id, attached)?;
                Ok(json!(true))
            }
            "list_smart_filters" => Ok(serde_json::to_value(self.vault.list_smart_filters())?),
            "upsert_smart_filter" => {
                let filter: SmartFilter = serde_json::from_value(args)?;
                Ok(serde_json::to_value(self.vault.upsert_smart_filter(filter)?)?)
            }
            "delete_smart_filter" => {
                self.vault.delete_smart_filter(req_str(&args, "id")?)?;
                Ok(json!(true))
            }
            "full_text_search" => {
                let q = req_str(&args, "query")?;
                let limit = args.get("limit").and_then(Value::as_u64).unwrap_or(50) as usize;
                Ok(serde_json::to_value(self.vault.full_text_search(q, limit)?)?)
            }
            "add_doc_link" => {
                let link: DocLink = serde_json::from_value(args)?;
                Ok(serde_json::to_value(self.vault.add_doc_link(link)?)?)
            }
            "delete_doc_link" => {
                self.vault.delete_doc_link(req_str(&args, "id")?)?;
                Ok(json!(true))
            }
            "list_doc_links" => Ok(serde_json::to_value(self.vault.list_doc_links())?),
            "get_item_links" => {
                let item_id = req_str(&args, "itemId")?;
                Ok(serde_json::to_value(self.vault.get_item_links(item_id))?)
            }
            "library_citations" => {
                let mut args = args;
                let texts = serde_json::from_value(args["texts"].take())?;
                Ok(serde_json::to_value(self.vault.library_citations(texts)?)?)
            }

            // ---- Importers & Academic Metadata ----
            "save_browser_capture" => {
                let article = serde_json::from_value(args["article"].clone())?;
                let pdf = args.get("pdfPath").and_then(Value::as_str).map(std::path::Path::new);
                let saved = paste_importer::browser::save_capture(&self.vault, article, pdf)?;
                Ok(serde_json::to_value(saved)?)
            }
            "import_pdf" => {
                let path = req_str(&args, "path")?;
                let collection_ids: Vec<String> = args
                    .get("collectionIds")
                    .and_then(|v| serde_json::from_value(v.clone()).ok())
                    .unwrap_or_default();
                let fetch_online = args
                    .get("fetchOnline")
                    .and_then(Value::as_bool)
                    .unwrap_or(true);
                let (item, pages) =
                    import_pdf_to_vault(&self.vault, path, collection_ids, fetch_online)?;
                Ok(json!({ "item": item, "pages": pages }))
            }
            "enrich_by_doi" | "enrich_by_arxiv" | "retrieve_metadata" => {
                let item_id = req_str(&args, "itemId")?;
                let saved = paste_importer::refresh_metadata(
                    &self.vault,
                    item_id,
                    args.get("doi").and_then(Value::as_str),
                    args.get("arxivId").and_then(Value::as_str),
                    args.get("automatic").and_then(Value::as_bool).unwrap_or(false),
                )?;
                Ok(serde_json::to_value(saved)?)
            }
            "import_bibtex" => {
                let bib = req_str(&args, "bibtex")?;
                let collection_ids: Vec<String> = args
                    .get("collectionIds")
                    .and_then(|v| serde_json::from_value(v.clone()).ok())
                    .unwrap_or_default();
                let parsed = parse_bibtex(bib)?;
                let mut saved = Vec::with_capacity(parsed.len());
                for mut item in parsed {
                    item.collection_ids = collection_ids.clone();
                    saved.push(self.vault.upsert_item(item)?);
                }
                Ok(serde_json::to_value(saved)?)
            }
            "export_bibtex" => {
                let items = self.vault.list_all_items()?;
                Ok(json!({ "bibtex": export_bibtex(&items) }))
            }
            "detect_zotero" => Ok(serde_json::to_value(detect_zotero_data_dir())?),
            "sync_zotero" => {
                let dir = match args
                    .get("zoteroDir")
                    .and_then(Value::as_str)
                    .filter(|s| !s.trim().is_empty())
                {
                    Some(d) => d.to_string(),
                    None => detect_zotero_data_dir()
                        .path
                        .ok_or_else(|| anyhow!("未检测到本地 Zotero 数据目录"))?,
                };
                let summary = import_zotero_data_dir(&self.vault, &dir)?;
                Ok(serde_json::to_value(summary)?)
            }
            "import_zotero" => {
                let dir = req_str(&args, "zoteroDir")?;
                let summary = import_zotero_data_dir(&self.vault, dir)?;
                Ok(serde_json::to_value(summary)?)
            }

            // ---- Spatial Canvas (A3/B5 Paper, Ink, Highlights, Typst/MD Notes, Images) ----
            "get_canvas" => {
                let item_id = req_str(&args, "itemId")?;
                Ok(serde_json::to_value(self.vault.get_canvas(item_id)?)?)
            }
            "edit_page" => {
                let item_id = req_str(&args, "itemId")?;
                let count = serde_json::from_value(args["sourceCount"].clone())?;
                let target = req_str(&args, "pageId")?;
                let action = serde_json::from_value(args["action"].clone())?;
                Ok(serde_json::to_value(self.vault.edit_page(item_id, count, target, action)?)?)
            }
            "insert_pdfs" => {
                let item_id = req_str(&args, "itemId")?;
                let count = serde_json::from_value(args["sourceCount"].clone())?;
                let after = req_str(&args, "after")?;
                let files = serde_json::from_value(args["files"].clone())?;
                Ok(serde_json::to_value(self.vault.insert_pdfs(item_id, count, after, files)?)?)
            }
            "edit_pages" => {
                let item_id = req_str(&args, "itemId")?;
                let count = serde_json::from_value(args["sourceCount"].clone())?;
                let batch = serde_json::from_value(args["batch"].clone())?;
                Ok(serde_json::to_value(self.vault.edit_pages(item_id, count, batch)?)?)
            }
            // Build off the Flutter thread. A private temporary file avoids
            // sending an entire PDF through the JSON bridge as base64.
            "start_pdf_export" => {
                let item_id = req_str(&args, "itemId")?.to_owned();
                let layout: ExportLayout = serde_json::from_value(args["layout"].clone())?;
                let pdf_path = args["pdfPath"].as_str().map(PathBuf::from);
                let output = PathBuf::from(req_str(&args, "output")?);
                let mut job = self.pdf_export.lock();
                anyhow::ensure!(job.is_none(), "已有 PDF 正在导出");
                let vault = self.vault.clone();
                *job = Some(std::thread::Builder::new()
                    .name("paste-pdf-export".into())
                    .stack_size(8 * 1024 * 1024)
                    .spawn(move || {
                        let state = vault.get_canvas(&item_id)?;
                        let bibliography = if state.notes.iter().any(|n| n.content.contains('@')) {
                            vault.build_bibtex_string()?
                        } else {
                            String::new()
                        };
                        let typst = TypstEngine::new(Some(vault.root().to_owned()));
                        let bytes = typst.export_canvas_pdf(
                            &state, &layout, pdf_path.as_deref(),
                            |sha| vault.blobs().pdf_path(sha),
                            |img| vault.blobs().image_path(&img.img_sha256, &img.ext),
                            &bibliography,
                        )?;
                        std::fs::File::create_new(output)?.write_all(&bytes)?;
                        Ok(())
                    })?);
                Ok(json!(true))
            }
            "poll_pdf_export" => {
                let mut job = self.pdf_export.lock();
                let running = job.as_ref().ok_or_else(|| anyhow!("没有正在导出的 PDF"))?;
                if !running.is_finished() {
                    return Ok(json!(false));
                }
                job.take().unwrap().join().map_err(|_| anyhow!("PDF 导出意外中断"))??;
                Ok(json!(true))
            }
            "set_sheet_config" => {
                let item_id = req_str(&args, "itemId")?;
                let cfg: SheetConfig = serde_json::from_value(
                    args.get("config")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing config"))?,
                )?;
                self.vault.set_sheet_config(item_id, &cfg)?;
                Ok(json!(true))
            }
            "set_preamble" => {
                let item_id = req_str(&args, "itemId")?;
                let preamble = req_str(&args, "preamble")?;
                self.vault.set_preamble(item_id, preamble)?;
                Ok(json!(true))
            }
            "upsert_stroke" => {
                let item_id = req_str(&args, "itemId")?;
                let stroke: Stroke = serde_json::from_value(
                    args.get("stroke")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing stroke"))?,
                )?;
                self.vault.upsert_stroke(item_id, &stroke)?;
                Ok(json!(true))
            }
            "update_stroke_transform" => {
                let item_id = req_str(&args, "itemId")?;
                let stroke_id = req_str(&args, "strokeId")?;
                let transform: StrokeTransform = serde_json::from_value(
                    args.get("transform")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing transform"))?,
                )?;
                self.vault
                    .update_stroke_transform(item_id, stroke_id, transform)?;
                Ok(json!(true))
            }
            "delete_stroke" => {
                let item_id = req_str(&args, "itemId")?;
                let stroke_id = req_str(&args, "strokeId")?;
                self.vault.delete_stroke(item_id, stroke_id)?;
                Ok(json!(true))
            }
            "upsert_highlight" => {
                let item_id = req_str(&args, "itemId")?;
                let h: Highlight = serde_json::from_value(
                    args.get("highlight")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing highlight"))?,
                )?;
                self.vault.upsert_highlight(item_id, &h)?;
                Ok(json!(true))
            }
            "delete_highlight" => {
                let item_id = req_str(&args, "itemId")?;
                let highlight_id = req_str(&args, "highlightId")?;
                self.vault.delete_highlight(item_id, highlight_id)?;
                Ok(json!(true))
            }
            "upsert_note" => {
                let item_id = req_str(&args, "itemId")?;
                let mut note: NoteBlock = serde_json::from_value(
                    args.get("note")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing note"))?,
                )?;
                if note.id.is_empty() {
                    note.id = new_id();
                }
                self.vault.upsert_note(item_id, &note)?;
                Ok(serde_json::to_value(note)?)
            }
            "update_note_anchor" => {
                let item_id = req_str(&args, "itemId")?;
                let note_id = req_str(&args, "noteId")?;
                let anchor: SpatialAnchor = serde_json::from_value(
                    args.get("anchor")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing anchor"))?,
                )?;
                self.vault.update_note_anchor(item_id, note_id, &anchor)?;
                Ok(json!(true))
            }
            "delete_note" => {
                let item_id = req_str(&args, "itemId")?;
                let note_id = req_str(&args, "noteId")?;
                self.vault.delete_note(item_id, note_id)?;
                Ok(json!(true))
            }
            "upsert_image" => {
                let item_id = req_str(&args, "itemId")?;
                let mut image: ImageBlock = serde_json::from_value(
                    args.get("image")
                        .cloned()
                        .ok_or_else(|| anyhow!("missing image"))?,
                )?;
                if image.id.is_empty() {
                    image.id = new_id();
                }
                self.vault.upsert_image(item_id, &image)?;
                Ok(serde_json::to_value(image)?)
            }
            "delete_image" => {
                let item_id = req_str(&args, "itemId")?;
                let image_id = req_str(&args, "imageId")?;
                self.vault.delete_image(item_id, image_id)?;
                Ok(json!(true))
            }
            "put_image_file" => {
                let path = req_str(&args, "path")?;
                let bytes = std::fs::read(path)?;
                let ext = std::path::Path::new(path)
                    .extension()
                    .and_then(|s| s.to_str())
                    .unwrap_or("png");
                let (sha256, norm_ext, dest) = self.vault.blobs().put_image(&bytes, ext)?;
                Ok(json!({
                    "sha256": sha256,
                    "ext": norm_ext,
                    "path": dest.to_string_lossy(),
                }))
            }
            "index_pdf_page_text" => {
                let item_id = req_str(&args, "itemId")?;
                let page_index = args.get("pageIndex").and_then(Value::as_u64).unwrap_or(0) as u32;
                let text = req_str(&args, "text")?;
                self.vault.index_pdf_page_text(item_id, page_index, text)?;
                Ok(json!(true))
            }

            // ---- Multi-Device Cloud Sync (Google Drive / LocalDir) ----
            "sync_is_running" => Ok(json!(self.sync.is_syncing())),
            "sync_get_status" => Ok(serde_json::to_value(self.sync.get_status()?)?),
            "sync_storage_scan" => Ok(serde_json::to_value(self.sync.manage_storage(None)?)?),
            "sync_storage_trash" => {
                let preview = req_str(&args, "preview")?;
                Ok(serde_json::to_value(
                    self.sync.manage_storage(Some(preview))?,
                )?)
            }
            "sync_save_config" => {
                let raw = args.get("config").cloned().unwrap_or(args);
                let cfg: SyncConfig = serde_json::from_value(raw)?;
                Ok(serde_json::to_value(self.sync.save_config(cfg)?)?)
            }
            "sync_start_gdrive_oauth" => {
                let client_id = req_str(&args, "clientId")?.to_string();
                let client_secret = args
                    .get("clientSecret")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                let root_folder = args
                    .get("rootFolder")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                let (auth_url, redirect_uri) =
                    self.sync
                        .start_gdrive_oauth(client_id, client_secret, root_folder)?;
                Ok(json!({
                    "authUrl": auth_url,
                    "redirectUri": redirect_uri,
                }))
            }
            "sync_complete_gdrive_code" => {
                let code = req_str(&args, "code")?;
                Ok(serde_json::to_value(
                    self.sync.complete_gdrive_oauth_code(code)?,
                )?)
            }
            "sync_disconnect_gdrive" => Ok(serde_json::to_value(self.sync.disconnect_gdrive()?)?),
            "sync_trigger" => Ok(json!({
                "started": self.sync.trigger_sync_background(),
            })),
            "sync_run_blocking" => Ok(serde_json::to_value(self.sync.run_sync_blocking()?)?),
            "sync_fetch_item" => {
                let item_id = req_str(&args, "itemId")?;
                Ok(serde_json::to_value(self.sync.fetch_item(item_id)?)?)
            }

            // ---- CRDT Sync Helpers ----
            "export_catalog_snapshot_b64" => {
                let bytes = self.vault.export_catalog_snapshot()?;
                Ok(json!({ "bytesB64": base64::engine::general_purpose::STANDARD.encode(bytes) }))
            }
            "import_catalog_b64" => {
                let b64 = req_str(&args, "bytesB64")?;
                let bytes = base64::engine::general_purpose::STANDARD.decode(b64)?;
                self.vault.import_catalog_bytes(&bytes)?;
                Ok(json!(true))
            }
            "write_open_exports" => {
                let bib_path = self.vault.write_open_exports()?;
                Ok(json!({ "bibtexPath": bib_path.to_string_lossy() }))
            }
            "seed_demo_workspace" => {
                let item = self.seed_demo_workspace()?;
                Ok(serde_json::to_value(item)?)
            }
            _ => Err(anyhow!("unknown paste_ffi method: {method}")),
        }
    }

    /// Generate a real 2-page B5 research paper PDF + hierarchical collections + multi-belonging
    /// + initial A3 margin Typst/Markdown derivations & ink sketch so users can immediately test
    /// the entire Paste workflow offline.
    fn seed_demo_workspace(&self) -> Result<Item> {
        let c_ai = self
            .vault
            .create_collection(None, "AI & Machine Learning", "psychology", "#4338CA", 0)?;
        let c_gen = self.vault.create_collection(
            Some(&c_ai.id),
            "Generative Models & SDEs",
            "auto_awesome",
            "#7C3AED",
            0,
        )?;
        let c_math = self.vault.create_collection(
            None,
            "Stochastic Calculus & Theory",
            "functions",
            "#047857",
            1,
        )?;

        let t_math = self.vault.upsert_tag(Tag {
            id: new_id(),
            name: "Heavy Math".into(),
            color: "#D97706".into(),
        })?;
        let t_core = self.vault.upsert_tag(Tag {
            id: new_id(),
            name: "Must Read".into(),
            color: "#DC2626".into(),
        })?;

        // Saved Search (Smart Filter)
        self.vault.upsert_smart_filter(SmartFilter {
            id: new_id(),
            name: "Active Deep Reading".into(),
            icon: "local_fire_department".into(),
            query: FilterQuery {
                statuses: vec![ReadingStatus::Reading, ReadingStatus::Reproducing],
                ..Default::default()
            },
            sort_order: 0,
        })?;

        let demo_typst_paper = r#"
#set page(paper: "iso-b5", margin: (x: 42pt, y: 46pt))
#set text(font: "Libertinus Serif", size: 9.5pt)
#set par(justify: true, leading: 0.62em)
#show math.equation: set text(font: "New Computer Modern Math")

#align(center)[
  #text(size: 14pt, weight: "bold")[Score-Based Generative Modeling via Reverse-Time Stochastic Differential Equations]
  #v(6pt)
  #text(size: 9.5pt, style: "italic")[Yang Song, Jascha Sohl-Dickstein, Diederik P. Kingma, Abhishek Kumar, Stefano Ermon, Ben Poole]
  #v(3pt)
  #text(size: 8.5pt, fill: luma(90))[Stanford University & Google Brain · ICLR 2021]
]

#v(8pt)
#block(inset: (x: 12pt, y: 6pt), fill: luma(246), radius: 3pt)[
  *Abstract.* Creating noise from data is easy; creating data from noise is generative modeling. We present a stochastic differential equation (SDE) framework that smoothly transforms a complex data distribution to a known prior distribution by slowly injecting noise, and a corresponding reverse-time SDE that transforms the prior distribution back into the data distribution by slowly removing the noise.
]

#v(8pt)
= 1. Forward Perturbation SDE

Consider a diffusion process $\{x(t)\}_{t=0}^T$ indexed by continuous time $t in [0, T]$, such that $x(0) tilde p_0$ is the data distribution and $x(T) tilde p_T$ is an unstructured prior distribution (e.g., an isotropic Gaussian). The process is governed by the Itô SDE:
$ dif x = f(x, t) dif t + g(t) dif w, $
where $w$ is the standard Wiener process, $f(dot, t): RR^d -> RR^d$ is the *drift coefficient*, and $g(t) in RR$ is the *diffusion coefficient*.

= 2. Reverse-Time SDE & Score Matching

A remarkable classical result by Anderson (1982) states that the reverse of a diffusion process is also a diffusion process, running backwards in time and governed by the reverse-time SDE:
$ dif x = [f(x, t) - g(t)^2 nabla_x log p_t(x)] dif t + g(t) dif overline(w), $
where $overline(w)$ is a standard Wiener process when time flows backwards from $T$ to $0$, and $dif t$ is an infinitesimal negative timestep. Once the score function $nabla_x log p_t(x)$ is known for all $t$, we can derive the reverse diffusion process and simulate it to sample from $p_0$.

To estimate $nabla_x log p_t(x)$, we train a time-dependent score-based model $s_theta(x, t)$ via denoising score matching:
$ theta^* = arg min_theta EE_(t tilde cal(U)(0, T)) { lambda(t) EE_(x(0)) EE_(x(t)|x(0)) [ norm(s_theta(x(t), t) - nabla_(x(t)) log p_(0t)(x(t) | x(0)))_2^2 ] }. $

#pagebreak()

= 3. Probability Flow ODE

For every diffusion process, there exists a corresponding deterministic process whose trajectories share the same marginal probability densities $\{p_t(x)\}_{t=0}^T$ as the SDE. This deterministic process satisfies the *Probability Flow ODE*:
$ dif x = [f(x, t) - 1/2 g(t)^2 nabla_x log p_t(x)] dif t. $

*Theorem 1 (Exact Likelihood Evaluation).* Leveraging the instantaneous change-of-variables formula from neural ODEs, the log-likelihood of any data point $x(0)$ under the Probability Flow ODE is given by:
$ log p_0(x(0)) = log p_T(x(T)) + integral_0^T nabla dot tilde(f)_theta(x(t), t) dif t, $
where $tilde(f)_theta(x, t) = f(x, t) - 1/2 g(t)^2 s_theta(x, t)$ and the divergence trace is estimated efficiently using the Hutchinson trace estimator.

= 4. Variance Preserving (VP) vs. Variance Exploding (VE) SDEs

- *VE SDE (SMLD limit)*: $dif x = sqrt((dif [sigma^2(t)]) / (dif t)) dif w$, with $f(x, t) = 0$.
- *VP SDE (DDPM limit)*: $dif x = -1/2 beta(t) x dif t + sqrt(beta(t)) dif w$, preserving unit variance as $t -> T$.

Both discretizations unify previous score-based and denoising diffusion models under a single continuous-time mathematical roof, enabling predictor-corrector samplers and controllable conditional generation.
"#;

        let pdf_bytes = self.typst.compile_to_pdf(demo_typst_paper)?;
        let (pdf_sha, _) = self.vault.blobs().put_pdf(&pdf_bytes)?;

        // Seed a second reference paper so bidirectional linking & @citekey work out of the box!
        let mut ref_item = Item::new(new_id(), "Denoising Diffusion Probabilistic Models".into());
        ref_item.authors = vec![
            paste_model::Author {
                given: "Jonathan".into(),
                family: "Ho".into(),
            },
            paste_model::Author {
                given: "Ajay".into(),
                family: "Jain".into(),
            },
            paste_model::Author {
                given: "Pieter".into(),
                family: "Abbeel".into(),
            },
        ];
        ref_item.year = Some(2020);
        ref_item.venue = "NeurIPS".into();
        ref_item.citekey = "ho2020ddpm".into();
        ref_item.doi = Some("10.48550/arXiv.2006.11239".into());
        ref_item.arxiv_id = Some("2006.11239".into());
        ref_item.reading_status = ReadingStatus::Read;
        ref_item.collection_ids = vec![c_gen.id.clone()];
        ref_item.tag_ids = vec![t_core.id.clone()];
        let ref_item = self.vault.upsert_item(ref_item)?;

        let mut demo_item = Item::new(
            new_id(),
            "Score-Based Generative Modeling through Stochastic Differential Equations".into(),
        );
        demo_item.pdf_sha256 = Some(pdf_sha);
        demo_item.page_count = 2;
        demo_item.citekey = "song2021sde".into();
        demo_item.item_type = paste_model::ItemType::Inproceedings;
        demo_item.authors = vec![
            paste_model::Author {
                given: "Yang".into(),
                family: "Song".into(),
            },
            paste_model::Author {
                given: "Jascha".into(),
                family: "Sohl-Dickstein".into(),
            },
            paste_model::Author {
                given: "Diederik P.".into(),
                family: "Kingma".into(),
            },
        ];
        demo_item.year = Some(2021);
        demo_item.venue = "ICLR".into();
        demo_item.arxiv_id = Some("2011.13456".into());
        demo_item.abstract_text = "Unifies score-based generative models and diffusion models via forward/reverse-time SDEs and Probability Flow ODEs.".into();
        demo_item.reading_status = ReadingStatus::Reading;
        demo_item.starred = true;
        // One paper in TWO collections simultaneously (一文多归属)!
        demo_item.collection_ids = vec![c_gen.id.clone(), c_math.id.clone()];
        demo_item.tag_ids = vec![t_math.id.clone(), t_core.id.clone()];
        let demo_item = self.vault.upsert_item(demo_item)?;

        // Bidirectional link between Song2021 and Ho2020
        self.vault.add_doc_link(DocLink {
            id: new_id(),
            src_item_id: demo_item.id.clone(),
            src_block_id: Some("demo_note_typst".into()),
            dst_item_id: ref_item.id.clone(),
            dst_page: Some(0),
            label: "VP-SDE generalizes DDPM (@ho2020ddpm)".into(),
            created_at: paste_model::now_ms(),
        })?;

        // Index PDF text for instant search
        self.vault.index_pdf_page_text(
            &demo_item.id,
            0,
            "Score-Based Generative Modeling Reverse-Time SDE Anderson 1982 denoising score matching",
        )?;
        self.vault.index_pdf_page_text(
            &demo_item.id,
            1,
            "Probability Flow ODE Exact Likelihood Evaluation Hutchinson trace estimator VP SDE VE SDE",
        )?;

        // Populate A3 right-margin Typst derivation + left-margin Markdown card + callout highlight!
        self.vault.set_preamble(
            &demo_item.id,
            "#let E = math.bb(\"E\")\n#let KL = math.op(\"KL\")",
        )?;

        self.vault.upsert_highlight(
            &demo_item.id,
            &Highlight {
                id: "demo_hl_1".into(),
                page_index: 0,
                rects: vec![paste_model::RectPt::new(115.0, 412.0, 270.0, 22.0)],
                selected_text: "dx = [f(x, t) - g(t)^2 grad log p_t(x)] dt + g(t) dw_bar".into(),
                color_argb: 0x66FDE047,
                linked_note_id: Some("demo_note_typst".into()),
                created_at: paste_model::now_ms(),
            },
        )?;

        self.vault.upsert_note(
            &demo_item.id,
            &NoteBlock {
                id: "demo_note_typst".into(),
                format: paste_model::NoteFormat::Typst,
                anchor: SpatialAnchor {
                    page_index: 0,
                    x_pt: 530.0,
                    y_pt: 335.0,
                    width_pt: 430.0,
                    min_height_pt: None,
                    target_rect: Some(paste_model::RectPt::new(115.0, 412.0, 270.0, 22.0)),
                    show_connector: true,
                },
                content: r#"= Reverse-Time SDE 推导备忘 (Fokker-Planck)
与 @ho2020ddpm 的离散马尔可夫链相比，连续时间前向边际密度 $p_t(x)$ 满足 Fokker-Planck PDE：
$ (partial p_t) / (partial t) = - nabla dot (f p_t) + 1/2 g(t)^2 Delta p_t $
利用恒等式 $Delta p_t = nabla dot (p_t nabla log p_t)$ 重排：
$ (partial p_t) / (partial t) = - nabla dot [ (f - g(t)^2 nabla log p_t) p_t ] - 1/2 g(t)^2 Delta p_t $
令 $tau = T - t$ 反向演化，即得 Anderson 逆向 SDE 与无噪 Probability Flow ODE（系数 $1/2$）！"#.into(),
                style: paste_model::NoteStyle::default(),
                created_at: paste_model::now_ms(),
                updated_at: paste_model::now_ms(),
            },
        )?;

        self.vault.upsert_note(
            &demo_item.id,
            &NoteBlock {
                id: "demo_note_md".into(),
                format: paste_model::NoteFormat::Markdown,
                anchor: SpatialAnchor {
                    page_index: 0,
                    x_pt: -165.0,
                    y_pt: 185.0,
                    width_pt: 152.0,
                    min_height_pt: None,
                    target_rect: None,
                    show_connector: false,
                },
                content: r#"### 精读清单
- [x] Forward Itô SDE
- [x] Reverse-Time Score
- [ ] Check $\nabla \cdot \tilde{f}_\theta$ trace trick
- 关联 [[ho2020ddpm]]"#.into(),
                style: paste_model::NoteStyle {
                    bg_color_argb: 0xFFF5F3FF,
                    border_color_argb: 0xFFC4B5FD,
                    collapsed: false,
                    z_index: 12,
                },
                created_at: paste_model::now_ms(),
                updated_at: paste_model::now_ms(),
            },
        )?;

        Ok(demo_item)
    }

    pub fn render_typst(&self, mut req: RenderRequest) -> Result<(RenderMeta, Vec<u8>)> {
        if req.bibliography_bib.is_empty() && req.source.contains('@') {
            req.bibliography_bib = self.vault.build_bibtex_string().unwrap_or_default();
        }
        let bmp = self.typst.render_block(&req)?;
        let ok = bmp.width_px > 0 && bmp.height_px > 0;
        let meta = RenderMeta {
            ok,
            width_px: bmp.width_px,
            height_px: bmp.height_px,
            width_pt: bmp.width_pt,
            height_pt: bmp.height_pt,
            diagnostics: bmp.diagnostics.clone(),
            elapsed_ms: bmp.elapsed_ms,
        };
        Ok((meta, bmp.rgba_bytes.clone()))
    }
}

fn req_str<'a>(args: &'a Value, key: &str) -> Result<&'a str> {
    args.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("missing string argument `{key}`"))
}

fn to_c_string(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new("{\"ok\":false,\"error\":\"null byte in json\"}").unwrap())
        .into_raw()
}

// ============================================================================
// C-ABI Exports for Flutter (`dart:ffi`)
// ============================================================================

#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_engine_open(vault_path_utf8: *const c_char) -> *mut PasteEngine {
    if vault_path_utf8.is_null() {
        return std::ptr::null_mut();
    }
    let Ok(path) = unsafe { CStr::from_ptr(vault_path_utf8) }.to_str() else {
        return std::ptr::null_mut();
    };
    match PasteEngine::open(path) {
        Ok(engine) => Box::into_raw(Box::new(engine)),
        Err(_) => std::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_engine_close(handle: *mut PasteEngine) {
    if !handle.is_null() {
        unsafe {
            drop(Box::from_raw(handle));
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_engine_invoke(
    handle: *mut PasteEngine,
    method_utf8: *const c_char,
    args_json_utf8: *const c_char,
) -> *mut c_char {
    if handle.is_null() || method_utf8.is_null() {
        return to_c_string(json!({"ok": false, "error": "null engine or method"}).to_string());
    }
    let engine = unsafe { &*handle };
    let method = match unsafe { CStr::from_ptr(method_utf8) }.to_str() {
        Ok(s) => s,
        Err(e) => return to_c_string(json!({"ok": false, "error": e.to_string()}).to_string()),
    };
    let args: Value = if args_json_utf8.is_null() {
        Value::Null
    } else {
        match unsafe { CStr::from_ptr(args_json_utf8) }
            .to_str()
            .map_err(|e| anyhow!(e.to_string()))
            .and_then(|s| {
                if s.trim().is_empty() {
                    Ok(Value::Null)
                } else {
                    Ok(serde_json::from_str(s)?)
                }
            }) {
            Ok(v) => v,
            Err(e) => {
                return to_c_string(json!({"ok": false, "error": e.to_string()}).to_string());
            }
        }
    };

    match engine.invoke(method, args) {
        Ok(data) => to_c_string(json!({"ok": true, "data": data}).to_string()),
        Err(e) => to_c_string(json!({"ok": false, "error": e.to_string()}).to_string()),
    }
}

/// Zero-copy raw RGBA8888 offline Typst / Markdown-with-MiTeX renderer.
/// Caller frees `*out_meta_json` via `paste_string_free` and `*out_pixels_ptr` via `paste_bytes_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_engine_render_typst(
    handle: *mut PasteEngine,
    req_json_utf8: *const c_char,
    out_meta_json: *mut *mut c_char,
    out_pixels_ptr: *mut *mut u8,
    out_pixels_len: *mut usize,
) -> i32 {
    if handle.is_null()
        || req_json_utf8.is_null()
        || out_meta_json.is_null()
        || out_pixels_ptr.is_null()
        || out_pixels_len.is_null()
    {
        return -1;
    }

    unsafe {
        *out_meta_json = std::ptr::null_mut();
        *out_pixels_ptr = std::ptr::null_mut();
        *out_pixels_len = 0;
    }

    let engine = unsafe { &*handle };
    let req_str = match unsafe { CStr::from_ptr(req_json_utf8) }.to_str() {
        Ok(s) => s,
        Err(e) => {
            unsafe {
                *out_meta_json =
                    to_c_string(json!({"ok": false, "error": e.to_string()}).to_string());
            }
            return -2;
        }
    };

    let req: RenderRequest = match serde_json::from_str(req_str) {
        Ok(r) => r,
        Err(e) => {
            unsafe {
                *out_meta_json =
                    to_c_string(json!({"ok": false, "error": e.to_string()}).to_string());
            }
            return -3;
        }
    };

    match engine.render_typst(req) {
        Ok((meta, pixels)) => {
            let meta_str = serde_json::to_string(&meta).unwrap_or_else(|_| "{}".into());
            let mut boxed = pixels.into_boxed_slice();
            let len = boxed.len();
            let ptr = if len == 0 {
                std::ptr::null_mut()
            } else {
                let p = boxed.as_mut_ptr();
                std::mem::forget(boxed);
                p
            };
            unsafe {
                *out_meta_json = to_c_string(meta_str);
                *out_pixels_ptr = ptr;
                *out_pixels_len = len;
            }
            0
        }
        Err(e) => {
            unsafe {
                *out_meta_json =
                    to_c_string(json!({"ok": false, "error": e.to_string()}).to_string());
            }
            -4
        }
    }
}

/// Fast binary upload for pasted clipboard / camera images into content-addressed `blobs/img/`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_engine_put_image_bytes(
    handle: *mut PasteEngine,
    bytes_ptr: *const u8,
    bytes_len: usize,
    ext_utf8: *const c_char,
) -> *mut c_char {
    if handle.is_null() || bytes_ptr.is_null() || bytes_len == 0 {
        return to_c_string(json!({"ok": false, "error": "empty image buffer"}).to_string());
    }
    let engine = unsafe { &*handle };
    let ext = if ext_utf8.is_null() {
        "png"
    } else {
        unsafe { CStr::from_ptr(ext_utf8) }.to_str().unwrap_or("png")
    };
    let bytes = unsafe { slice::from_raw_parts(bytes_ptr, bytes_len) };
    match engine.vault.blobs().put_image(bytes, ext) {
        Ok((sha256, norm_ext, dest)) => to_c_string(
            json!({
                "ok": true,
                "data": {
                    "sha256": sha256,
                    "ext": norm_ext,
                    "path": dest.to_string_lossy(),
                }
            })
            .to_string(),
        ),
        Err(e) => to_c_string(json!({"ok": false, "error": e.to_string()}).to_string()),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            drop(CString::from_raw(ptr));
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn paste_bytes_free(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        unsafe {
            let slice_ptr = std::ptr::slice_from_raw_parts_mut(ptr, len);
            drop(Box::from_raw(slice_ptr));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn engine_supports_shared_calls_from_flutter_workers() {
        fn assert_sync<T: Sync>() {}
        assert_sync::<PasteEngine>();
    }

    #[test]
    fn ffi_engine_end_to_end_library_canvas_and_typst() {
        let dir = tempdir().unwrap();
        let engine = PasteEngine::open(dir.path().to_str().unwrap()).unwrap();

        let col = engine
            .invoke(
                "create_collection",
                json!({ "name": "Reinforcement Learning", "color": "#0EA5E9" }),
            )
            .unwrap();
        let col_id = col["id"].as_str().unwrap().to_string();

        let imported = engine
            .invoke(
                "import_bibtex",
                json!({
                    "bibtex": "@article{sutton2018rl, title={Reinforcement Learning: An Introduction}, author={Sutton, Richard S. and Barto, Andrew G.}, year={2018}}",
                    "collectionIds": [col_id],
                }),
            )
            .unwrap();
        let item_id = imported[0]["id"].as_str().unwrap().to_string();

        // Render a Typst note citing `@sutton2018rl` straight from the vault!
        let (meta, rgba) = engine
            .render_typst(RenderRequest {
                format: paste_model::NoteFormat::Typst,
                source: "Bellman optimality equation in @sutton2018rl:\n$ V^*(s) = max_a sum_(s', r) p(s', r | s, a) [r + gamma V^*(s')] $".into(),
                preamble: String::new(),
                bibliography_bib: String::new(),
                width_pt: 380.0,
                dpi_scale: 2.0,
                dark_mode: false,
            })
            .unwrap();

        assert!(meta.ok, "typst render failed: {:?}", meta.diagnostics);
        assert!(meta.width_px > 200);
        assert!(!rgba.is_empty());

        let queried = engine
            .invoke("query_items", json!({ "text": "Reinforcement" }))
            .unwrap();
        assert_eq!(queried.as_array().unwrap().len(), 1);
        assert_eq!(queried[0]["id"].as_str().unwrap(), item_id);
    }
}
