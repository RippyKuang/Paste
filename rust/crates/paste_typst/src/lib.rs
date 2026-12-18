pub mod export;
pub mod fonts;
pub mod markdown;

use anyhow::Result;
use chrono::{Datelike, Local};
use fonts::global_fonts;
use lru::LruCache;
use parking_lot::Mutex;
use paste_model::NoteFormat;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::num::NonZeroUsize;
use std::path::PathBuf;
use std::sync::Arc;
use typst::diag::{FileError, FileResult, Severity};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::{FileId, RootedPath, Source, VirtualPath, VirtualRoot};
use typst::text::{Font, FontBook};
use typst::utils::{LazyHash, Scalar};
use typst::{Library, LibraryExt, World, WorldExt};
use typst_layout::PagedDocument;
use typst_render::RenderOptions;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TypstDiagnostic {
    pub severity: String,
    pub message: String,
    pub line: Option<usize>,
    pub col: Option<usize>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RenderRequest {
    pub format: NoteFormat,
    pub source: String,
    #[serde(default)]
    pub preamble: String,
    #[serde(default)]
    pub bibliography_bib: String,
    pub width_pt: f32,
    pub dpi_scale: f32,
    #[serde(default)]
    pub dark_mode: bool,
}

#[derive(Debug, Clone)]
pub struct RenderedBitmap {
    pub width_px: u32,
    pub height_px: u32,
    pub width_pt: f32,
    pub height_pt: f32,
    /// Straight (unpremultiplied) RGBA8888 pixels ready for Flutter `ui.decodeImageFromPixels`.
    pub rgba_bytes: Vec<u8>,
    pub diagnostics: Vec<TypstDiagnostic>,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RenderMeta {
    pub ok: bool,
    pub width_px: u32,
    pub height_px: u32,
    pub width_pt: f32,
    pub height_pt: f32,
    pub diagnostics: Vec<TypstDiagnostic>,
    pub elapsed_ms: u64,
}

/// Offline native Typst + MiTeX rendering engine with LRU bitmap cache.
pub struct TypstEngine {
    library: LazyHash<Library>,
    vault_root: Option<PathBuf>,
    cache: Mutex<LruCache<String, Arc<RenderedBitmap>>>,
}

impl Default for TypstEngine {
    fn default() -> Self {
        Self::new(None)
    }
}

impl TypstEngine {
    pub fn new(vault_root: Option<PathBuf>) -> Self {
        let library = LazyHash::new(Library::default());
        // Pre-warm font registry lazily on first engine creation
        let _ = global_fonts();
        Self {
            library,
            vault_root,
            cache: Mutex::new(LruCache::new(NonZeroUsize::new(256).unwrap())),
        }
    }

    fn layout_block(&self, req: &RenderRequest) -> (Option<PagedDocument>, Vec<TypstDiagnostic>) {
        let width_pt = req.width_pt.clamp(120.0, 2000.0);
        let body_typst = match req.format {
            NoteFormat::Typst => req.source.clone(),
            NoteFormat::Markdown => markdown::markdown_to_typst(&req.source),
        };

        let (wrapped_source, header_lines) = build_wrapped_document(
            &body_typst,
            &req.preamble,
            !req.bibliography_bib.trim().is_empty(),
            width_pt,
            req.dark_mode,
        );

        let main_id = FileId::new(RootedPath::new(
            VirtualRoot::Project,
            VirtualPath::new("/main.typ").expect("valid virtual path"),
        ));
        let main_source = Source::new(main_id, wrapped_source);
        let bib_bytes = if req.bibliography_bib.trim().is_empty() {
            None
        } else {
            Some(Bytes::from_string(req.bibliography_bib.clone()))
        };

        let world = PasteTypstWorld {
            library: &self.library,
            main_id,
            main_source: main_source.clone(),
            resource: bib_bytes.map(|data| ("library.bib", data)),
            vault_root: self.vault_root.as_deref(),
        };

        let warned = typst::compile::<PagedDocument>(&world);
        let mut diagnostics = Vec::new();
        for w in &warned.warnings {
            diagnostics.push(convert_diag(&world, &main_source, w, header_lines));
        }

        match warned.output {
            Ok(doc) => (Some(doc), diagnostics),
            Err(errors) => {
                for e in &errors {
                    diagnostics.push(convert_diag(&world, &main_source, e, header_lines));
                }
                (None, diagnostics)
            }
        }
    }

    pub fn render_block(&self, req: &RenderRequest) -> Result<Arc<RenderedBitmap>> {
        let width_pt = req.width_pt.clamp(120.0, 2000.0);
        // Quantize dpi_scale to 0.25 buckets for high cache hit rate during smooth zoom
        let dpi_bucket = ((req.dpi_scale.clamp(0.75, 6.0) * 4.0).round() / 4.0).max(0.75);
        let cache_key = compute_cache_key(req, width_pt, dpi_bucket);
        if let Some(hit) = self.cache.lock().get(&cache_key).cloned() {
            return Ok(hit);
        }
        let start = std::time::Instant::now();
        let (doc, diagnostics) = self.layout_block(req);
        match doc {
            Some(doc) => {
                let pages = doc.pages();
                if pages.is_empty() {
                    let bmp = Arc::new(RenderedBitmap {
                        width_px: 1,
                        height_px: 1,
                        width_pt,
                        height_pt: 24.0,
                        rgba_bytes: vec![0, 0, 0, 0],
                        diagnostics,
                        elapsed_ms: start.elapsed().as_millis() as u64,
                    });
                    return Ok(bmp);
                }

                // Render single auto-height page (or vertically stitch if user inserted #pagebreak())
                let render_opts = RenderOptions {
                    pixel_per_pt: Scalar::new(dpi_bucket as f64),
                    render_bleed: false,
                };
                let mut total_h_px = 0u32;
                let mut max_w_px = 1u32;
                let mut total_h_pt = 0.0f32;
                let mut rendered_pages = Vec::with_capacity(pages.len());

                for page in pages {
                    let pixmap = typst_render::render(page, &render_opts);
                    let w = pixmap.width();
                    let h = pixmap.height();
                    max_w_px = max_w_px.max(w);
                    total_h_px = total_h_px.saturating_add(h);
                    total_h_pt += page.frame.height().to_pt() as f32;
                    rendered_pages.push(pixmap);
                }

                let mut rgba = vec![0u8; (max_w_px as usize) * (total_h_px as usize) * 4];
                let mut y_offset = 0usize;
                for pixmap in rendered_pages {
                    let pw = pixmap.width() as usize;
                    let ph = pixmap.height() as usize;
                    let pixels = pixmap.pixels();
                    for py in 0..ph {
                        let dst_row = (y_offset + py) * (max_w_px as usize) * 4;
                        let src_row = py * pw;
                        for px in 0..pw {
                            // Demultiply tiny_skia premultiplied RGBA -> straight RGBA8888 for Flutter
                            let c = pixels[src_row + px].demultiply();
                            let di = dst_row + px * 4;
                            rgba[di] = c.red();
                            rgba[di + 1] = c.green();
                            rgba[di + 2] = c.blue();
                            rgba[di + 3] = c.alpha();
                        }
                    }
                    y_offset += ph;
                }

                let bmp = Arc::new(RenderedBitmap {
                    width_px: max_w_px,
                    height_px: total_h_px.max(1),
                    width_pt,
                    height_pt: total_h_pt.max(16.0),
                    rgba_bytes: rgba,
                    diagnostics,
                    elapsed_ms: start.elapsed().as_millis() as u64,
                });

                self.cache.lock().put(cache_key, bmp.clone());
                Ok(bmp)
            }
            None => {
                Ok(Arc::new(RenderedBitmap {
                    width_px: 0,
                    height_px: 0,
                    width_pt,
                    height_pt: 0.0,
                    rgba_bytes: Vec::new(),
                    diagnostics,
                    elapsed_ms: start.elapsed().as_millis() as u64,
                }))
            }
        }
    }

    /// Direct LaTeX math -> Typst math -> RGBA sprite helper.
    pub fn render_latex_math(
        &self,
        latex: &str,
        display_mode: bool,
        width_pt: f32,
        dpi_scale: f32,
        dark_mode: bool,
    ) -> Result<Arc<RenderedBitmap>> {
        let typst_math = mitex::convert_math(latex.trim(), None)
            .map_err(|e| anyhow::anyhow!("MiTeX conversion failed: {e}"))?;
        let wrapped = if display_mode {
            format!("$ {} $", typst_math.trim())
        } else {
            format!("${}$", typst_math.trim())
        };
        self.render_block(&RenderRequest {
            format: NoteFormat::Typst,
            source: wrapped,
            preamble: String::new(),
            bibliography_bib: String::new(),
            width_pt,
            dpi_scale,
            dark_mode,
        })
    }

    /// Compile an arbitrary self-contained Typst document into a real vector PDF (selectable text!).
    pub fn compile_to_pdf(&self, source: &str) -> Result<Vec<u8>> {
        let doc = self.compile_document(source, None)?;
        let pdf_bytes = typst_pdf::pdf(&doc, &typst_pdf::PdfOptions::default())
            .map_err(|errs| anyhow::anyhow!("Typst PDF export failed: {errs:?}"))?;
        Ok(pdf_bytes)
    }

    fn compile_document(&self, source: &str, resource: Option<(&str, Bytes)>) -> Result<PagedDocument> {
        let main_id = FileId::new(RootedPath::new(
            VirtualRoot::Project,
            VirtualPath::new("/doc.typ").expect("valid virtual path"),
        ));
        let main_source = Source::new(main_id, source.to_string());
        let world = PasteTypstWorld {
            library: &self.library,
            main_id,
            main_source,
            resource,
            vault_root: self.vault_root.as_deref(),
        };
        typst::compile::<PagedDocument>(&world).output
            .map_err(|errs| anyhow::anyhow!("Typst PDF compile failed: {errs:?}"))
    }
}

fn build_wrapped_document(
    body: &str,
    preamble: &str,
    has_bib: bool,
    width_pt: f32,
    dark_mode: bool,
) -> (String, usize) {
    let fonts = global_fonts();
    let mut font_list = vec![
        "\"Libertinus Serif\"".to_string(),
        "\"New Computer Modern\"".to_string(),
    ];
    for cjk in &fonts.cjk_families {
        let escaped = cjk.replace('"', "\\\"");
        font_list.push(format!("\"{escaped}\""));
    }
    let font_tuple = format!("({})", font_list.join(", "));
    let fg = if dark_mode { "#E2E8F0" } else { "#1E293B" };
    let heading_fg = if dark_mode { "#F8FAFC" } else { "#0F172A" };

    let mut header = String::new();
    header.push_str(&format!(
        "#set page(width: {width_pt:.1}pt, height: auto, margin: 8pt, fill: none)\n"
    ));
    header.push_str(&format!(
        "#set text(font: {font_tuple}, size: 11.5pt, fill: rgb(\"{fg}\"), lang: \"zh\")\n"
    ));
    header.push_str("#set par(leading: 0.65em, justify: false)\n");
    header.push_str(&format!(
        "#show heading: set text(fill: rgb(\"{heading_fg}\"), weight: \"bold\")\n"
    ));
    header.push_str("#show math.equation: set text(font: \"New Computer Modern Math\")\n");
    if !preamble.trim().is_empty() {
        header.push_str(preamble);
        if !preamble.ends_with('\n') {
            header.push('\n');
        }
    }

    let header_lines = header.lines().count();
    let mut full = header;
    full.push_str(body);
    if has_bib && body.contains('@') && !body.contains("#bibliography") {
        // Attach invisible bibliography so `@citekey` resolves natively without appending a huge ref list
        full.push_str("\n#hide[#bibliography(\"/library.bib\", title: none)]\n");
    }

    (full, header_lines)
}

fn compute_cache_key(req: &RenderRequest, width_pt: f32, dpi_bucket: f32) -> String {
    let mut hasher = Sha256::new();
    hasher.update(match req.format {
        NoteFormat::Typst => b"typ",
        NoteFormat::Markdown => b"md_",
    });
    hasher.update(req.source.as_bytes());
    hasher.update(b"\x00");
    hasher.update(req.preamble.as_bytes());
    hasher.update(b"\x00");
    hasher.update(req.bibliography_bib.as_bytes());
    hasher.update(format!("|{:.0}|{:.2}|{}", width_pt.round(), dpi_bucket, req.dark_mode).as_bytes());
    hex::encode(hasher.finalize())
}

fn convert_diag(
    world: &PasteTypstWorld<'_>,
    main_source: &Source,
    diag: &typst::diag::SourceDiagnostic,
    header_lines: usize,
) -> TypstDiagnostic {
    let (line, col) = world
        .range(diag.span)
        .and_then(|range| {
            let l = main_source.lines().byte_to_line(range.start)?;
            let c = main_source.lines().byte_to_column(range.start)?;
            Some((l.saturating_sub(header_lines) + 1, c + 1))
        })
        .map(|(l, c)| (Some(l), Some(c)))
        .unwrap_or((None, None));

    TypstDiagnostic {
        severity: match diag.severity {
            Severity::Error => "error".into(),
            Severity::Warning => "warning".into(),
        },
        message: diag.message.to_string(),
        line,
        col,
    }
}

struct PasteTypstWorld<'a> {
    library: &'a LazyHash<Library>,
    main_id: FileId,
    main_source: Source,
    resource: Option<(&'a str, Bytes)>,
    vault_root: Option<&'a std::path::Path>,
}

impl World for PasteTypstWorld<'_> {
    fn library(&self) -> &LazyHash<Library> {
        self.library
    }

    fn book(&self) -> &LazyHash<FontBook> {
        &global_fonts().book
    }

    fn main(&self) -> FileId {
        self.main_id
    }

    fn source(&self, id: FileId) -> FileResult<Source> {
        if id == self.main_id {
            return Ok(self.main_source.clone());
        }
        Err(FileError::NotFound(PathBuf::from(
            id.vpath().get_without_slash(),
        )))
    }

    fn file(&self, id: FileId) -> FileResult<Bytes> {
        let rel = std::path::Path::new(id.vpath().get_without_slash());
        if let Some((name, bytes)) = &self.resource {
            if rel == std::path::Path::new(name) {
                return Ok(bytes.clone());
            }
        }
        if let Some(root) = self.vault_root {
            let candidate = root.join(rel);
            if candidate.starts_with(root) && candidate.is_file() {
                let data = std::fs::read(&candidate)
                    .map_err(|e| FileError::from_io(e, &candidate))?;
                return Ok(Bytes::new(data));
            }
        }
        Err(FileError::NotFound(rel.to_path_buf()))
    }

    fn font(&self, index: usize) -> Option<Font> {
        global_fonts().fonts.get(index).cloned()
    }

    fn today(&self, _offset: Option<Duration>) -> Option<Datetime> {
        let now = Local::now();
        Datetime::from_ymd(now.year(), now.month() as u8, now.day() as u8)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offline_typst_renders_complex_math_cjk_and_citations() {
        let engine = TypstEngine::new(None);
        let bib = r#"
@inproceedings{vaswani2017attention,
  title = {Attention Is All You Need},
  author = {Vaswani, Ashish and Shazeer, Noam},
  booktitle = {NeurIPS},
  year = {2017}
}
"#;
        let source = r#"
= Scaled Dot-Product Attention 推导
根据 @vaswani2017attention，注意力权重矩阵满足：
$ "Attention"(Q, K, V) = "softmax"((Q K^T) / sqrt(d_k)) V $
其中方差归一化因子 $1 / sqrt(d_k)$ 防止内积随维度 $d_k$ 线性发散。
"#;
        let bmp = engine
            .render_block(&RenderRequest {
                format: NoteFormat::Typst,
                source: source.into(),
                preamble: "#let KL = math.op(\"KL\")".into(),
                bibliography_bib: bib.into(),
                width_pt: 360.0,
                dpi_scale: 2.0,
                dark_mode: false,
            })
            .unwrap();

        assert!(
            bmp.width_px > 400 && bmp.height_px > 80,
            "unexpected render dimensions: {}x{}, diags={:?}",
            bmp.width_px,
            bmp.height_px,
            bmp.diagnostics
        );
        assert_eq!(bmp.rgba_bytes.len(), (bmp.width_px * bmp.height_px * 4) as usize);
        // Must contain visible non-transparent ink pixels
        assert!(bmp.rgba_bytes.chunks_exact(4).any(|px| px[3] > 200));

        // Second identical render should hit LRU cache in ~0ms
        let cached = engine
            .render_block(&RenderRequest {
                format: NoteFormat::Typst,
                source: source.into(),
                preamble: "#let KL = math.op(\"KL\")".into(),
                bibliography_bib: bib.into(),
                width_pt: 360.0,
                dpi_scale: 2.0,
                dark_mode: false,
            })
            .unwrap();
        assert_eq!(cached.width_px, bmp.width_px);
    }

    #[test]
    fn offline_markdown_with_mitex_latex_math_renders_cleanly() {
        let engine = TypstEngine::new(None);
        let md = r#"
## Variational Lower Bound
Given observations $x$ and latent $z$, **ELBO** satisfies:

$$
\mathcal{L}(\theta, \phi; x) = \mathbb{E}_{q_\phi(z|x)}\left[\log \frac{p_\theta(x, z)}{q_\phi(z|x)}\right]
$$

- [x] Verify KL non-negativity
- See [[song2021score]]
"#;
        let bmp = engine
            .render_block(&RenderRequest {
                format: NoteFormat::Markdown,
                source: md.into(),
                preamble: String::new(),
                bibliography_bib: String::new(),
                width_pt: 340.0,
                dpi_scale: 1.5,
                dark_mode: false,
            })
            .unwrap();

        assert!(
            bmp.width_px > 200 && bmp.height_px > 60,
            "markdown render failed: diags={:?}",
            bmp.diagnostics
        );
        assert!(bmp.rgba_bytes.chunks_exact(4).any(|px| px[3] > 200));
    }
}
