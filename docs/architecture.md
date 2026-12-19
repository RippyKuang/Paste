# Paste — 系统架构设计、数据与同步协议及分阶段实施计划

> **目标**：构建一款跨平台（Linux / Windows / macOS / Android 平板 / Android 手机）、离线优先（Local-First）的科研与工程精读应用，融合 **Zotero 级文献组织体系** 与 **“A3 纸打印 B5 论文”统一空间画布多模态精读体验**，后台基于 **Google Drive（`drive.file` 可见专用文件夹）** 实现零服务端、零冲突多端同步。

---

## 1. 总体系统架构（Flutter UI + Rust Core）

Flutter 负责界面和交互，Rust 工作区负责文库、同步和排版。[PasteFfiService](../app/lib/data/services/paste_ffi_service.dart) 通过 `dart:ffi` 调用 [paste_ffi](../rust/crates/paste_ffi/src/lib.rs) 导出的 C 接口。下文同时记录设计目标与实施计划，已交付功能及支持平台见 [README](../README.md)。

```mermaid
flowchart TD
    subgraph UI["Flutter UI 层 (MVVM + Repository)"]
        LIB["文献库界面 (合集树 / 筛选器 / 检索 / 详情)"]
        CANVAS["统一空间画布 (A3/B5 视口 / PDF / 墨迹 / 笔记 / 贴图)"]
        MOBILE["移动端适配 (平板手写工具栏 / 手机正文聚焦模式)"]
    end

    subgraph NATIVE["平台原生桥接层"]
        INK["Android Jetpack Ink 前缓冲层（等宽笔与荧光笔）"]
        PDFIUM["PDFium / pdfrx (分块高清渲染 + 文本选取提取)"]
        AUTH["OAuth2 / 系统剪贴板 / 相机 / 文件系统"]
    end

    subgraph FFI["FFI 边界 (dart:ffi + C ABI)"]
        BRIDGE["JSON 请求与响应 / RGBA 像素和附件字节"]
    end

    subgraph RUST["Rust Core 跨平台内核 (Cargo Workspace)"]
        MODEL["paste_model (领域模型与坐标系数学)"]
        CRDT["paste_crdt (Loro CRDT: Moveable Tree / Text / Canvas)"]
        STORE["paste_store (SQLite + FTS5 索引 + SHA-256 Blob 存储)"]
        TYPST["paste_typst (内嵌 typst + typst-render + mitex + hayagriva)"]
        IMPORT["paste_importer (DOI / arXiv / BibTeX / zotero.sqlite 迁移)"]
        SYNC["paste_sync (Google Drive v3 Append-Only 增量同步引擎)"]
    end

    UI --> NATIVE
    UI --> FFI
    FFI --> RUST
    CRDT --> STORE
    SYNC --> CRDT
    SYNC --> STORE
    TYPST --> STORE
    IMPORT --> CRDT
    IMPORT --> STORE
```

### 为什么选择该架构
- Rust 工作区实现 CRDT 合并、SQLite 全文索引、Typst 离线编译、BibTeX/Zotero 解析和 Google Drive 同步。Linux 和 Android 从应用包加载 `libpaste_ffi.so`。
- **Flutter 分层规范**：严格遵循 `lib/ui`（View + `ChangeNotifier` ViewModel）→ `lib/domain`（不可变领域模型与复杂 UseCase）→ `lib/data`（Repository + Rust FFI / 平台 Service），避免 UI 与数据逻辑耦合。

---

## 2. 仓库与工程目录规划

