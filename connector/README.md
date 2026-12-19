# Paste Connector

在桌面版 Chrome 或 Firefox 打开论文详情页、在线 PDF 或普通网页，点击工具栏中的 Paste 图标即可导入当前文库。首次使用需要配对。请在同一台电脑上运行带有「浏览器扩展」入口的新版 Paste。

## 安装

构建好的扩展位于 `app/build/connector/`。建议将压缩包解压到长期保留的目录，避免清理 Flutter 构建目录后丢失扩展文件。

- **Chrome**　解压 `paste-connector-chrome.zip`。打开 `chrome://extensions`，开启「开发者模式」，点「加载已解压的扩展程序」，选择包含 `manifest.json` 的文件夹。可以从扩展菜单将 Paste 固定到工具栏。[Chrome 安装说明](https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world)
- **Firefox 142 及以上**　打开 `about:debugging#/runtime/this-firefox`，选择「临时载入附加组件」，选择 `paste-connector-firefox.zip` 或解压后的 `manifest.json`。当前包尚未签名，浏览器重启后需要重新载入。[Firefox 临时安装说明](https://extensionworkshop.com/documentation/develop/temporary-installation-in-firefox/)

## 首次配对

1. 在 Paste 文库顶部点「新建 / 导入条目」图标，选择「浏览器扩展…」。
2. 点击「开启并配对」。如果连接已开启，点「生成配对码」。保持配对窗口打开。
3. 切换到要保存的网页，点 Paste 扩展图标，输入 8 位数字，点「配对并导入」。配对码 5 分钟内有效，使用一次、输错 5 次或关闭配对窗口都会失效。
4. 后续直接点图标或按 `Alt+P` 即可保存。另一款浏览器需要单独生成配对码。

## 导入和分类

- 支持出版商常用的 citation、Dublin Core、JSON-LD 和 Open Graph 元数据，也识别 arXiv、OpenReview 链接。可提取标题、作者、年份、出处、摘要、DOI 和 arXiv 编号。普通网页保存可识别的题录与来源链接。可在 Paste 右侧信息栏的「来源」打开或复制原文地址。
- 识别到同站 PDF 时，会尝试一并保存，单份上限 64 MiB。Firefox 内置 PDF 阅读器可能会要求授权当前站点，可选择「只存题录」。跨站附件、需要登录、重定向或下载失败时会保留题录，建议直接打开最终的 PDF 地址再导入。仅支持 HTTP 和 HTTPS，本地文件请用 Paste 的「导入本地 PDF 文件…」。
- 通过文件指纹、DOI、arXiv 编号、来源地址等识别重复论文。重复导入可补全缺失的字段和附件，保留已有标题、阅读状态和分类。已删除的论文需要先在回收站还原。
- 自动分类在本机完成，参考标题、关键词、摘要、文件夹名、中英文主题词和已归档的相似论文。没有分类时，识别到明确主题会建立「网页导入 / 主题」文件夹。已有自定义目录时优先沿用，匹配不明确时留在「未分类」。
- 点扩展弹窗中的分类可以搜索、改选或取消本次归类。改选只替换本次添加的分类。底部开关控制后续导入，首次配对前也可关闭。

直接导入 arXiv PDF 时，题录检索和文件下载会同时进行。题录先返回时，文库会先显示条目，附件完成后补到同一条。下载失败时可重新点击扩展。旧条目可以在 Paste 的信息栏或右键菜单中选择「重新检索元数据」。检索会按编号查询 arXiv 或 Crossref，PDF 文本在本机处理。

## 连接与隐私

桌面端默认关闭连接。开启后只监听本机 `127.0.0.1:24196`。扩展只在你触发导入时读取当前标签页。附件由浏览器读取，再与题录一起传给本机 Paste。分类无需外部 AI 服务。已配置的 Paste 文库同步策略仍然适用于新条目。

配对凭证保存在浏览器本地，桌面端将凭证摘要保存在文库目录外。点击扩展的「解除配对」可断开当前浏览器。在 Paste 中点「关闭连接」会停止服务，并撤销所有配对。连接失败时请确认已开启连接、仅运行一个 Paste 实例，并允许扩展访问本机地址。

## 从源码构建

在仓库根目录使用 Node.js 20 或更高版本运行以下命令。打包需要 `zip` 和 `gdk-pixbuf-thumbnailer`，沿用 Paste 的 SVG 图标。扩展运行不需要 Node.js。

```bash
node --test connector/test/*.test.js
node connector/build.js
```

修改桌面接收端后需重新构建 Rust 核心和 Flutter 应用。Linux 可运行 `./scripts/run_linux.sh`。

## 许可证

Paste Connector 采用 [GPL-3.0-only](../LICENSE)。Chrome 和 Firefox 扩展包的根目录均附有 `LICENSE`。
