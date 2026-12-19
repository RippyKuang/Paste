<p align="center">
  <img src="app/branding/paste_icon.svg" width="88" alt="Paste 图标">
</p>

# Paste

**把论文、手写批注和公式笔记放在同一张画布上。** Paste 是一款本地优先的文献管理与 PDF 阅读工具。你可以在电脑上整理文献，用 Android 平板在论文旁推导公式，再把批注和补充页一起导出成 PDF。无需注册账号即可使用本地文库。

[下载应用和插件](https://github.com/RippyKuang/Paste/releases) · [Windows 安装与升级](#windows-安装与升级) · [环境配置](#环境配置) · [编译与运行](#编译与运行) · [浏览器插件](#浏览器插件) · [反馈问题](https://github.com/RippyKuang/Paste/issues)

## 功能

| 使用场景 | Paste 可以做什么 |
| --- | --- |
| 收集论文 | 导入本地 PDF、BibTeX 和 Zotero 文库，通过 DOI 或 arXiv 编号补全题录，也可以从 Chrome 或 Firefox 一键保存网页和论文。 |
| 整理文库 | 使用多级彩色文件夹、标签和阅读状态管理文献。支持批量操作、最近阅读、回收站、全文检索和整库 BibTeX 导出。 |
| 追踪引用 | 在正文中预览参考文献、图表和编号公式，点击跳转或打开网页链接。在「相关」面板查看引用和被引关系，搜索并手动关联文献。 |
| 文献关系图谱 | 以选中的论文为起点，沿引用、被引和手动关联逐层展开，显示所有连通文献的标题和关系。支持拖动节点、平移和缩放。 |
| 阅读 PDF | 搜索正文、双击选词、高亮、添加批注和划词翻译。侧栏提供缩略图和可检索的文档目录，无书签时会尝试从文本和版式识别标题。阅读器优先渲染可见页，沿滚动方向预加载相邻页，回翻时复用最近阅读的页面。 |
| 写笔记 | 在 PDF 周围留出书写空间，或新建无 PDF 的独立笔记。支持压感手写、套索、图形、贴图，以及在文本框中直接编辑和预览 Markdown、Typst。 |
| 编排与导出 | 插入空白页或外部 PDF，拖动排序，复制、剪切、删除、导出选中页。导出保留笔迹、高亮、图片和排版后的笔记，原始 PDF 保持不变。 |
| 跨设备阅读 | 可选 Google Drive 或本地同步目录，按设备选择离线缓存策略。 |

![Paste 阅读器，左侧为文档目录，右侧为带有公式笔记的论文画布](docs/images/reader.png)

**第一次使用**　在文库打开「新建 / 导入条目」，选择「导入本地 PDF 文件…」或「新建独立笔记」。手机上用 `+` 打开菜单。在搜索栏输入 `未读/精读中 SLAM`，可以查找两种状态下匹配 SLAM 的条目。

- 在电脑上用 `Ctrl` 加单击多选文献。阅读时按 `S` 选取正文，`P` 写字，`L` 套索，`E` 擦除，`T` 插入笔记，`V` 平移和选择。`Ctrl+F` 搜索正文，`Ctrl+Z` 撤销，`Ctrl+Shift+Z` 重做。
- Windows 上按住 `Ctrl` 滚动鼠标滚轮，可围绕指针平滑缩放。支持触控板双指平移和捏合缩放。连续操作时优先显示预览，停下后恢复清晰页面。切换标签页会释放后台阅读器的页面缓存。
- 在 `V` 或 `S` 模式下，鼠标悬停在引用或链接上查看预览，单击跳转。Android 上用手指长按预览、轻点跳转。文内跳转后可点左下角按钮或按 `Esc` 返回。没有内置链接的 PDF 会尝试根据正文编号或作者和年份匹配文末条目，依赖可提取的文字。
- 悬停或长按 `Fig. 2`、`Table I`、`Eq. (3)` 等引用可查看原页截图。图表和公式的识别依赖可提取的编号和版面信息，纯扫描页或特殊排版可能无法准确预览。
- 在右侧条目详情栏中，「相关」列出直接关系，「关系图谱」显示当前文献所在的完整关系网。向左拖动分隔线可加宽详情栏。手机上点条目的 `…` 即可选择对应视图。首次分析会读取本地 PDF，未下载的正文可能缺少引用关系。
- 蓝色实线箭头从引用方指向被引用的文献。两篇文献互相引用时，连线两端都有箭头。绿色虚线表示手动关联。
- 悬停节点可高亮相连的线，单击展开完整标题，点空白处收起，双击打开文献。拖动节点调整位置，拖动空白平移，用滚轮或双指缩放。点击「适配图谱」让所有节点回到视野内。
- 左下角默认只显示在库文献和笔记用到的标签。点筛选框旁的眼睛图标可查看未使用的标签，在电脑上右键、Android 上长按即可删除。删除标签会保留文献和笔记。
- 在 Android 上长按条目进入多选，长按文件夹打开操作菜单。手写笔和单指可以使用不同工具，在「更多操作 → 设置 → 单指功能」中切换，双指平移和缩放。
- 右键论文，选择「打开文件目录」即可定位本地 PDF。Android 上可长按一篇论文，在「…」中选择同一操作。每份 PDF 有独立的本地目录，首次打开旧文库时会自动整理，云端目录保持不变。
- 点击阅读器左上角的侧栏按钮可切换「文档目录」和「页面」。「页面」右上角的 `+` 用于插入外部 PDF，末页的 `›＋` 新建空白页。通过「更多操作 → 导出 PDF」保存批注副本。

## 下载安装

从 [GitHub Releases](https://github.com/RippyKuang/Paste/releases) 下载对应文件。直接使用发行包无需安装 Flutter、Rust 或 Node.js。

| 文件 | 使用方式 |
| --- | --- |
| `Paste-windows-x64.zip` | Windows x64 版本，从 v1.1.0 起提供。完整解压后运行 `Paste\paste_app.exe`。 |
| `Paste-linux-x64.tar.gz` | 在 Linux x86-64 上解压后执行 `./Paste/paste_app`。请保留同目录下的 `lib/`、`data/` 和 `share/`。 |
| `Paste-android-arm64*.apk` | 适用于 Android 8.0 及以上的 ARM64 设备。`-test.apk` 使用临时测试签名，跨版本可能无法覆盖安装。切换签名前请先备份文库。 |
| `paste-connector-chrome.zip`、`paste-connector-firefox.zip` | 按下方[浏览器插件](#浏览器插件)说明载入，并与同一台电脑上的 Paste 配对。 |
| `SHA256SUMS` | 在下载目录运行 `sha256sum --ignore-missing -c SHA256SUMS`，核对已下载文件。 |

Linux 发行包在 Ubuntu 24.04 构建，运行需要 GTK 3。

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

以下步骤在 Ubuntu 24.04 x86-64 上验证。除非另有说明，命令从仓库根目录执行。

### 基础工具

```bash
sudo apt update
sudo apt install -y git curl unzip xz-utils zip build-essential clang cmake \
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
(cd app && flutter pub get)
```

仅构建浏览器插件时，安装 [Node.js](https://nodejs.org/) 20 或更高版本、`zip`、`libgdk-pixbuf2.0-bin` 和 `librsvg2-common` 即可，然后跳到[插件打包](#插件打包)。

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

在 Windows x64 上安装 Flutter、Rust 的 MSVC 工具链，以及 Visual Studio 的「使用 C++ 的桌面开发」工作负载。在仓库根目录打开 PowerShell，先编译 Rust 核心。Windows 工程会把 `paste_ffi.dll` 复制到程序目录。

```powershell
flutter doctor -v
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

Paste Connector 支持桌面 Chrome 和 Firefox。导入时会读取当前页面的题录，尝试附加同站 PDF，并根据已有文件夹、主题和已归档文献在本机推荐分类。可以改选分类或关闭自动分类。

### 插件打包

已下载插件 ZIP 的用户可以直接进行安装。从源码打包时无需 `npm install`。

```bash
node --test connector/test/*.test.js
node connector/build.js
```

输出位于 `app/build/connector/`，包含 `chrome/`、`firefox/` 和两个独立 ZIP。建议将插件放到构建目录外长期保留，避免 `flutter clean` 清除已载入的文件。

### 安装与配对

1. **Chrome**　解压 Chrome 包，打开 `chrome://extensions`，开启「开发者模式」，点「加载已解压的扩展程序」，选择含 `manifest.json` 的目录。
2. **Firefox 142+**　打开 `about:debugging#/runtime/this-firefox`，选择「临时载入附加组件」，打开 Firefox 包或解压后的 `manifest.json`。当前包未签名，重启浏览器后需重新载入。
3. **连接 Paste**　在同一台电脑上启动 Paste，打开「新建 / 导入条目 → 浏览器扩展… → 开启并配对」。保持窗口打开，点击浏览器中的 Paste 图标，输入 8 位配对码，选择「配对并导入」。配对码 5 分钟内有效，每个浏览器单独配对。
4. **保存文献**　打开论文详情页或在线 PDF，点击图标或按 `Alt+P`。扩展通过 `127.0.0.1:24196` 连接桌面程序。附件下载失败时仍可保留题录，详情见[插件说明](connector/README.md)。

## 数据与联网行为

- 文库默认保存在系统应用支持目录的 `paste_vault/`。迁移前请退出程序并备份整个目录，保留原始 PDF、批注和附件。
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

仓库目前尚未指定 Paste 项目的许可证。随应用分发的离线词典来自 [ECDICT](https://github.com/skywind3000/ECDICT)，其 [MIT 许可](app/assets/dictionary/LICENSE) 适用于该词典。重建词典的方法见 [build_dictionary.py](scripts/build_dictionary.py)。