```text
Paste/
├── docs/                           # 架构与协议归档文档
├── connector/                      # Chrome 与 Firefox 浏览器扩展
├── rust/                           # Rust Core Cargo Workspace
│   ├── Cargo.toml
│   └── crates/
│       ├── paste_model/            # 领域模型、Page-Local 坐标与 R-Tree 空间索引
│       ├── paste_crdt/             # Loro CatalogDoc & CanvasDoc 封装、快照与增量编解码
│       ├── paste_store/            # SQLite + FTS5 投影库、SHA-256 Blob 管理器、开放格式导出
│       ├── paste_typst/            # 离线 Typst/MiTeX/Hayagriva 渲染引擎与字体/缓存管理
│       ├── paste_importer/         # PDF 元数据、DOI/arXiv 抓取、BibTeX、Zotero 迁移器
│       ├── paste_sync/             # Google Drive REST v3 + OAuth2 PKCE + Append-Only 同步
│       └── paste_ffi/              # Rust 核心导出的 C 接口
└── app/                            # Flutter 多端应用
    ├── pubspec.yaml
    ├── lib/
    │   ├── domain/                 # Dart 不可变领域模型与 UseCases
    │   ├── data/                   # RustBridgeService / PdfService / Repositories
    │   └── ui/
    │       ├── core/               # 主题、快捷键、通用组件、响应式断点
    │       └── features/
    │           ├── library/        # Zotero 式三栏文献库（合集树/列表/元数据与反链）
    │           ├── canvas/         # 统一空间画布（视口、渲染管线、笔迹/笔记/贴图交互）
    │           ├── reader_mobile/  # 安卓手机正文聚焦模式与快捷拍照批注
    │           └── sync/           # Google Drive 绑定、同步状态、离线固定策略
    ├── linux/                      # Linux 桌面端入口与系统集成
    └── android/                    # Android 端及 Jetpack Ink 原生手写插件
```

---

## 3. 核心数据模型与解耦存储设计

### 3.1 不可变物理资产层（Content-Addressed Blobs）
- 本地 PDF 原文保存在 `blobs/pdf/<sha256>/<sha256>.pdf`，每份不同的 PDF 独占一个附件目录。打开旧文库时就地移动原文件。遇到被占用的文件，仍可从旧路径读取，下次打开文库时重试。
- 同步目录沿用 `blobs/pdf/<sha256>.pdf`。本地目录变动不会修改题录、批注或云端文件名。
- 图片素材：`blobs/img/<sha256>.<webp|png|jpg>`
- **特性**：写一次即永久不可变、自动去重；调整分类、重命名、批量打标永不移动或重写大文件。

### 3.2 逻辑索引与文献分类（`CatalogDoc` — Loro CRDT）
全部文献组织状态存储于一份轻量 Loro CRDT 文档中，天然支持多端并发修改与语义级无冲突合并：

| 容器名 | Loro 类型 | 数据结构与语义说明 |
| :--- | :--- | :--- |
| `collections` | `LoroTree` | **可移动树 CRDT**。节点元数据 `{ id, name, icon, color, sortOrder, createdAt }`。多端同时拖拽移动/重命名子合集不会产生环或丢失节点。 |
| `items` | `LoroMap<ItemId, LoroMap>` | 文献核心元数据：`id (UUIDv7)`, `pdfSha256`, `pageCount`, `citekey`, `itemType`, `title`, `authors`, `year`, `venue`, `doi`, `arxivId`, `abstractText`, `readingStatus (unread\|reading\|read\|reproducing)`, `starred`, `deleted`。 |
| `collection_items` | `LoroMap<"{colId}:{itemId}", bool>` | **一文多归属（多对多逻辑引用）**。将论文加入或移出合集仅写入一个布尔键值（几十字节）。 |
| `tags` / `item_tags` | `LoroMap` | 标签定义及 `"{itemId}:{tagId}" -> bool` 多对多关联。 |
| `smart_filters` | `LoroMap<FilterId, FilterDef>` | 保存的组合条件检索（Saved Search），以结构化 JSON AST 存储并在本地 SQLite 求值。 |
| `doc_links` | `LoroMap<LinkKey, LinkMeta>` | 跨文献双向链接与引用关系（来源文献/笔记块 → 目标文献/页码/锚点）。 |

### 3.3 单篇文献空间画布（`CanvasDoc_<itemId>` — Loro CRDT）
每篇论文独立一份 CRDT 文档，实现**按篇懒加载同步**，避免打开一篇文章同步全库笔迹：

