<p align="center">
  <img src="app/branding/paste_icon.svg" width="80" alt="Paste 图标">
</p>

<h1 align="center">Paste</h1>

<p align="center">
  <strong>在一张画布上读论文、写推导、做批注</strong><br>
  本地优先的文献管理与 PDF 阅读工具，支持 Windows、Linux 和 Android。
</p>

<p align="center">
  <a href="https://github.com/RippyKuang/Paste/releases">版本下载</a> ·
  <a href="#功能">功能</a> ·
  <a href="#下载安装">安装</a> ·
  <a href="#浏览器插件">浏览器插件</a><br>
  <a href="#环境配置">环境</a> ·
  <a href="#编译与运行">编译运行</a> ·
  <a href="https://github.com/RippyKuang/Paste/issues">反馈</a> ·
  <a href="LICENSE">GPL-3.0-only</a>
</p>

[![阅读器显示章节目录、路线图上的手写圈注，以及从正文高亮连到页边的中文解读和 Typst 公式](docs/images/reader.png)](docs/images/reader.png)

*截图使用虚构文库，点击可查看原图。*

## 功能

### 在论文旁写笔记

打开 PDF 后，可以调整页面四周的留白，在原文旁手写、贴图或插入笔记。选中一段文字后添加笔记，连线会指回原文。Markdown 和 Typst 文本框支持边写边预览，也可以拖动和缩放。

- **只想写笔记**　从文库选择「新建独立笔记」，直接在空白页或无限画布上书写。
- **用平板做批注**　在「更多操作 → 设置 → 单指功能」中选择「擦除」，就能用压感笔写字、单指擦除、双指平移和缩放。单指也可以设为「平移」或「跟随工具」。
- **整理和导出**　从阅读器左侧栏切到「页面」，可拖动排序、复制、剪切、删除或导出选中页。右上角的 `+` 插入外部 PDF，末页的 `›＋` 新增空白页。「更多操作 → 导出 PDF」会把批注和笔记保存到新文件，保留原始 PDF。

### 从文库追踪引用

