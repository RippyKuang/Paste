use crate::catalog::{val_bool, val_bytes, val_f32, val_i64, val_str};
use crate::pages::PageOrder;
use anyhow::{Result, anyhow};
use loro::{ExportMode, LoroDoc, LoroValue, VersionVector};
use paste_model::{
    CanvasSizeMode, CanvasState, Highlight, ImageBlock, NoteBlock, NoteFormat, NoteStyle,
    PageAction, PageBatch, PageBatchAction, PaperBackground, RectPt, SheetConfig, SpatialAnchor,
    Stroke, StrokeTool, StrokeTransform, decode_stroke_points, encode_stroke_points, new_id,
    now_ms,
};
use std::sync::RwLock;

/// Per-paper spatial canvas CRDT document.
/// - Strokes: atomic per-stroke LoroMap entries with compact quantized binary point blobs.
/// - Notes: nested `LoroText` (Fugue CRDT) so concurrent Desktop + Tablet edits merge cleanly.
/// - Images & Highlights: anchored in page-local PDF points (`pt`).
pub struct CanvasCrdt {
    item_id: String,
    doc: LoroDoc,
    order: RwLock<PageOrder>,
}

/// File references also cover pages that can be restored by page actions.
#[derive(Default)]
pub struct CanvasAttachments {
    pub pdfs: Vec<String>,
    pub images: Vec<(String, String)>,
}

impl CanvasCrdt {
    pub fn new(item_id: String) -> Self {
        let doc = LoroDoc::new();
        Self {
            item_id,
            doc,
            order: RwLock::default(),
        }
    }

    pub fn with_peer_id(item_id: String, peer_id: u64) -> Result<Self> {
        let canvas = Self::new(item_id);
        canvas
            .doc
            .set_peer_id(peer_id)
            .map_err(|e| anyhow!("failed to set canvas peer_id: {e}"))?;
        Ok(canvas)
    }

    pub fn from_bytes(item_id: String, bytes: &[u8]) -> Result<Self> {
        let canvas = Self::new(item_id);
        canvas.import_bytes(bytes)?;
        Ok(canvas)
    }

    pub fn item_id(&self) -> &str {
        &self.item_id
    }

    pub fn import_bytes(&self, bytes: &[u8]) -> Result<()> {
        if !bytes.is_empty() {
            self.doc
                .import(bytes)
                .map_err(|e| anyhow!("failed to import canvas updates: {e}"))?;
            *self.order.write().unwrap() = PageOrder::load(&self.doc);
        }
        Ok(())
    }

    pub fn export_snapshot(&self) -> Result<Vec<u8>> {
        self.doc
            .export(ExportMode::Snapshot)
            .map_err(|e| anyhow!("failed to export canvas snapshot: {e}"))
    }

    pub fn export_updates_since(&self, vv: &VersionVector) -> Result<Vec<u8>> {
        self.doc
            .export(ExportMode::updates(vv))
            .map_err(|e| anyhow!("failed to export canvas updates: {e}"))
    }

    pub fn version_vector(&self) -> VersionVector {
        self.doc.oplog_vv()
    }

    pub fn edit_page(&self, source_count: u32, target: &str, action: PageAction) -> Result<()> {
        self.order
            .write()
            .unwrap()
            .edit(&self.doc, source_count, target, action)
    }

    pub fn insert_pdfs(&self, source_count: u32, after: &str, files: Vec<(String, u32)>) -> Result<()> {
        self.order.write().unwrap().insert_pdfs(&self.doc, source_count, after, files)
    }