| 容器名 | Loro 类型 | 数据结构与性能关键设计 |
| :--- | :--- | :--- |
| `sheet_config` | `LoroMap` | 默认 A3/B5 留白配置 `{ leftPt, rightPt, topPt, bottomPt, pageGapPt, bgPattern }` 及单页自定义覆盖。 |
| `page_edits` | `LoroList` | 按顺序记录在指定页前后插入空白页或删除指定页。原页使用 `source:<原始索引>`，新增页使用 UUID。笔迹、高亮、笔记和图片通过 `pageId` 绑定页面，旧版数据按原始页索引读取。生成画布快照时换算为可见页码，PDF 渲染缓存仍使用原始索引。 |
| `preamble` | `LoroText` | 本文档专属 Typst 宏定义（如 `#let E = math.bb("E")`），编译时与全局宏合并。 |
| `strokes` | `LoroMap<StrokeId, StrokeMap>` | **关键性能优化**：每条手写笔迹作为整体原子对象存储（不把单个采样点做成 CRDT 节点），采样点序列 `(x, y, pressure, tiltX, tiltY, dt)` 采用差分量化二进制块（每点约 6–8 字节，一条 200 点笔迹仅 ~1.5 KB），同时记录 `pageIndex`、`bbox`、`tool`、`colorArgb`、`baseWidthPt`、`transform`。多端同时落笔键完全隔离，删除即删键，移动/缩放改 `transform`。 |
| `highlights` | `LoroMap<HighlightId, Highlight>` | 绑定 PDF 正文字符矩形的语义高亮 `{ pageIndex, rects, selectedText, colorArgb, linkedNoteId? }`。 |
| `notes` | `LoroMap<NoteId, NoteMap>` | 空间笔记块：`format (typst \| markdown)`、`anchor { pageIndex, xPt, yPt, widthPt, targetRect?, showConnector }`、`content` 为 **`LoroText`（Fugue 文本 CRDT）**——即便桌面端与平板离线编辑同一推导块也能字符级合并。 |
| `images` | `LoroMap<ImageId, ImageBlock>` | 视觉素材块：`imgSha256`, `ext`, `pageIndex`, `xPt`, `yPt`, `widthPt`, `heightPt`, `rotationDeg`, `cropRect?`, `targetRect?`, `showConnector`, `caption?`。 |

### 3.4 本地查询投影库（SQLite + FTS5）
- 位于本地应用数据目录（`local_index.db`），**永不直接同步到 Google Drive**，完全由 CRDT 状态确定性投影生成。
- 维护三张 FTS5 虚表（支持中英文混合分词/trigram）：
  - `fts_library`：标题、作者、摘要、期刊、标签、citekey
  - `fts_notes`：所有 Markdown / Typst 块源码全文
  - `fts_pdf_text`：后台异步提取的 PDF 页正文文本
- 维护 `blob_cache_state`（缓存 LRU、离线固定标记）与 `sync_cursors`（Google Drive `startPageToken` 及各文档增量水位）。

---

## 4. 统一空间画布设计（“A3 纸打印 B5 论文”）

### 4.1 Page-Anchored 页锚定坐标系
- 设第 $p$ 页 PDF 原始尺寸为 $(W_p, H_p)$（单位 `pt`，1 pt = 1/72 inch），其扩展纸面四周留白为 $(M_L, M_R, M_T, M_B)$。
  - **默认 B5-on-A3 比例**：例如标准 B5 论文（`516 × 729 pt`）左侧保留 `180 pt` 轻批注区，右侧保留 `520 pt` 宽裕推导与贴图区，上下各留 `60 pt`；用户可随时拖拽页边距手柄按文档或按单页扩宽留白。
- **局部原点**：以每页 PDF 左上角为 `(0, 0)`：
  - 正文区域：$x \in [0, W_p],\; y \in [0, H_p]$
  - 左侧留白：$x < 0$；右侧留白：$x > W_p$；上下留白：$y < 0$ 或 $y > H_p$
- **优势**：
  1. 扩宽留白或切换连续竖排/双页并排时，正文上的划线、高亮及旁侧锚定笔记**绝不发生坐标漂移**。
  2. 笔记块与图片可附带 `targetRect`（PDF 某公式/图表区域），可选渲染优雅的贝塞尔牵引线（Connector Callout），上下文一目了然。
  3. **安卓手机小屏适配**：手机默认进入「正文适宽聚焦模式」，留白批注在正文边缘显示锚点气泡；轻触气泡即可展开清晰排版卡片，也可一键切回自由缩放画布。

