use serde::{Deserialize, Serialize};

/// Axis-aligned rectangle in PDF points (pt), page-local unless noted.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RectPt {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl RectPt {
    pub fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self { x, y, w, h }
    }

    pub fn from_min_max(min_x: f32, min_y: f32, max_x: f32, max_y: f32) -> Self {
        Self {
            x: min_x,
            y: min_y,
            w: (max_x - min_x).max(0.0),
            h: (max_y - min_y).max(0.0),
        }
    }

    pub fn max_x(&self) -> f32 {
        self.x + self.w
    }

    pub fn max_y(&self) -> f32 {
        self.y + self.h
    }

    pub fn center(&self) -> (f32, f32) {
        (self.x + self.w * 0.5, self.y + self.h * 0.5)
    }

    pub fn intersects(&self, other: &Self) -> bool {
        self.x <= other.max_x()
            && self.max_x() >= other.x
            && self.y <= other.max_y()
            && self.max_y() >= other.y
    }

    pub fn contains_point(&self, px: f32, py: f32) -> bool {
        px >= self.x && px <= self.max_x() && py >= self.y && py <= self.max_y()
    }

    pub fn expand(&self, margin: f32) -> Self {
        Self {
            x: self.x - margin,
            y: self.y - margin,
            w: self.w + margin * 2.0,
            h: self.h + margin * 2.0,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum PaperBackground {
    Plain,
    #[default]
    DotGrid,
    EngineeringGrid,
    Ruled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum CanvasSizeMode {
    #[default]
    Margins,
    CustomSize,
    Infinite,
}

fn default_preset_name() -> String {
    "custom".to_string()
}

fn default_custom_width_pt() -> f32 {
    1400.0
}

fn default_custom_height_pt() -> f32 {
    960.0
}

fn default_pdf_anchor_x_ratio() -> f32 {
    0.12
}

/// Customizable extended canvas layout configuration.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SheetConfig {
    #[serde(default)]
    pub size_mode: CanvasSizeMode,
    #[serde(default = "default_preset_name")]
    pub preset_name: String,
    #[serde(default = "default_custom_width_pt")]
    pub custom_width_pt: f32,
    #[serde(default = "default_custom_height_pt")]
    pub custom_height_pt: f32,
    #[serde(default = "default_pdf_anchor_x_ratio")]
    pub pdf_anchor_x_ratio: f32,
    pub left_margin_pt: f32,
    pub right_margin_pt: f32,
    pub top_margin_pt: f32,
    pub bottom_margin_pt: f32,
    pub page_gap_pt: f32,
    pub bg_pattern: PaperBackground,
}

impl Default for SheetConfig {
    fn default() -> Self {
        Self {
            size_mode: CanvasSizeMode::Margins,
            preset_name: default_preset_name(),
            custom_width_pt: default_custom_width_pt(),
            custom_height_pt: default_custom_height_pt(),
            pdf_anchor_x_ratio: default_pdf_anchor_x_ratio(),
            left_margin_pt: 180.0,
            right_margin_pt: 520.0,
            top_margin_pt: 56.0,
            bottom_margin_pt: 56.0,
            page_gap_pt: 44.0,
            bg_pattern: PaperBackground::DotGrid,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageMetrics {
    pub page_index: u32,
    pub width_pt: f32,
    pub height_pt: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageLayout {
    pub page_index: u32,
    /// Top-left of the embedded PDF page in world coordinates.
    pub pdf_world_rect: RectPt,
    /// Full extended A3-style sheet rect in world coordinates.
    pub sheet_world_rect: RectPt,
}

/// Continuous multi-page vertical strip layout where each PDF page sits inside
/// its own A3 extended sheet, while every annotation stays anchored in page-local pt.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentLayout {
    pub pages: Vec<PageLayout>,
    pub world_width_pt: f32,
    pub world_height_pt: f32,
}

impl DocumentLayout {
    pub fn compute(metrics: &[PageMetrics], config: &SheetConfig) -> Self {
        let page_dims: Vec<(f32, f32, f32, f32)> = metrics
            .iter()
            .map(|m| match config.size_mode {
                CanvasSizeMode::CustomSize => {
                    let sheet_w = config.custom_width_pt.max(m.width_pt + 40.0);
                    let sheet_h = config.custom_height_pt.max(m.height_pt + 40.0);
                    let extra_w = (sheet_w - m.width_pt).max(0.0);
                    let left = extra_w * config.pdf_anchor_x_ratio.clamp(0.0, 1.0);
                    let top = ((sheet_h - m.height_pt) * 0.5).max(20.0);
                    (sheet_w, sheet_h, left, top)
                }
                CanvasSizeMode::Margins | CanvasSizeMode::Infinite => {
                    let sheet_w = config.left_margin_pt + m.width_pt + config.right_margin_pt;
                    let sheet_h = config.top_margin_pt + m.height_pt + config.bottom_margin_pt;
                    (sheet_w, sheet_h, config.left_margin_pt, config.top_margin_pt)
                }
            })
            .collect();

        let max_sheet_width = page_dims
            .iter()
            .map(|(w, _, _, _)| *w)
            .fold(0.0_f32, f32::max);

        let mut pages = Vec::with_capacity(metrics.len());
        let mut cursor_y = config.page_gap_pt;

        for (m, (sheet_w, sheet_h, left, top)) in metrics.iter().zip(page_dims.into_iter()) {
            let sheet_x = (max_sheet_width - sheet_w) * 0.5;

            let sheet_world_rect = RectPt::new(sheet_x, cursor_y, sheet_w, sheet_h);
            let pdf_world_rect = RectPt::new(
                sheet_x + left,
                cursor_y + top,
                m.width_pt,
                m.height_pt,
            );

            pages.push(PageLayout {
                page_index: m.page_index,
                pdf_world_rect,
                sheet_world_rect,
            });

            cursor_y += sheet_h + config.page_gap_pt;
        }

        Self {
            pages,
            world_width_pt: max_sheet_width,
            world_height_pt: cursor_y,
        }
    }

    pub fn page_local_to_world(&self, page_index: u32, local_x: f32, local_y: f32) -> Option<(f32, f32)> {
        let p = self.pages.get(page_index as usize)?;
        Some((p.pdf_world_rect.x + local_x, p.pdf_world_rect.y + local_y))
    }

    /// Map a world coordinate to the owning page's local coordinate frame.
    /// Picks the page whose extended sheet contains `world_y`, or the nearest page.
    pub fn world_to_page_local(&self, world_x: f32, world_y: f32) -> Option<(u32, f32, f32)> {
        if self.pages.is_empty() {
            return None;
        }
        let page = self
            .pages
            .iter()
            .find(|p| world_y >= p.sheet_world_rect.y && world_y <= p.sheet_world_rect.max_y())
            .unwrap_or_else(|| {
                self.pages
                    .iter()
                    .min_by(|a, b| {
                        let da = (a.sheet_world_rect.center().1 - world_y).abs();
                        let db = (b.sheet_world_rect.center().1 - world_y).abs();
                        da.total_cmp(&db)
                    })
                    .unwrap()
            });
        Some((
            page.page_index,
            world_x - page.pdf_world_rect.x,
            world_y - page.pdf_world_rect.y,
        ))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum StrokeTool {
    #[default]
    Pen,
    Fountain,
    Highlighter,
    Marker,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StrokePoint {
    pub x: f32,
    pub y: f32,
    /// Normalized stylus pressure in [0.0, 1.0]. Mouse defaults to 0.5.
    pub pressure: f32,
    /// Stylus tilt X in radians [-pi/2, pi/2].
    pub tilt_x: f32,
    /// Stylus tilt Y in radians [-pi/2, pi/2].
    pub tilt_y: f32,
    /// Milliseconds elapsed since previous point (or stroke start).
    pub dt_ms: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StrokeTransform {
    pub dx: f32,
    pub dy: f32,
    pub sx: f32,
    pub sy: f32,
}

impl Default for StrokeTransform {
    fn default() -> Self {
        Self {
            dx: 0.0,
            dy: 0.0,
            sx: 1.0,
            sy: 1.0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Stroke {
    pub id: String,
    pub page_index: u32,
    pub tool: StrokeTool,
    /// ARGB 32-bit color, e.g. 0xFF1F2937
    pub color_argb: u32,
    pub base_width_pt: f32,
    pub opacity: f32,
    pub points: Vec<StrokePoint>,
    pub bbox: RectPt,
    #[serde(default)]
    pub transform: StrokeTransform,
    pub z_index: i32,
    pub created_at: i64,
}

impl Stroke {
    pub fn compute_bbox(points: &[StrokePoint], pad: f32) -> RectPt {
        if points.is_empty() {
            return RectPt::new(0.0, 0.0, 0.0, 0.0);
        }
        let mut min_x = f32::INFINITY;
        let mut min_y = f32::INFINITY;
        let mut max_x = f32::NEG_INFINITY;
        let mut max_y = f32::NEG_INFINITY;
        for pt in points {
            min_x = min_x.min(pt.x);
            min_y = min_y.min(pt.y);
            max_x = max_x.max(pt.x);
            max_y = max_y.max(pt.y);
        }
        RectPt::from_min_max(min_x - pad, min_y - pad, max_x + pad, max_y + pad)
    }

    pub fn transformed_bbox(&self) -> RectPt {
        RectPt::new(
            self.bbox.x * self.transform.sx + self.transform.dx,
            self.bbox.y * self.transform.sy + self.transform.dy,
            self.bbox.w * self.transform.sx.abs(),
            self.bbox.h * self.transform.sy.abs(),
        )
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Highlight {
    pub id: String,
    pub page_index: u32,
    pub rects: Vec<RectPt>,
    pub selected_text: String,
    pub color_argb: u32,
    pub linked_note_id: Option<String>,
    pub created_at: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum NoteFormat {
    #[default]
    Typst,
    Markdown,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpatialAnchor {
    pub page_index: u32,
    pub x_pt: f32,
    pub y_pt: f32,
    pub width_pt: f32,
    /// User-sized transparent box. Absent on auto-height and older notes.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub min_height_pt: Option<f32>,
    /// Optional target equation / figure rectangle on the PDF page.
    pub target_rect: Option<RectPt>,
    #[serde(default = "default_connector")]
    pub show_connector: bool,
}

fn default_connector() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteStyle {
    pub bg_color_argb: u32,
    pub border_color_argb: u32,
    pub collapsed: bool,
    pub z_index: i32,
}

impl Default for NoteStyle {
    fn default() -> Self {
        Self {
            bg_color_argb: 0xFFFDFBF7,
            border_color_argb: 0xFFE2D9C8,
            collapsed: false,
            z_index: 10,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteBlock {
    pub id: String,
    pub format: NoteFormat,
    pub anchor: SpatialAnchor,
    pub content: String,
    pub style: NoteStyle,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImageBlock {
    pub id: String,
    pub img_sha256: String,
    pub ext: String,
    pub page_index: u32,
    pub x_pt: f32,
    pub y_pt: f32,
    pub width_pt: f32,
    pub height_pt: f32,
    pub rotation_deg: f32,
    pub caption: String,
    pub target_rect: Option<RectPt>,
    pub show_connector: bool,
    pub z_index: i32,
    pub created_at: i64,
}

/// A blank sheet inherits dimensions from its source, without rendering the PDF.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CanvasPage {
    pub id: String,
    pub source_index: u32,
    pub is_blank: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PageAction {
    InsertBefore,
    InsertAfter,
    Delete,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PageBatchAction {
    Copy,
    Move,
    Delete,
    Restore,
}

/// An immutable PDF referenced by a range of virtual source indices. Only
/// the primary attachment belongs to the literature record.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfSource {
    pub sha256: String,
    pub start: u32,
    pub count: u32,
}

/// Pages are addressed by stable IDs. A missing destination means append.
#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageBatch {
    pub action: PageBatchAction,
    pub page_ids: Vec<String>,
    pub before: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CanvasState {
    pub item_id: String,
    pub sheet_config: SheetConfig,
    #[serde(default)]
    pub pages: Vec<CanvasPage>,
    #[serde(default)]
    pub pdf_sources: Vec<PdfSource>,
    pub preamble: String,
    pub strokes: Vec<Stroke>,
    pub highlights: Vec<Highlight>,
    pub notes: Vec<NoteBlock>,
    pub images: Vec<ImageBlock>,
}