    pub fn edit_pages(&self, source_count: u32, batch: PageBatch) -> Result<()> {
        let original = (batch.action == PageBatchAction::Copy).then(|| self.snapshot());
        let copies = self
            .order
            .write()
            .unwrap()
            .edit_batch(&self.doc, source_count, batch)?;
        let Some(original) = original else {
            return Ok(());
        };
        // Each annotation must be independently editable on the copied sheet.
        // Image data stays content-addressed. Remap links to copied notes.
        let mut links = std::collections::HashMap::new();
        for mut note in original.notes {
            if let Some(&index) = copies.get(&note.anchor.page_index) {
                let id = new_id();
                links.insert(note.id, id.clone());
                note.id = id;
                note.anchor.page_index = index;
                self.upsert_note(&note)?;
            }
        }
        for mut h in original.highlights {
            if let Some(&index) = copies.get(&h.page_index) {
                h.id = new_id();
                h.page_index = index;
                h.linked_note_id = h.linked_note_id.and_then(|id| links.get(&id).cloned());
                self.upsert_highlight(&h)?;
            }
        }
        for mut stroke in original.strokes {
            if let Some(&index) = copies.get(&stroke.page_index) {
                stroke.id = new_id();
                stroke.page_index = index;
                self.upsert_stroke(&stroke)?;
            }
        }
        for mut image in original.images {
            if let Some(&index) = copies.get(&image.page_index) {
                image.id = new_id();
                image.page_index = index;
                self.upsert_image(&image)?;
            }
        }
        Ok(())
    }

    pub fn update_pdf_page_count(&self, count: u32) -> Result<()> {
        let mut order = self.order.write().unwrap();
        if count > 0 && !order.pages.is_empty() {
            self.doc
                .get_map("page_settings")
                .insert("sourceCount", count as i64)?;
            self.doc.commit();
            *order = PageOrder::load(&self.doc);
        }
        Ok(())
    }

    // ---- Sheet Config (Customizable Canvas Size & Margin Layout) ----

    pub fn set_sheet_config(&self, cfg: &SheetConfig) -> Result<()> {
        let map = self.doc.get_map("sheet_config");
        map.insert("sizeMode", serde_json::to_string(&cfg.size_mode)?)?;
        map.insert("presetName", cfg.preset_name.as_str())?;
        map.insert("customWidthPt", cfg.custom_width_pt as f64)?;
        map.insert("customHeightPt", cfg.custom_height_pt as f64)?;
        map.insert("pdfAnchorXRatio", cfg.pdf_anchor_x_ratio as f64)?;
        map.insert("leftMarginPt", cfg.left_margin_pt as f64)?;
        map.insert("rightMarginPt", cfg.right_margin_pt as f64)?;
        map.insert("topMarginPt", cfg.top_margin_pt as f64)?;
        map.insert("bottomMarginPt", cfg.bottom_margin_pt as f64)?;
        map.insert("pageGapPt", cfg.page_gap_pt as f64)?;
        map.insert("bgPattern", serde_json::to_string(&cfg.bg_pattern)?)?;
        self.doc.commit();
        Ok(())
    }

    pub fn get_sheet_config(&self) -> SheetConfig {
        let map = self.doc.get_map("sheet_config");
        let mut cfg = SheetConfig::default();
        if let LoroValue::Map(m) = map.get_deep_value() {
            if let Some(s) = val_str(m.get("sizeMode")) {
                if let Ok(mode) = serde_json::from_str::<CanvasSizeMode>(&s) {
                    cfg.size_mode = mode;
                }
            }
            if let Some(s) = val_str(m.get("presetName")) {
                cfg.preset_name = s;
            }
            if let Some(v) = val_f32(m.get("customWidthPt")) {
                cfg.custom_width_pt = v;
            }
            if let Some(v) = val_f32(m.get("customHeightPt")) {
                cfg.custom_height_pt = v;
            }
            if let Some(v) = val_f32(m.get("pdfAnchorXRatio")) {
                cfg.pdf_anchor_x_ratio = v;
            }
            if let Some(v) = val_f32(m.get("leftMarginPt")) {
                cfg.left_margin_pt = v;
            }
            if let Some(v) = val_f32(m.get("rightMarginPt")) {
                cfg.right_margin_pt = v;
            }
            if let Some(v) = val_f32(m.get("topMarginPt")) {
                cfg.top_margin_pt = v;
            }
            if let Some(v) = val_f32(m.get("bottomMarginPt")) {
                cfg.bottom_margin_pt = v;
            }
            if let Some(v) = val_f32(m.get("pageGapPt")) {
                cfg.page_gap_pt = v;
            }
            if let Some(s) = val_str(m.get("bgPattern")) {
                if let Ok(pat) = serde_json::from_str::<PaperBackground>(&s) {
                    cfg.bg_pattern = pat;
                }
            }
        }
        cfg
    }