导入本地 PDF、BibTeX 或 Zotero 文库，也可以通过 DOI、arXiv 编号或 [Paste Connector](#浏览器插件) 添加论文。用多级彩色文件夹和标签归类，通过「最近阅读」继续上次的工作，或将整库题录导出为 BibTeX。

文库搜索支持组合阅读状态和关键词。例如，`未读/精读中 SLAM` 会找出匹配 `SLAM` 且状态为「未读」或「精读中」的条目。只输入 `已复现` 就能查看全部已复现的论文。

[![文库按日期列出文献和笔记，右侧关系图谱围绕选中的论文展示 9 个条目和 12 条连线](docs/images/library-graph.png)](docs/images/library-graph.png)

选中文献，打开右侧详情栏。「相关」列出当前文库中的引用、被引和手动关联，支持搜索添加关联文献。「关系图谱」沿这些关系逐层展开，显示与当前论文连通的所有条目。手机上从条目的 `…` 菜单进入。

- **读图**　蓝色箭头从引用方指向被引用的文献，双向箭头表示互引，绿色虚线表示手动关联。
- **探索**　悬停可突出相邻连线，单击节点查看完整标题，双击打开论文。拖动节点调整位置，拖动空白处平移，使用滚轮或双指缩放。「适配图谱」可恢复全图视野。
- **识别范围**　首次分析会读取本机可用的 PDF。尚未下载的文献或缺少文本层的扫描件可能无法识别引用关系。

### 阅读时预览图表和参考文献

在平移模式（`V`）或选文模式（`S`）下，把鼠标移到正文中的引用编号上即可预览，单击可跳到目标位置。Android 上长按预览、轻点跳转。

| 悬停 `Fig. 1` 预览 | 单击 `[2]` 定位 |
| --- | --- |
| [![在第 2 页预览第 1 页的路线图和图注](docs/images/figure-preview.png)](docs/images/figure-preview.png) | [![参考文献第 2 条被高亮，左下角提供返回第 2 页的按钮](docs/images/reference-jump.png)](docs/images/reference-jump.png) |

点击左下角的返回按钮或按 `Esc` 回到原处。阅读器还支持表格、编号公式、外部链接和作者年份式引用。若 PDF 没有内置链接，Paste 会尝试从正文和参考文献表中匹配目标。识别效果取决于文本层和排版。

左侧「文档目录」支持搜索。没有书签时，Paste 会尝试从标题和版式生成目录。选文模式下，双击英文单词即可选中整词，进行高亮、批注或[划词翻译](#数据与联网行为)。

### 跨设备阅读

本地文库无需注册账号。需要在电脑和平板之间同步时，可选 Google Drive 或本地云盘目录。每台设备可以独立选择「全量离线」「精读与星标」或「按需拉取」。阅读器优先渲染可见页面，沿滚动方向预加载相邻页，回翻时复用缓存。

### 常用操作

| 操作 | 用法 |
| --- | --- |
| 多选条目 | 电脑上按住 `Ctrl` 逐个单击，Android 上长按首个条目后勾选。 |
| 管理分类和标签 | 右键或长按文件夹，可改名、设置颜色和新建子分类。标签筛选框旁的眼睛按钮可显示未使用的标签。删除标签会保留文献。 |
| 找到原始 PDF | 右键文献选择「打开文件目录」。Android 上长按单篇论文后打开 `…` 菜单。每份 PDF 有独立的本地目录。 |
| 搜索正文 | `Ctrl+F` 打开搜索。输入关键词后按 `Enter` 或 `Shift+Enter` 在结果间跳转。 |
| 切换视图 | `Ctrl+0` 适配画布，`Ctrl+1` 适配正文。Windows 上可用 `Ctrl` 加滚轮围绕指针缩放。 |
| 书写与编辑 | `P` 写字，`H` 荧光笔，`E` 擦除，`L` 套索，`G` 图形，`T` 插入笔记。`Ctrl+V` 可向画布粘贴图片。 |
| 撤销与重做 | `Ctrl+Z` 撤销，`Ctrl+Shift+Z` 或 `Ctrl+Y` 重做。 |

## 下载安装

从 [GitHub Releases](https://github.com/RippyKuang/Paste/releases) 的 **Assets** 下载对应文件。直接使用发行包无需安装 Flutter、Rust 或 Node.js。

- **Windows x64**　下载 `Paste-windows-x64.zip`，完整解压后运行 `Paste\paste_app.exe`。从 v1.1.0 起提供原生 Windows 版，详见 [Windows 安装与升级](#windows-安装与升级)。
- **Linux x64**　解压 `Paste-linux-x64.tar.gz`，执行 `./Paste/paste_app`。需要 GTK 3，请保留程序旁的 `lib/`、`data/` 和 `share/`。
- **Android ARM64**　在 Android 8.0 及以上的 ARM64 设备上安装 `Paste-android-arm64.apk`。文件名以 `-test.apk` 结尾的构建使用临时测试签名，可能无法覆盖安装。切换签名前请备份文库。
- **Chrome 和 Firefox**　分别下载 `paste-connector-chrome.zip` 或 `paste-connector-firefox.zip`，按[安装与配对](#安装与配对)连接桌面端。

**校验下载**　将同一版本的 `SHA256SUMS` 放在下载目录。在 Linux 上运行 `sha256sum --ignore-missing -c SHA256SUMS`，Windows 校验方法见下文。

**源码与许可证**　从 v1.1.1 起，发布页单独提供 `LICENSE` 和 `Paste-source.tar.gz`。源码包包含对应版本的项目源码、依赖锁文件和构建脚本。旧版源码可在对应发布页下载 `Source code`。

### 第一次使用

1. 在文库点「新建 / 导入条目」，选择「导入本地 PDF 文件…」或「新建独立笔记」。手机上点 `+` 打开菜单。
2. 在电脑上双击论文打开阅读器，按 `S` 后拖选原文，在浮动工具栏中添加高亮或笔记。按 `T` 后点击页边空白处，可以直接写一段 Markdown 或 Typst。
3. 从「更多操作 → 导出 PDF」保存带批注的副本。原文和可继续编辑的笔记仍保留在文库中。

### Windows 安装与升级

1. 打开 [Releases](https://github.com/RippyKuang/Paste/releases)，在同一个版本的 **Assets** 中下载 `Paste-windows-x64.zip` 和 `SHA256SUMS`。GitHub 自动提供的 `Source code` 压缩包只包含源代码。
2. 在下载目录打开 PowerShell，运行下方命令。核对输出的哈希与清单中对应文件的值，两者一致后再解压。
3. 将 ZIP **全部解压**到固定目录，运行 `Paste\paste_app.exe`。保留相邻的 DLL 和 `data` 文件夹。需要桌面入口时，右键该 EXE，选择「发送到 → 桌面快捷方式」。原生 Windows 版无需 WSL。
4. 升级时先退出 Paste，备份 `%APPDATA%\dev.paste\paste_app\paste_vault`。将新版完整解压到新文件夹，确认文库和批注正常后再替换旧程序目录。沿用原路径即可继续使用原快捷方式。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\Paste-windows-x64.zip
Select-String -LiteralPath .\SHA256SUMS -Pattern '  Paste-windows-x64\.zip$'
```

若启动时提示缺少 `VCRUNTIME140.dll` 或 `MSVCP140.dll`，请安装微软提供的 [Visual C++ x64 运行库](https://aka.ms/vc14/vc_redist.x64.exe)。开发者可参考 [Windows x64 编译步骤](#windows-x64)。

## 环境配置

以下命令适用于 Ubuntu 24.04 x86-64。Windows 开发者可直接查看 [Windows x64](#windows-x64)，只构建插件可跳到[插件打包](#插件打包)。克隆后，除非另有说明，命令均从仓库根目录执行。

### 基础工具

```bash
sudo apt update
sudo apt install -y git curl unzip xz-utils zip python3 build-essential clang cmake \
  ninja-build pkg-config libgtk-3-dev libglib2.0-dev desktop-file-utils \
  fonts-noto-cjk libgdk-pixbuf2.0-bin librsvg2-common icoutils

git clone https://github.com/RippyKuang/Paste.git
cd Paste
```

安装 [Flutter SDK](https://docs.flutter.dev/install) 和 [Rustup](https://rustup.rs/)，将 `flutter`、`cargo`、`rustup` 加入 `PATH`。发布构建使用 Flutter 3.50.3（Dart 3.14.3）和 Rust 1.100.1。Flutter 自带 Dart，应用内置 Typst 和英汉词典。

```bash
flutter --version
flutter config --enable-linux-desktop
flutter doctor -v
rustup toolchain install 1.100.1 --profile minimal
rustup override set 1.100.1
(cd app && flutter pub get --enforce-lockfile)
```

### Android 工具链

构建 Android 版还需要 JDK 21、[Android SDK 及命令行工具](https://developer.android.com/studio)。以下命令假设 SDK 位于 `$HOME/Android/Sdk`。如使用其他路径，请修改 `ANDROID_HOME`。

```bash
sudo apt install -y openjdk-21-jdk
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"
flutter doctor --android-licenses
rustup target add aarch64-linux-android
flutter doctor -v
```

## 编译与运行

### Linux

```bash
# 编译 Rust 核心并启动 Flutter 调试版
./scripts/run_linux.sh
```

构建可直接运行的发布目录时，先构建 Rust 动态库，Linux 的 CMake 配置会将它复制到应用包内。

```bash
cargo build --manifest-path rust/Cargo.toml --locked --release -p paste_ffi
(cd app && flutter build linux --release)
./app/build/linux/x64/release/bundle/paste_app
```

运行 `./scripts/run_linux.sh --install-launcher` 可构建发布版并添加到当前用户的应用菜单。启动器指向本仓库中的构建目录，移动目录或清理构建文件后需要重新生成。

### Windows x64

在 Windows x64 上安装 Git、[Flutter SDK](https://docs.flutter.dev/install)、[Rust 的 MSVC 工具链](https://rustup.rs/) 和 Visual Studio 的「使用 C++ 的桌面开发」工作负载。获取源码后，在仓库根目录打开 PowerShell。Windows 工程会把 `paste_ffi.dll` 复制到程序目录。

```powershell
flutter doctor -v
flutter config --enable-windows-desktop
cargo build --manifest-path rust/Cargo.toml --locked --release -p paste_ffi
Set-Location app
flutter pub get --enforce-lockfile
flutter build windows --release --no-pub
.\build\windows\x64\runner\Release\paste_app.exe
```

分发时，在仓库根目录用 PowerShell 7 运行 `./scripts/package_windows.ps1`。脚本会检查程序、Rust 动态库、PDF 引擎和资源文件，生成 `dist\Paste-windows-x64.zip`。自动构建和发布步骤见[发布指南](docs/releasing.md)。

### Android

```bash
# 交叉编译 ARM64 核心并构建 APK
./scripts/build_android_apk.sh --rebuild-rust
adb install -r app/build/app/outputs/flutter-apk/app-release.apk
```

安装后在设备上打开 Paste。开发调试时，连接开启 USB 调试的设备，运行 `flutter devices`，再执行 `(cd app && flutter run -d 设备ID)`。首次运行或修改 Rust 后要重新生成对应 ABI 的原生库。使用 x86-64 模拟器时，先执行以下命令。

```bash
rustup target add x86_64-linux-android
./scripts/build_android_rust.sh all
```

本地 APK 默认使用开发机的调试签名。发行签名与版本发布流程见[发布指南](docs/releasing.md)。

## 浏览器插件

Paste Connector 可以从论文详情页、在线 PDF 和普通网页保存题录与来源链接。识别到同站 PDF 时，插件会尝试一并下载，单份上限为 64 MiB。自动分类在本机完成，参考文库中已有的文件夹和相似论文。保存后可改选文件夹或关闭自动分类。

### 安装与配对

从 [Releases](https://github.com/RippyKuang/Paste/releases) 下载对应浏览器的 ZIP，或按下方步骤自行打包。

- **[Chrome](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world)**　解压 `paste-connector-chrome.zip`。打开 `chrome://extensions`，开启「开发者模式」，点击「加载已解压的扩展程序」，选择包含 `manifest.json` 的目录。
- **[Firefox 142+](https://extensionworkshop.com/documentation/develop/temporary-installation-in-firefox/)**　打开 `about:debugging#/runtime/this-firefox`，点击「临时载入附加组件」，选择 `paste-connector-firefox.zip` 或解压后的 `manifest.json`。当前包未签名，重启浏览器后需重新载入。

载入扩展后，按以下步骤完成首次配对。

1. 在同一台电脑上打开 Paste，点「新建 / 导入条目 → 浏览器扩展… → 开启并配对」。如果已开启，点「生成配对码」。
2. 保持配对窗口打开，切到要保存的网页。点浏览器中的 Paste 图标，输入 8 位配对码，选择「配对并导入」。配对码 5 分钟内有效，每个浏览器单独配对。
3. 以后保持 Paste 运行，点扩展图标或按 `Alt+P` 即可导入。附件下载失败时仍会保留题录。配对、重复导入和连接问题见[插件说明](connector/README.md)。

### 插件打包

在 Ubuntu 上准备 [Node.js](https://nodejs.org/) 20 或更高版本，以及以下打包工具。插件无需 `npm install`，可独立构建。

```bash
sudo apt install -y zip libgdk-pixbuf2.0-bin librsvg2-common
node --test connector/test/*.test.js
node connector/build.js
```

输出位于 `app/build/connector/`，包含 `chrome/`、`firefox/` 和两个独立 ZIP。加载解压版前，建议先复制到长期保留的目录，避免 `flutter clean` 清除插件文件。

## 数据与联网行为

- 文库默认保存在系统应用支持目录的 `paste_vault/`。每份 PDF 使用独立的本地目录。打开旧文库时，Paste 会自动整理本地 PDF，云端路径保持不变。迁移前请退出程序并备份整个文库目录。
- 同步只传输文献、回收站和画布仍引用的附件。同步设置显示最近一次成功同步的文件数和文件内容大小，包含目录数据、画布更新和可读镜像，未计入网盘列表查询、协议开销和失败重试。
- 清理前请先更新并同步所有设备。打开同步设置中的「查看并清理云端附件」核对未引用的 PDF 和图片，确认后会再次检查引用。Google Drive 上的文件会移入回收站，本地云盘目录中的文件会移到 `.paste-trash/`。本机缓存保留，旧客户端可能重新上传缓存。
- 自动清理默认关闭。开启后，该设备每天随同步检查一次，从首次发现未引用起保留 30 天。检查期间重新被引用的附件会重新计算保留期。
- 浏览器插件通过本机的 `127.0.0.1:24196` 与已配对的 Paste 通信。关闭连接会撤销所有配对。
- 通过 DOI、arXiv 编号检索元数据会访问 Crossref 或 arXiv。无文本层的扫描件无法直接进行正文搜索或自动目录识别。
- 划词翻译默认优先查询内置英汉词典。在自动模式下，句子及未命中的词会发送给 Google 翻译。可在阅读器「设置 → 划词翻译」中选「仅离线」或关闭。
- 同步可选本地云盘目录或 Google Drive。使用 Google Drive 时，在自己的 Google Cloud 项目中启用 Drive API，创建桌面应用 OAuth 客户端，再在 Paste 同步设置中填写客户端信息并完成浏览器授权。请勿提交客户端密钥、令牌或文库文件。

## 开发与测试

Flutter 界面位于 [app/](app/)，通过 Dart FFI 调用 [Rust 工作区](rust/)。[connector/](connector/) 存放扩展源码。更多背景见[架构设计](docs/architecture.md)。

```bash
cargo test --manifest-path rust/Cargo.toml --workspace --locked
cargo build --manifest-path rust/Cargo.toml --release --locked -p paste_ffi
(cd app && flutter analyze && flutter test)
node --test connector/test/*.test.js
```

Flutter 集成测试在 Windows 上加载 `paste_ffi.dll`，在 Linux 上加载 `libpaste_ffi.so`。如使用自定义构建目录，可以将 `PASTE_FFI_LIB` 设置为动态库的绝对路径。提交 [Issue](https://github.com/RippyKuang/Paste/issues) 时请附系统、版本、复现步骤和脱敏后的日志。提交改动时请一并提供相关测试。

## 许可证与致谢

Copyright © 2026 Paste contributors

Paste 的原创代码（包括 Flutter 应用、Rust 核心和 Chrome / Firefox 扩展）采用 [GNU 通用公共许可证第 3 版](LICENSE)（[GPL-3.0-only](https://spdx.org/licenses/GPL-3.0-only.html)，仅第 3 版）。

你可以使用、研究、修改和分发 Paste。向他人分发修改版时，须继续按 GPLv3 授权。分发二进制版本时，须按许可证第 6 条向接收者提供对应源码。在适用法律允许的范围内，软件按原样提供，不附带任何担保。

可在文库的「新建 / 导入条目」菜单（手机上为「添加或导入文献」）中打开「开源许可」。第三方代码、字体和数据保留各自的许可证。

- 离线词典来自 [ECDICT](https://github.com/skywind3000/ECDICT)，采用 [MIT 许可证](app/assets/dictionary/LICENSE)。可用 [build_dictionary.py](scripts/build_dictionary.py) 重建。
- Typst 内嵌字体及资源的授权信息见 `typst-assets` 的 [LICENSE](app/assets/licenses/typst-assets/LICENSE) 和 [NOTICE](app/assets/licenses/typst-assets/NOTICE)。
