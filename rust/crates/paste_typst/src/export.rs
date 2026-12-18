//! Compose actual PDF pages and typeset note frames in page-local points.
//! No camera transform, render cache or editor controls enter the export.
use super::{RenderRequest, TypstEngine};
use anyhow::{Context, Result, anyhow, ensure};
use paste_model::{CanvasState, ImageBlock, PaperBackground, RectPt, Stroke, StrokeTool};
use serde::Deserialize;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use typst::foundations::Bytes;
use typst::layout::{Abs, Frame, FrameItem, Point, Size};
use typst::model::DocumentInfo;
use typst::syntax::Span;
use typst::visualize::{
    Color, Curve, ExchangeFormat, FixedStroke, Geometry, Image, LineCap, LineJoin, RasterImage,
    Shape,
};
use typst_layout::{Page, PagedDocument};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportLayout {
    pub title: String,
    pub infinite: bool,
    pub pages: Vec<ExportPage>,
    pub selected_ids: Option<std::collections::HashSet<String>>,
}

impl ExportLayout {
    fn selected_pages(&self) -> impl Iterator<Item = (usize, &ExportPage)> {
        // Preserve document indices for looking up each sheet's annotations.
        self.pages.iter().enumerate().filter(|(_, page)| {
            self.selected_ids
                .as_ref()
                .is_none_or(|ids| ids.contains(&page.id))
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportPage {
    id: String,
    /// Bounds relative to the origin of the PDF, or the corner of a blank sheet.
    paper: RectPt,
    pdf_index: Option<usize>,
    pdf_width: f32,
    pdf_height: f32,
}

fn pt(x: f32) -> Abs {
    Abs::pt(x as f64)
}
fn at(x: f32, y: f32) -> Point {
    Point::new(pt(x), pt(y))
}
fn size(w: f32, h: f32) -> Size {
    Size::new(pt(w), pt(h))
}
fn color(rgb: u32, opacity: f32) -> Color {
    Color::from_u8(
        (rgb >> 16) as u8,
        (rgb >> 8) as u8,
        rgb as u8,
        (opacity * 255.0).round() as u8,
    )
}
fn paint(frame: &mut Frame, pos: Point, shape: Shape) {
    frame.push(pos, FrameItem::Shape(shape, Span::detached()));
}
fn rect(frame: &mut Frame, r: RectPt, fill: Color) {
    paint(
        frame,
        at(r.x, r.y),
        Geometry::Rect(size(r.w, r.h)).filled(fill),
    );
}
fn line(path: Curve, color: Color, width: f32, cap: LineCap) -> Shape {
    Geometry::Curve(path).stroked(FixedStroke {
        cap,
        join: LineJoin::Round,
        ..FixedStroke::from_pair(color, pt(width))
    })
}

fn paper_pattern(frame: &mut Frame, pattern: PaperBackground, w: f32, h: f32) {
    if pattern == PaperBackground::Plain {
        return;
    }
    // Batch the grid into one vector path. At very large sizes increase the
    // spacing as in the reader's zoomed-out view.
    let mut step = 20.0;
    while (w / step) * (h / step) > 50000.0 {
        step *= 2.0;
    }
    let mut path = Curve::new();
    let dots = pattern == PaperBackground::DotGrid;
    for y in 0..=(h / step) as usize {
        let y = y as f32 * step;
        if dots {
            for x in 0..=(w / step) as usize {
                let x = x as f32 * step;
                path.move_(at(x, y));
                path.line(at(x + 0.01, y));
            }
        } else {
            path.move_(at(0.0, y));
            path.line(at(w, y));
        }
    }
    if pattern == PaperBackground::EngineeringGrid {
        for x in 0..=(w / step) as usize {
            let x = x as f32 * step;
            path.move_(at(x, 0.0));
            path.line(at(x, h));
        }
    }
    let (rgb, width) = if dots {
        (0xcbcfd6, 1.1)
    } else {
        (0xe2e6ec, 0.6)
    };
    paint(
        frame,
        Point::zero(),
        line(path, color(rgb, 1.0), width, LineCap::Round),
    );
}

// Match drawVectorStroke in canvas_painters.dart. Typst paths use cubic
// segments, so convert the quadratic midpoint smoothing without sampling it.
fn smooth(path: &mut Curve, points: &[Point]) {
    let mut start = points[0];
    for pair in points.windows(2) {
        let control = pair[0];
        let end = (control + pair[1]) / 2.0;
        path.cubic(
            (start + control * 2.0) / 3.0,
            (end + control * 2.0) / 3.0,
            end,
        );
        start = end;
    }
    path.line(*points.last().unwrap());
}

fn ink(frame: &mut Frame, stroke: &Stroke) {
    let pts = &stroke.points;
    let Some(first) = pts.first() else { return };
    let width = stroke.base_width_pt;
    let col = color(stroke.color_argb, stroke.opacity);
    let start = at(first.x, first.y);
    let pressure = matches!(stroke.tool, StrokeTool::Pen | StrokeTool::Fountain);
    let radius = |i: usize| {
        if !pressure {
            return width * 0.5;
        }
        let tip = if i == 0 || i + 1 == pts.len() {
            0.72
        } else {
            1.0
        };
        (width * 0.5 * (0.42 + pts[i].pressure.clamp(0.05, 1.0) * 0.88) * tip).max(0.35)
    };
    let mut curve = Curve::new();
    if pts.len() == 1 {
        let r = radius(0);
        let circle = Curve::ellipse(size(r * 2.0, r * 2.0));
        paint(frame, start - at(r, r), Geometry::Curve(circle).filled(col));
    } else if pressure {
        let mut left = Vec::with_capacity(pts.len());
        let mut right = Vec::with_capacity(pts.len());
        for (i, p) in pts.iter().enumerate() {
            let prev = &pts[i.saturating_sub(1)];
            let next = &pts[(i + 1).min(pts.len() - 1)];
            let (dx, dy) = (next.x - prev.x, next.y - prev.y);
            let length = dx.hypot(dy);
            let normal = if length < 1e-4 {
                at(0.0, radius(i))
            } else {
                at(-dy / length * radius(i), dx / length * radius(i))
            };
            left.push(at(p.x, p.y) + normal);
            right.push(at(p.x, p.y) - normal);
        }
        right.reverse();
        curve.move_(left[0]);
        smooth(&mut curve, &left);
        curve.line(right[0]);
        smooth(&mut curve, &right);
        curve.close();
        paint(frame, Point::zero(), Geometry::Curve(curve).filled(col));
    } else {
        curve.move_(start);
        let cap = if stroke.tool == StrokeTool::Highlighter {
            smooth(
                &mut curve,
                &pts.iter().map(|p| at(p.x, p.y)).collect::<Vec<_>>(),
            );
            LineCap::Square
        } else {
            for p in &pts[1..] {
                curve.line(at(p.x, p.y));
            }
            LineCap::Round
        };
        paint(frame, Point::zero(), line(curve, col, width, cap));
    }
}

fn include(bounds: &mut Option<RectPt>, r: RectPt) {
    *bounds = Some(match *bounds {
        None => r,
        Some(prev) => RectPt::from_min_max(
            prev.x.min(r.x),
            prev.y.min(r.y),
            prev.max_x().max(r.max_x()),
            prev.max_y().max(r.max_y()),
        ),
    });
}

impl TypstEngine {
    // Import only retained source pages as PDF objects. The attachment path and
    // title never enter Typst source, and all pages share the same source bytes.
    fn pdf_frames(
        &self,
        layout: &ExportLayout,
        path: &Path,
        range: std::ops::Range<usize>,
        out: &mut HashMap<usize, Frame>,
    ) -> Result<()> {
        use std::fmt::Write;
        let mut source = String::from("#let original = read(\"source.pdf\", encoding: none)\n");
        let mut positions = Vec::new();
        for (position, page) in layout.selected_pages() {
            let Some(index) = page.pdf_index else {
                continue;
            };
            if !range.contains(&index) {
                continue;
            }
            let (w, h) = (page.pdf_width, page.pdf_height);
            writeln!(
                source,
                "#set page(width: {w}pt, height: {h}pt, margin: 0pt)"
            )?;
            writeln!(
                source,
                "#place(top + left, image(original, format: \"pdf\", page: {}, width: {w}pt, height: {h}pt, fit: \"stretch\"))",
                index - range.start + 1
            )?;
            positions.push(position);
        }
        if positions.is_empty() {
            return Ok(());
        }
        let data = std::fs::read(path).context("无法读取原始 PDF，请检查附件是否已下载")?;
        let doc = self
            .compile_document(&source, Some(("source.pdf", Bytes::new(data))))
            .context("无法嵌入原文，请检查 PDF 是否损坏或受密码保护")?;
        ensure!(doc.pages().len() == positions.len(), "原文与导出页数不匹配");
        out.extend(
            positions
                .into_iter()
                .zip(doc.pages().iter().map(|page| page.frame.clone())),
        );
        Ok(())
    }

    pub fn export_canvas_pdf(
        &self,
        state: &CanvasState,
        layout: &ExportLayout,
        pdf_path: Option<&Path>,
        attached_path: impl Fn(&str) -> PathBuf,
        image_path: impl Fn(&ImageBlock) -> PathBuf,
        bibliography: &str,
    ) -> Result<Vec<u8>> {
        ensure!(!layout.pages.is_empty(), "画布尚未加载");
        if let Some(ids) = &layout.selected_ids {
            ensure!(
                !ids.is_empty() && layout.selected_pages().count() == ids.len(),
                "所选页面已改变，请刷新后重试"
            );
        }
        if !state.pages.is_empty() {
            ensure!(
                state
                    .pages
                    .iter()
                    .map(|p| &p.id)
                    .eq(layout.pages.iter().map(|p| &p.id)),
                "页面顺序已改变，请刷新后重试"
            );
        }
        let mut originals = HashMap::new();
        if let Some(path) = pdf_path {
            let end = state
                .pdf_sources
                .first()
                .map_or(usize::MAX, |p| p.start as usize);
            self.pdf_frames(layout, path, 0..end, &mut originals)?;
        }
        for src in &state.pdf_sources {
            let start = src.start as usize;
            self.pdf_frames(
                layout,
                &attached_path(&src.sha256),
                start..start + src.count as usize,
                &mut originals,
            )?;
        }
        let mut pages = Vec::with_capacity(layout.pages.len());
        let mut background: Option<Frame> = None;
        for (i, sheet) in layout.selected_pages() {
            let index = i as u32;
            let mut layer = Frame::soft(size(sheet.paper.w, sheet.paper.h));
            let mut content = None;
            if sheet.pdf_index.is_some() && (pdf_path.is_some() || !state.pdf_sources.is_empty()) {
                let r = RectPt::new(0.0, 0.0, sheet.pdf_width, sheet.pdf_height);
                include(&mut content, r);
                rect(&mut layer, r, Color::WHITE);
                layer.push_frame(Point::zero(), originals.remove(&i).context("缺少原文页")?);
            }
            for hl in state.highlights.iter().filter(|hl| hl.page_index == index) {
                for &r in &hl.rects {
                    include(&mut content, r);
                    rect(&mut layer, r, color(hl.color_argb, 0.34));
                }
            }
            let mut notes = Vec::new();
            for note in state.notes.iter().filter(|n| n.anchor.page_index == index) {
                if note.content.trim().is_empty() {
                    continue;
                }
                let a = &note.anchor;
                let (doc, diagnostics) = self.layout_block(&RenderRequest {
                    format: note.format,
                    source: note.content.clone(),
                    preamble: state.preamble.clone(),
                    bibliography_bib: if note.content.contains('@') {
                        bibliography.into()
                    } else {
                        String::new()
                    },
                    width_pt: a.width_pt,
                    dpi_scale: 1.0,
                    dark_mode: false,
                });
                let doc = doc.with_context(|| {
                    format!(
                        "第 {} 页笔记排版失败：{}",
                        i + 1,
                        diagnostics
                            .iter()
                            .find(|d| d.severity == "error")
                            .map(|d| d.message.as_str())
                            .unwrap_or("请检查公式")
                    )
                })?;
                let mut y = a.y_pt;
                for page in doc.pages() {
                    let h = page.frame.height().to_pt() as f32;
                    include(&mut content, RectPt::new(a.x_pt, y, a.width_pt, h));
                    notes.push((at(a.x_pt, y), page.frame.clone()));
                    y += h;
                }
                if let Some(target) = a.target_rect.filter(|_| a.show_connector) {
                    let right = a.x_pt >= target.max_x();
                    let x0 = if right {
                        target.max_x() + 2.0
                    } else {
                        target.x - 2.0
                    };
                    let x1 = if right {
                        a.x_pt - 2.0
                    } else {
                        a.x_pt + a.width_pt + 2.0
                    };
                    let y0 = target.center().1;
                    let y1 = a.y_pt + (0.5 * (y - a.y_pt)).min(16.0);
                    let dx = (x1 - x0) * 0.45;
                    let mut path = Curve::new();
                    path.move_(at(x0, y0));
                    path.cubic(at(x0 + dx, y0), at(x1 - dx, y1), at(x1, y1));
                    paint(
                        &mut layer,
                        Point::zero(),
                        line(path, color(0x2563eb, 0.6), 1.0, LineCap::Round),
                    );
                }
            }
            for img in state.images.iter().filter(|img| img.page_index == index) {
                let data = std::fs::read(image_path(img))
                    .with_context(|| format!("第 {} 页的贴图尚未下载", i + 1))?;
                let format = ExchangeFormat::detect(&data).context("不支持的贴图格式")?;
                let raster =
                    RasterImage::plain(Bytes::new(data), format).map_err(|e| anyhow!("{e}"))?;
                let r = RectPt::new(img.x_pt, img.y_pt, img.width_pt, img.height_pt);
                include(&mut content, r);
                rect(&mut layer, r, Color::WHITE);
                layer.push(
                    at(r.x, r.y),
                    FrameItem::Image(Image::plain(raster), size(r.w, r.h), Span::detached()),
                );
            }
            for (pos, frame) in notes {
                layer.push_frame(pos, frame);
            }
            for stroke in state.strokes.iter().filter(|s| s.page_index == index) {
                include(&mut content, stroke.bbox);
                ink(&mut layer, stroke);
            }
            let paper = if layout.infinite {
                content.map(|r| r.expand(24.0)).unwrap_or(sheet.paper)
            } else {
                sheet.paper
            };
            let dimensions = size(paper.w, paper.h);
            let mut frame = Frame::hard(dimensions);
            // Reuse the same vector grid on consecutive sheets of equal size.
            if state.sheet_config.bg_pattern != PaperBackground::Plain {
                if background.as_ref().is_none_or(|b| b.size() != dimensions) {
                    let mut grid = Frame::hard(dimensions);
                    paper_pattern(&mut grid, state.sheet_config.bg_pattern, paper.w, paper.h);
                    background = Some(grid);
                }
                if let Some(grid) = &background {
                    frame.push_frame(Point::zero(), grid.clone());
                }
            }
            frame.push_frame(at(-paper.x, -paper.y), layer);
            pages.push(Page {
                frame,
                number: (i + 1) as u64,
                bleed: Default::default(),
                fill: Default::default(),
                numbering: None,
                supplement: Default::default(),
            });
        }
        let info = DocumentInfo {
            title: Some(layout.title.clone().into()),
            ..Default::default()
        };
        let document = PagedDocument::new(pages.into_iter().collect(), info);
        let options = typst_pdf::PdfOptions {
            tagged: false,
            ..Default::default()
        };
        typst_pdf::pdf(&document, &options).map_err(|errors| {
            let message = errors
                .first()
                .map(|e| e.message.as_str())
                .unwrap_or("排版错误");
            anyhow!("生成 PDF 失败：{message}")
        })
    }
}