    // ---- Document Typst Preamble ----

    pub fn set_preamble(&self, preamble: &str) -> Result<()> {
        let text = self.doc.get_text("preamble");
        text.update(preamble, Default::default())
            .map_err(|e| anyhow!("failed to update preamble text: {e}"))?;
        self.doc.commit();
        Ok(())
    }

    pub fn get_preamble(&self) -> String {
        self.doc.get_text("preamble").to_string()
    }

    // ---- Vector Ink Strokes ----

    pub fn upsert_stroke(&self, stroke: &Stroke) -> Result<()> {
        let page_id = self.order.read().unwrap().id_at(stroke.page_index)?;
        let strokes = self.doc.get_map("strokes");
        let entry = strokes.ensure_mergeable_map(&stroke.id)?;
        entry.insert("pageId", page_id)?;
        entry.insert("id", stroke.id.as_str())?;
        entry.insert("pageIndex", stroke.page_index as i64)?;
        entry.insert("tool", serde_json::to_string(&stroke.tool)?)?;
        entry.insert("colorArgb", stroke.color_argb as i64)?;
        entry.insert("baseWidthPt", stroke.base_width_pt as f64)?;
        entry.insert("opacity", stroke.opacity as f64)?;
        let blob = encode_stroke_points(&stroke.points);
        entry.insert("pointsBlob", LoroValue::Binary(blob.into()))?;
        entry.insert("bboxJson", serde_json::to_string(&stroke.bbox)?)?;
        entry.insert("transformJson", serde_json::to_string(&stroke.transform)?)?;
        entry.insert("zIndex", stroke.z_index as i64)?;
        entry.insert("createdAt", stroke.created_at)?;
        self.doc.commit();
        Ok(())
    }

