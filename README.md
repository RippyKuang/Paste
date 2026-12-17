# Paste

Cross-platform, local-first academic literature management and **Unified Spatial Canvas** ("A3 paper printing a B5 paper") deep-reading workbench.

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