### 4.2 单视口异构分层渲染管线（由底至顶）
所有图层共享同一个相机变换矩阵 `Camera2D (offsetX, offsetY, scale)` 与按页划分的 **R-Tree 视口裁剪器**：

1. **桌面底板与 A3 扩展纸张层**：浅暖灰工作台 + 纸张实体边界 + 留白区可选淡点阵/方格背景 + B5 PDF 页微投影区分正文与留白。
2. **PDF 原生层（`pdfrx` / PDFium）**：仅渲染视口可见页的高清分块贴图，同时暴露底层文本字符框用于原生文本选取、复制与高亮。
3. **正文高亮与锚定牵引线层**：正片叠底色块 + 公式到旁侧笔记块的柔和贝塞尔引导线。
4. **视觉素材层（Images）**：GPU 纹理缓存渲染代码截图、架构图、拍照素材，支持自由拖拽、等比/裁剪缩放与旋转。
5. **结构化笔记层（Typst & Markdown）**：
   - 浏览态直接作为画布原生态矢量级清晰图元渲染（随缩放倍率动态触发 LOD 重渲染，放大公式不发虚）；
   - 编辑态（桌面端双击 / 移动端点击编辑）弹出轻量悬浮编辑器或底部抽屉编辑器，保持被推导的 PDF 公式留在视野内，150ms 防抖本地实时重渲染。
6. **矢量手写墨迹层**
   - 压感笔的实时预览和已提交笔迹都调用 Flutter 的 `drawVectorStroke`，使用相同的压力曲线和笔尖收束算法。笔尖移动时只重绘独立的预览层。
   - Android 上，等宽笔和荧光笔在整块视口都可书写时使用 Jetpack Ink 前缓冲。屏幕内有纸张边界时，Flutter 负责实时裁剪和绘制。
   - 有限画布以每张纸的外缘为界，包含 PDF 周围的留白。笔尖离开再返回纸面时，保留相互独立的线段，一次撤销整笔。缩小纸张会裁剪显示范围，原有内容仍会保留。无限画布允许在任意位置书写。

---

## 5. 全离线原生 Typst & Markdown 渲染引擎（`paste_typst`）

- **真实内嵌 `typst` Rust 编译器**：不依赖任何远端编译服务、无浏览器/WASM 开销。
- **字体策略**：
  - 内置 `typst-assets` 数学与西文字体（New Computer Modern Math / Libertinus Serif / 等宽字体，约 15MB），确保所有终端数学排版像素级一致；
  - 启动时通过 `fontdb` 自动扫描操作系统字体目录（Linux `/usr/share/fonts`、Android `/system/fonts`、Win/macOS 系统字体），零体积开销完美支持中文排版。
- **自动尺寸包装与公共宏**：编译每个笔记块时自动注入 `#set page(width: <blockWidth>, height: auto, margin: 4pt, fill: none)` 以及全局/文档级 `#preamble`，块高度随公式推导内容自动伸展。
- **Markdown + LaTeX 统一数学管线**：Markdown 块通过 `pulldown-cmark` 解析结构（保留可点击复选框、可复制代码块、可跳转 `[[双向链接]]`），其中的 `$...$` / `$$...$$` 行内与块级公式通过 Rust **`mitex`** 直接翻译为 Typst 数学树并交由 `typst-render` 输出，彻底免除 KaTeX/WebView 依赖。
- **文献库直连引用（`hayagriva`）**：将 `CatalogDoc` 动态映射为内存 `hayagriva` 文献库，在任意 Typst 笔记中键入 `@vaswani2017attention` 即可原生渲染标准学术引文，点击跳转至对应论文。
- **分级渲染与容错**：使用 `typst-render`（`tiny-skia`）按 `LOD = clamp(devicePixelRatio * zoom, 1.0, 4.0)` 输出 RGBA 纹理并做 LRU 缓存（单块重编译 2–15ms）；编辑过程中语法未写完报错时保留上一帧有效渲染结果，并在编辑器底部显示精确行列错误提示。

---

## 6. Local-First + Google Drive 同步协议（`drive.file`）