    pub fn update_stroke_transform(
        &self,
        stroke_id: &str,
        transform: StrokeTransform,
    ) -> Result<()> {
        let strokes = self.doc.get_map("strokes");
        let entry = strokes.ensure_mergeable_map(stroke_id)?;
        entry.insert("transformJson", serde_json::to_string(&transform)?)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_stroke(&self, stroke_id: &str) -> Result<()> {
        let strokes = self.doc.get_map("strokes");
        strokes.delete(stroke_id)?;
        self.doc.commit();
        Ok(())
    }

    // ---- PDF Highlights ----

    pub fn upsert_highlight(&self, h: &Highlight) -> Result<()> {
        let page_id = self.order.read().unwrap().id_at(h.page_index)?;
        let map = self.doc.get_map("highlights");
        let entry = map.ensure_mergeable_map(&h.id)?;
        entry.insert("pageId", page_id)?;
        entry.insert("id", h.id.as_str())?;
        entry.insert("pageIndex", h.page_index as i64)?;
        entry.insert("rectsJson", serde_json::to_string(&h.rects)?)?;
        entry.insert("selectedText", h.selected_text.as_str())?;
        entry.insert("colorArgb", h.color_argb as i64)?;
        match &h.linked_note_id {
            Some(nid) => entry.insert("linkedNoteId", nid.as_str())?,
            None => entry.insert("linkedNoteId", LoroValue::Null)?,
        }
        entry.insert("createdAt", h.created_at)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_highlight(&self, highlight_id: &str) -> Result<()> {
        let map = self.doc.get_map("highlights");
        map.delete(highlight_id)?;
        self.doc.commit();
        Ok(())
    }

    // ---- Markdown & Typst Spatial Note Blocks ----

    pub fn upsert_note(&self, note: &NoteBlock) -> Result<()> {
        let page_id = self.order.read().unwrap().id_at(note.anchor.page_index)?;
        let notes = self.doc.get_map("notes");
        let entry = notes.ensure_mergeable_map(&note.id)?;
        entry.insert("pageId", page_id)?;
        entry.insert("id", note.id.as_str())?;
        entry.insert("format", serde_json::to_string(&note.format)?)?;
        entry.insert("anchorJson", serde_json::to_string(&note.anchor)?)?;
        entry.insert("styleJson", serde_json::to_string(&note.style)?)?;
        entry.insert("createdAt", note.created_at)?;
        entry.insert("updatedAt", now_ms())?;

        // Nested Fugue Text CRDT for character-level conflict-free merging!
        let text = entry.ensure_mergeable_text("content")?;
        text.update(&note.content, Default::default())
            .map_err(|e| anyhow!("failed to update note content CRDT: {e}"))?;

        self.doc.commit();
        Ok(())
    }

    pub fn update_note_anchor(&self, note_id: &str, anchor: &SpatialAnchor) -> Result<()> {
        let page_id = self.order.read().unwrap().id_at(anchor.page_index)?;
        let notes = self.doc.get_map("notes");
        let entry = notes.ensure_mergeable_map(note_id)?;
        entry.insert("pageId", page_id)?;
        entry.insert("anchorJson", serde_json::to_string(anchor)?)?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn update_note_content(&self, note_id: &str, content: &str) -> Result<()> {
        let notes = self.doc.get_map("notes");
        let entry = notes.ensure_mergeable_map(note_id)?;
        let text = entry.ensure_mergeable_text("content")?;
        text.update(content, Default::default())
            .map_err(|e| anyhow!("failed to update note text: {e}"))?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_note(&self, note_id: &str) -> Result<()> {
        let notes = self.doc.get_map("notes");
        notes.delete(note_id)?;
        self.doc.commit();
        Ok(())
    }

    // ---- Visual Image Blocks ----

    pub fn upsert_image(&self, img: &ImageBlock) -> Result<()> {
        let page_id = self.order.read().unwrap().id_at(img.page_index)?;
        let images = self.doc.get_map("images");
        let entry = images.ensure_mergeable_map(&img.id)?;
        entry.insert("pageId", page_id)?;
        entry.insert("id", img.id.as_str())?;
        entry.insert("imgSha256", img.img_sha256.as_str())?;
        entry.insert("ext", img.ext.as_str())?;
        entry.insert("pageIndex", img.page_index as i64)?;
        entry.insert("xPt", img.x_pt as f64)?;
        entry.insert("yPt", img.y_pt as f64)?;
        entry.insert("widthPt", img.width_pt as f64)?;
        entry.insert("heightPt", img.height_pt as f64)?;
        entry.insert("rotationDeg", img.rotation_deg as f64)?;
        entry.insert("caption", img.caption.as_str())?;
        match &img.target_rect {
            Some(r) => entry.insert("targetRectJson", serde_json::to_string(r)?)?,
            None => entry.insert("targetRectJson", LoroValue::Null)?,
        }
        entry.insert("showConnector", img.show_connector)?;
        entry.insert("zIndex", img.z_index as i64)?;
        entry.insert("createdAt", img.created_at)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_image(&self, image_id: &str) -> Result<()> {
        let images = self.doc.get_map("images");
        images.delete(image_id)?;
        self.doc.commit();
        Ok(())
    }

    /// A cleanup inventory must not silently use an incomplete chain of updates.
    pub fn from_updates(item_id: String, updates: &[Vec<u8>]) -> Result<Self> {
        let canvas = Self::new(item_id);
        let status = canvas.doc.import_batch(updates)?;
        anyhow::ensure!(status.pending.is_none(), "云端画布缺少部分更新，请先同步");
        *canvas.order.write().unwrap() = PageOrder::load(&canvas.doc);
        Ok(canvas)
    }

    /// Avoid decoding every stroke or rendering notes to find attachment keys.
    pub fn attachments(&self) -> CanvasAttachments {
        let mut refs = CanvasAttachments::default();
        for source in &self.order.read().unwrap().pdf_sources {
            refs.pdfs.push(source.sha256.clone());
        }
        if let LoroValue::Map(images) = self.doc.get_map("images").get_deep_value() {
            for image in images.values() {
                if let LoroValue::Map(fields) = image
                    && let Some(sha) = val_str(fields.get("imgSha256"))
                {
                    refs.images.push((
                        sha,
                        val_str(fields.get("ext")).unwrap_or_else(|| "png".into()),
                    ));
                }
            }
        }
        refs
    }

    // ---- Snapshot Materialization ----

    pub fn snapshot(&self) -> CanvasState {
        let order = self.order.read().unwrap();
        let page_of = |id: Option<&LoroValue>, index: Option<&LoroValue>| {
            order.position(val_str(id), val_i64(index).unwrap_or(0).max(0) as u32)
        };
        let mut strokes = Vec::new();
        if let LoroValue::Map(m) = self.doc.get_map("strokes").get_deep_value() {
            for (k, v) in m.iter() {
                let LoroValue::Map(sm) = v else { continue };
                let Some(page_index) = page_of(sm.get("pageId"), sm.get("pageIndex")) else {
                    continue;
                };
                let Some(blob) = val_bytes(sm.get("pointsBlob")) else {
                    continue;
                };
                let Ok(points) = decode_stroke_points(&blob) else {
                    continue;
                };
                let bbox = val_str(sm.get("bboxJson"))
                    .and_then(|s| serde_json::from_str::<RectPt>(&s).ok())
                    .unwrap_or_else(|| Stroke::compute_bbox(&points, 2.0));
                let transform = val_str(sm.get("transformJson"))
                    .and_then(|s| serde_json::from_str::<StrokeTransform>(&s).ok())
                    .unwrap_or_default();
                let tool = val_str(sm.get("tool"))
                    .and_then(|s| serde_json::from_str::<StrokeTool>(&s).ok())
                    .unwrap_or_default();
                strokes.push(Stroke {
                    id: val_str(sm.get("id")).unwrap_or_else(|| k.clone()),
                    page_index,
                    tool,
                    color_argb: val_i64(sm.get("colorArgb")).unwrap_or(0xFF1F2937) as u32,
                    base_width_pt: val_f32(sm.get("baseWidthPt")).unwrap_or(2.0),
                    opacity: val_f32(sm.get("opacity")).unwrap_or(1.0),
                    points,
                    bbox,
                    transform,
                    z_index: val_i64(sm.get("zIndex")).unwrap_or(0) as i32,
                    created_at: val_i64(sm.get("createdAt")).unwrap_or(0),
                });
            }
        }
        strokes.sort_by_key(|s| (s.z_index, s.created_at));

        let mut highlights = Vec::new();
        if let LoroValue::Map(m) = self.doc.get_map("highlights").get_deep_value() {
            for (k, v) in m.iter() {
                let LoroValue::Map(hm) = v else { continue };
                let Some(page_index) = page_of(hm.get("pageId"), hm.get("pageIndex")) else {
                    continue;
                };
                let rects = val_str(hm.get("rectsJson"))
                    .and_then(|s| serde_json::from_str::<Vec<RectPt>>(&s).ok())
                    .unwrap_or_default();
                highlights.push(Highlight {
                    id: val_str(hm.get("id")).unwrap_or_else(|| k.clone()),
                    page_index,
                    rects,
                    selected_text: val_str(hm.get("selectedText")).unwrap_or_default(),
                    color_argb: val_i64(hm.get("colorArgb")).unwrap_or(0x66FDE047) as u32,
                    linked_note_id: val_str(hm.get("linkedNoteId")),
                    created_at: val_i64(hm.get("createdAt")).unwrap_or(0),
                });
            }
        }
        highlights.sort_by_key(|h| h.created_at);

        let mut notes = Vec::new();
        if let LoroValue::Map(m) = self.doc.get_map("notes").get_deep_value() {
            for (k, v) in m.iter() {
                let LoroValue::Map(nm) = v else { continue };
                let format = val_str(nm.get("format"))
                    .and_then(|s| serde_json::from_str::<NoteFormat>(&s).ok())
                    .unwrap_or_default();
                let mut anchor = val_str(nm.get("anchorJson"))
                    .and_then(|s| serde_json::from_str::<SpatialAnchor>(&s).ok())
                    .unwrap_or(SpatialAnchor {
                        page_index: 0,
                        x_pt: 540.0,
                        y_pt: 80.0,
                        width_pt: 320.0,
                        min_height_pt: None,
                        target_rect: None,
                        show_connector: true,
                    });
                let Some(page_index) = order.position(val_str(nm.get("pageId")), anchor.page_index)
                else {
                    continue;
                };
                anchor.page_index = page_index;
                let style = val_str(nm.get("styleJson"))
                    .and_then(|s| serde_json::from_str::<NoteStyle>(&s).ok())
                    .unwrap_or_default();
                notes.push(NoteBlock {
                    id: val_str(nm.get("id")).unwrap_or_else(|| k.clone()),
                    format,
                    anchor,
                    content: val_str(nm.get("content")).unwrap_or_default(),
                    style,
                    created_at: val_i64(nm.get("createdAt")).unwrap_or(0),
                    updated_at: val_i64(nm.get("updatedAt")).unwrap_or(0),
                });
            }
        }
        notes.sort_by_key(|n| (n.style.z_index, n.created_at));

        let mut images = Vec::new();
        if let LoroValue::Map(m) = self.doc.get_map("images").get_deep_value() {
            for (k, v) in m.iter() {
                let LoroValue::Map(im) = v else { continue };
                let Some(page_index) = page_of(im.get("pageId"), im.get("pageIndex")) else {
                    continue;
                };
                let target_rect = val_str(im.get("targetRectJson"))
                    .and_then(|s| serde_json::from_str::<RectPt>(&s).ok());
                images.push(ImageBlock {
                    id: val_str(im.get("id")).unwrap_or_else(|| k.clone()),
                    img_sha256: val_str(im.get("imgSha256")).unwrap_or_default(),
                    ext: val_str(im.get("ext")).unwrap_or_else(|| "png".into()),
                    page_index,
                    x_pt: val_f32(im.get("xPt")).unwrap_or(540.0),
                    y_pt: val_f32(im.get("yPt")).unwrap_or(80.0),
                    width_pt: val_f32(im.get("widthPt")).unwrap_or(280.0),
                    height_pt: val_f32(im.get("heightPt")).unwrap_or(180.0),
                    rotation_deg: val_f32(im.get("rotationDeg")).unwrap_or(0.0),
                    caption: val_str(im.get("caption")).unwrap_or_default(),
                    target_rect,
                    show_connector: val_bool(im.get("showConnector")).unwrap_or(true),
                    z_index: val_i64(im.get("zIndex")).unwrap_or(5) as i32,
                    created_at: val_i64(im.get("createdAt")).unwrap_or(0),
                });
            }
        }
        images.sort_by_key(|i| (i.z_index, i.created_at));

        CanvasState {
            item_id: self.item_id.clone(),
            sheet_config: self.get_sheet_config(),
            pages: order.pages.clone(),
            pdf_sources: order.pdf_sources.clone(),
            preamble: self.get_preamble(),
            strokes,
            highlights,
            notes,
            images,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::StrokePoint;

    #[test]
    fn concurrent_page_copy_and_cut_replay_with_independent_annotations() {
        let a = CanvasCrdt::with_peer_id("paper".into(), 1).unwrap();
        a.upsert_highlight(&Highlight {
            id: "h".into(),
            page_index: 1,
            selected_text: "sample".into(),
            rects: vec![],
            color_argb: 0x66FFFF00,
            linked_note_id: None,
            created_at: 0,
        })
        .unwrap();
        let b = CanvasCrdt::with_peer_id("paper".into(), 2).unwrap();
        b.import_bytes(&a.export_snapshot().unwrap()).unwrap();
        let base = a.version_vector();
        let select = |action| PageBatch {
            action,
            page_ids: vec!["source:1".into()],
            before: Some("source:0".into()),
        };
        a.edit_pages(3, select(PageBatchAction::Copy)).unwrap();
        b.edit_pages(3, select(PageBatchAction::Move)).unwrap();
        let da = a.export_updates_since(&base).unwrap();
        let db = b.export_updates_since(&base).unwrap();
        a.import_bytes(&db).unwrap();
        b.import_bytes(&da).unwrap();
        let first = a.snapshot();
        let second = b.snapshot();
        assert_eq!(first.pages, second.pages);
        assert_eq!(first.pages.len(), 4);
        assert_eq!(first.highlights.len(), 2);
        assert_ne!(
            first.highlights[0].page_index,
            first.highlights[1].page_index
        );
        for h in first.highlights {
            assert_eq!(first.pages[h.page_index as usize].source_index, 1);
            assert_eq!(second.highlights.iter().find(|x| x.id == h.id), Some(&h));
        }
        let all = PageBatch {
            action: PageBatchAction::Delete,
            page_ids: first.pages.iter().map(|p| p.id.clone()).collect(),
            before: None,
        };
        assert!(a.edit_pages(3, all).is_err());
        assert_eq!(a.snapshot().pages, first.pages);
    }

    #[test]
    fn concurrent_imports_keep_copies_bound_to_their_pdf() {
        let a = CanvasCrdt::with_peer_id("paper".into(), 10).unwrap();
        let b = CanvasCrdt::with_peer_id("paper".into(), 20).unwrap();
        let mut copies = Vec::new();
        for (peer, sha) in [(&a, "a".repeat(64)), (&b, "b".repeat(64))] {
            peer.insert_pdfs(2, "source:0", vec![(sha.clone(), 2)]).unwrap();
            let inserted = peer.snapshot().pages[2].id.clone();
            peer.edit_pages(2, PageBatch {
                action: PageBatchAction::Copy,
                page_ids: vec![inserted],
                before: None,
            }).unwrap();
            copies.push((peer.snapshot().pages.last().unwrap().id.clone(), sha));
        }
        let original = a.export_snapshot().unwrap();
        a.import_bytes(&b.export_snapshot().unwrap()).unwrap();
        b.import_bytes(&original).unwrap();
        let state = a.snapshot();
        assert_eq!(state.pages, b.snapshot().pages);
        assert_eq!(state.pdf_sources, b.snapshot().pdf_sources);
        assert_eq!(state.pages.len(), 8);
        for (id, sha) in copies {
            let copy = state.pages.iter().find(|p| p.id == id).unwrap();
            let source = state.pdf_sources.iter().find(|p| p.sha256 == sha).unwrap();
            assert_eq!(copy.source_index, source.start + 1);
            assert!(!copy.is_blank);
        }
    }

    #[test]
    fn concurrent_insertions_keep_their_own_notes_after_merge_and_reopen() {
        let a = CanvasCrdt::with_peer_id("paper".into(), 10).unwrap();
        let b = CanvasCrdt::with_peer_id("paper".into(), 20).unwrap();
        assert!(a.edit_page(1, "source:0", PageAction::Delete).is_err());
        for peer in [&a, &b] {
            peer.edit_page(2, "source:0", PageAction::InsertAfter)
                .unwrap();
            let id = peer.snapshot().pages[1].id.clone();
            peer.update_note_anchor(
                &id,
                &SpatialAnchor {
                    page_index: 1,
                    x_pt: 5.0,
                    y_pt: 5.0,
                    width_pt: 120.0,
                    min_height_pt: None,
                    target_rect: None,
                    show_connector: false,
                },
            )
            .unwrap();
        }
        let a_bytes = a.export_snapshot().unwrap();
        a.import_bytes(&b.export_snapshot().unwrap()).unwrap();
        b.import_bytes(&a_bytes).unwrap();
        assert_eq!(a.snapshot().pages, b.snapshot().pages);
        assert_eq!(a.snapshot().pages[3].id, "source:1");
        b.edit_page(2, "source:0", PageAction::Delete).unwrap();
        assert!(b.snapshot().pages.iter().all(|page| page.id != "source:0"));
        b.edit_page(2, "source:1", PageAction::InsertAfter).unwrap();
        b.set_sheet_config(&SheetConfig::default()).unwrap();
        let reopened =
            CanvasCrdt::from_bytes("paper".into(), &b.export_snapshot().unwrap()).unwrap();
        let state = reopened.snapshot();
        assert_eq!(state.pages.len(), 4);
        assert!(state.pages[3].is_blank);
        assert_eq!(state.notes.len(), 2);
        for note in state.notes {
            assert_eq!(state.pages[note.anchor.page_index as usize].id, note.id);
        }
    }

    #[test]
    fn concurrent_tablet_ink_and_desktop_typst_note_merge_losslessly() {
        let tablet = CanvasCrdt::with_peer_id("paper_1".into(), 10).unwrap();
        let desktop = CanvasCrdt::with_peer_id("paper_1".into(), 20).unwrap();

        // Initial shared Typst derivation note
        let base_note = NoteBlock {
            id: "n1".into(),
            format: NoteFormat::Typst,
            anchor: SpatialAnchor {
                page_index: 0,
                x_pt: 550.0,
                y_pt: 120.0,
                width_pt: 340.0,
                min_height_pt: None,
                target_rect: Some(RectPt::new(100.0, 120.0, 300.0, 40.0)),
                show_connector: true,
            },
            content: "= ELBO Derivation\n$ log p(x) >= E_q[log p(x, z) - log q(z|x)] $".into(),
            style: NoteStyle::default(),
            created_at: 1000,
            updated_at: 1000,
        };
        desktop.upsert_note(&base_note).unwrap();
        let snap = desktop.export_snapshot().unwrap();
        tablet.import_bytes(&snap).unwrap();

        let vv_d = desktop.version_vector();
        let vv_t = tablet.version_vector();

        // Offline: Tablet sketches a pressure-sensitive ink stroke AND appends a remark to the note
        let pts = vec![
            StrokePoint {
                x: 120.0,
                y: 130.0,
                pressure: 0.4,
                tilt_x: 0.1,
                tilt_y: 0.0,
                dt_ms: 0,
            },
            StrokePoint {
                x: 540.0,
                y: 140.0,
                pressure: 0.85,
                tilt_x: 0.15,
                tilt_y: -0.05,
                dt_ms: 12,
            },
        ];
        tablet
            .upsert_stroke(&Stroke {
                id: "s_pad_1".into(),
                page_index: 0,
                tool: StrokeTool::Fountain,
                color_argb: 0xFFDC2626,
                base_width_pt: 2.2,
                opacity: 1.0,
                bbox: Stroke::compute_bbox(&pts, 2.5),
                points: pts,
                transform: StrokeTransform::default(),
                z_index: 20,
                created_at: 2000,
            })
            .unwrap();
        tablet
            .update_note_content(
                "n1",
                "= ELBO Derivation\n$ log p(x) >= E_q[log p(x, z) - log q(z|x)] $\n// Check Jensen inequality",
            )
            .unwrap();

        // Offline: Desktop prepends a title note AND pastes an architecture image
        desktop
            .update_note_content(
                "n1",
                "= Eq. (3) ELBO Derivation\n$ log p(x) >= E_q[log p(x, z) - log q(z|x)] $",
            )
            .unwrap();
        desktop
            .upsert_image(&ImageBlock {
                id: "img_1".into(),
                img_sha256: "abc123".into(),
                ext: "png".into(),
                page_index: 0,
                x_pt: 550.0,
                y_pt: 320.0,
                width_pt: 300.0,
                height_pt: 180.0,
                rotation_deg: 0.0,
                caption: "U-Net architecture".into(),
                target_rect: None,
                show_connector: false,
                z_index: 5,
                created_at: 2100,
            })
            .unwrap();

        // Exchange append-only deltas
        let upd_d = desktop.export_updates_since(&vv_d).unwrap();
        let upd_t = tablet.export_updates_since(&vv_t).unwrap();
        desktop.import_bytes(&upd_t).unwrap();
        tablet.import_bytes(&upd_d).unwrap();

        let state_d = desktop.snapshot();
        let state_t = tablet.snapshot();
        assert_eq!(state_d.strokes.len(), 1);
        assert_eq!(state_t.strokes.len(), 1);
        assert_eq!(state_d.images.len(), 1);
        assert_eq!(state_t.images.len(), 1);
        assert_eq!(state_d.notes[0].content, state_t.notes[0].content);
        assert!(state_d.notes[0].content.contains("Eq. (3)"));
        assert!(state_d.notes[0].content.contains("Check Jensen inequality"));
    }
}
