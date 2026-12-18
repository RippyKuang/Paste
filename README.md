# Paste

Cross-platform, local-first academic literature management and **Unified Spatial Canvas** ("A3 paper printing a B5 paper") deep-reading workbench.

Run `./scripts/run_linux.sh` to open Paste on Linux. To add Paste to the application menu and dock, run `./scripts/run_linux.sh --install-launcher`. The launcher opens the release build in this checkout.

Choose **新建独立笔记** from the library's add menu (**+** on phones) to open an infinite canvas without a PDF. Notes inherit the current collection. Find them in **独立笔记** or search their titles and text. They stay out of BibTeX exports.

In a paper or a fixed-size note, tap the **›＋** on the last page to open a new blank sheet. Tap the page number to insert a blank sheet before or after the current page, or choose **删除当前页**. Confirming removes that page and its annotations from the synced canvas. At least one page remains, and the PDF file stays unchanged. To enable pages in an infinite standalone note, select **设置 → 纸张大小 → 自定义宽高**.

On desktop, hover over a drawing tool to see its shortcut. Use **P** for pen, **L** for lasso, **E** for eraser, **G** for shapes, **T** for text notes and **V** for pan and select. **H** selects the highlighter and **S** selects PDF text.

Use **S** and drag across PDF text to highlight, add a margin note or copy. Click a highlight with **S** or **V** to change its color, open or add a margin note, or delete it with the trash icon, **Delete** or **Backspace**. Deleting a highlight keeps its note. **Esc** dismisses the selection.

**Ctrl+Z** undoes canvas edits, including ink, highlights, notes and images. **Ctrl+Shift+Z** or **Ctrl+Y** redoes them. On macOS, use **⌘** in place of **Ctrl**. While typing in a note, the shortcuts act on the text. A new margin note and its highlight undo together.

Open **⋮ → 导出 PDF** to save an annotated copy in the current page order. The export includes the paper background, original pages, blank sheets, ink, highlights, images and typeset notes. Infinite sheets fit their contents with a 24 pt margin. The original document stays unchanged.

To delete a paper or note, select it and click the trash icon or press **Delete**. On phones, tap the trash icon on the card. Confirm to move it to **回收站**, where you can restore it with its annotations or permanently remove the entry. Paste leaves the original PDF and Zotero library untouched. Zotero sync skips the source keys of permanently removed entries.

On Android, swipe a paper row to scroll and long-press a tablet row to drag it to a collection. The reader keeps drawing tools above the page. Tap the current tool for pen width, pressure, selection, erasing, shapes or text. Tap the color circle for presets and custom colors. The pen writes and one finger erases by default. Open **更多操作 → 设置 → 单指功能** to switch to panning or the selected tool. Two fingers pan and zoom.

## Architecture

- **UI Layer (`app/`)**: Flutter (Linux, Windows, macOS, Android Tablet & Phone) using MVVM + Repository pattern and `pdfrx` (PDFium).
- **Core Engine (`rust/`)**: Rust workspace exposed via `flutter_rust_bridge` v2:
  - `paste_model`: Canonical domain models, page-anchored A3/B5 coordinate math, and R-Tree spatial queries.
  - `paste_crdt`: Loro CRDT (`CatalogDoc` with Moveable Tree collections + per-paper `CanvasDoc` with Fugue Text CRDT and atomic binary vector strokes).
  - `paste_store`: Local-first SQLite + FTS5 projection cache, SHA-256 content-addressed blob storage, and open-format exporter.
  - `paste_typst`: Offline native embedded `typst` + `typst-render` + `mitex` (LaTeX-to-Typst) + `hayagriva` (bibliography) engine with OS CJK font discovery.
  - `paste_importer`: PDF metadata / DOI / arXiv enrichment, BibTeX import/export, and Zotero `zotero.sqlite` importer.
  - `paste_sync`: Local-first Google Drive (`drive.file`) append-only sync protocol (Phase 2).
  - `paste_ffi`: `flutter_rust_bridge` facade.

See [docs/architecture.md](docs/architecture.md) for the complete architecture, CRDT schema, coordinate system, and sync specification.