### 6.1 Google Drive 可见目录结构
使用 `https://www.googleapis.com/auth/drive.file` 权限，在用户网盘根目录创建清晰可见的专用文件夹（默认 `My Drive/PasteLibrary/`）：

```text
My Drive/PasteLibrary/
├── manifest.json                         # Schema 版本、Vault ID、人类可读说明
├── blobs/                                # 不可变内容寻址大资产（SHA-256 去重）
│   ├── pdf/<sha256>.pdf
│   └── img/<sha256>.webp
├── sync/                                 # Append-Only CRDT 状态（绝不原地覆盖！）
│   ├── catalog/
│   │   ├── snap_<epoch>_<hash>.loro      # 定期压缩的完整目录快照
│   │   └── ops_<deviceId>_<seq>.loro     # 各设备独立追加的轻量增量包
│   └── canvases/
│       └── <itemId>/                     # 按论文隔离，支持按需同步
│           ├── snap_<epoch>_<hash>.loro
│           └── ops_<deviceId>_<seq>.loro
└── exports/                              # 开放可读镜像（可选自动更新）
    ├── library.bib                       # 完整 BibTeX 导出
    └── notes/<citekey>/
        ├── notes.typ                     # 该论文全部 Typst/Markdown 笔记汇总
        └── metadata.json
```

### 6.2 零冲突同步流程

```mermaid
sequenceDiagram
    participant Pad as Android 平板 (device_pad)
    participant GD as Google Drive (PasteLibrary/)
    participant Desk as Linux 电脑 (device_desk)

    Note over Pad,Desk: 离线并发：平板在论文 A 画墨迹，电脑同时在论文 A 写 Typst 并修改合集
    Pad->>Pad: 本地提交至 Loro + SQLite (<1ms)
    Desk->>Desk: 本地提交至 Loro + SQLite (<1ms)

    Note over Pad,GD: 联网后只追加自己设备前缀文件（零覆盖冲突）
    Pad->>GD: 上传 sync/canvases/A/ops_pad_0042.loro
    Desk->>GD: 上传 sync/catalog/ops_desk_0108.loro
    Desk->>GD: 上传 sync/canvases/A/ops_desk_0019.loro

    Note over Pad,Desk: 通过 Drive changes.list(startPageToken) O(1) 增量拉取
    Desk->>GD: changes.list(pageToken) -> 发现 ops_pad_0042.loro
    Desk->>Desk: loro_canvas_A.import(ops_pad_0042) -> 墨迹与公式无损合并
    Pad->>GD: changes.list(pageToken) -> 发现 ops_desk_0108 & ops_desk_0019
    Pad->>Pad: loro_catalog & loro_canvas_A.import(...) -> 分类与公式同步呈现
```

- **快照压缩（Compaction）**：当单文档 `ops_*` 文件超过 30 个时，在线设备生成新全量快照 `snap_<epoch+1>_<hash>.loro`，旧 `ops_*` 延迟 7 天安全回收，兼顾新设备冷启动速度与弱网设备安全。
- **按端缓存策略**：
  - **电脑端**：默认全量缓存；
  - **安卓平板**：全量同步 `catalog/`，按「精读中 / 复现中」状态或指定合集自动离线固定 PDF 与画布；
  - **安卓手机**：全量同步 `catalog/`（离线可秒搜/改标签/调分类），打开具体论文时按需拉取 PDF 与画布并受磁盘 LRU 配额管理。

---

## 7. 当前本机环境检查与分阶段实施计划

### 本机环境检查结果（Ubuntu 24.04.5 LTS，x86_64，15 GiB RAM，可用磁盘 123 GB）
- **已就绪**：`git`, `curl`, `unzip`, `tar`, `cmake`, `pkg-config`, `gcc`, `g++`, `gtk+-3.0 (3.24.41)`, `Node v22`, `Python 3`。
- **待安装（Phase 0）**：
  - **Rust 工具链**：通过官方 `rustup` 安装至用户目录 `~/.cargo`（无需 root）。
  - **Flutter SDK**：安装至用户目录 `~/development/flutter`（无需 root）。
  - **Linux 桌面构建依赖**：Flutter Linux 编译需要 `clang` 与 `ninja-build`（安装阶段会确认是否可直接通过 `apt` 或用户态方式安装）。

### 分阶段里程碑（Roadmap）

| 阶段 | 核心目标与交付物 | 关键验收标准 |
| :--- | :--- | :--- |
| **Phase 0 环境与骨架** | 安装 Rust / Flutter 工具链，初始化 Cargo 和 Flutter 工程，跑通 `dart:ffi` 调用与 Linux 桌面窗体。 | `cargo test` 通过，`flutter run -d linux` 启动并成功调用 Rust FFI。 |
| **Phase 1A：文献与画布内核** | 完成 `paste_model`、`paste_crdt`（Loro `CatalogDoc` + `CanvasDoc`）、`paste_store`（SQLite + FTS5 + SHA-256 Blob）。 | 单元测试覆盖：多级合集树并发移动、一文多归属、三端并发修改无冲突 CRDT 合并、中英文 FTS5 毫秒级检索。 |
| **Phase 1B：离线 Typst/MiTeX 引擎** | 完成 `paste_typst`：内嵌 `typst` + `typst-render` + 系统 CJK 字体 + `mitex` 公式桥接 + `hayagriva` 文献引用。 | 离线编译含复杂矩阵/定理/中文/引用的 Typst 块，单块耗时 <25ms，输出高清 RGBA 图像并通过单测。 |
| **Phase 1C：Zotero 级文献库 UI 与导入器** | 完成三栏文献库界面（无限级合集树、多归属、标签、状态、星标、Saved Search、FTS5 检索）、PDF 拖入、DOI/arXiv 自动元数据抓取、BibTeX 导入导出与 `zotero.sqlite` 直连迁移。 | 可导入真实 PDF/BibTeX/Zotero 库，修改分类不复制 PDF 文件，检索与筛选秒级响应。 |
| **Phase 1D：A3/B5 统一空间画布（Linux MVP 闭环）** | 完成单视口空间画布：`pdfrx` PDF 渲染+文本选取高亮、可调 A3 留白纸面、R-Tree 视口裁剪、压感矢量墨迹（绘/擦/套索）、画布内实时离线 Typst/Markdown 块、剪贴板/拖放贴图与公式牵引锚点。 | 在 Linux 桌面完整跑通单篇论文多模态精读闭环，退出重启后全部状态无损恢复。 |
| **Phase 2：Google Drive 本地优先同步** | 完成 `paste_sync`（OAuth2 PKCE + `drive.file`、`PasteLibrary/` Append-Only 上传、`changes.list` 增量拉取、快照压缩、开放可读 `exports/` 镜像）。 | 两个独立本地实例共享同一 Google Drive 目录，离线并发修改分类/笔记/墨迹后联网自动无损合并。 |
| **Phase 3：Android 平板与手机端** | 用 Android NDK 交叉编译 Rust Core，集成 Flutter 压感书写和 Jetpack Ink 等宽笔预览，支持防误触、笔身按键、平板工具栏、手机正文聚焦和拍照贴图。 | 安卓平板 S-Pen/通用触控笔流畅低延迟书写，手机小屏可便捷查阅、打标与拍照贴图，并与桌面端经 Google Drive 实时互通。 |
| **Phase 4：双向知识图谱与分发打包** | 跨文献 `[[引用]]` / `@citekey` 反链面板、PDF 全文后台索引、批注版 PDF 导出、Linux/Android/Windows/macOS 发行包构建。 | 完整科研精读工作流闭环，可日常投入使用。 |

---

> [!IMPORTANT]
> **请评审以上架构与实施计划**：
> 1. 如果你确认按此方案推进，请点击 **Proceed** 或直接回复确认，我将立即进入 **Phase 0（工具链配置与工程骨架初始化）** 并推进 **Phase 1 Linux 桌面垂直闭环 MVP**。
> 2. 关于 Linux 编译依赖：当前系统缺少 `clang` 和 `ninja-build`（构建 Flutter Linux 原生外壳所需）。你也可以同时告知：应用名称是否就定为 **Paste**（或你有其他命名偏好），以及是否方便执行 `sudo apt install clang ninja-build`（或更倾向完全免 sudo 的用户态方案）。
