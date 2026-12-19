# 发布 Paste

[Release 工作流](../.github/workflows/release.yml) 为 Windows x64、Linux x64、Android ARM64、Chrome 和 Firefox 构建发行包。普通分支推送不会发布。版本号以 [app/pubspec.yaml](../app/pubspec.yaml) 为准，例如 `1.1.0+3` 对应 `v1.1.0`，加号后的数字是 Android 构建号。

## 先试跑构建

也可以通过 SSH 推送到专用构建分支，例如 `git push origin HEAD:refs/heads/build/check-$(git rev-parse --short HEAD)`。该分支只运行测试和打包，Android 使用测试签名。推送 `main` 不会自动发布。

在 [Actions → Release](https://github.com/RippyKuang/Paste/actions/workflows/release.yml) 选择 **Run workflow** 和待验证分支。手动运行会执行测试，生成可下载的工作流产物。Android 使用测试签名，流程会跳过正式签名和创建 Release。开发机上的验证命令见 [开发与测试](../README.md#开发与测试)。

## 验证 Windows x64

Windows 任务在 `windows-2025` 上编译 MSVC 版 Rust 库和 Flutter 应用，使用程序目录中的 `paste_ffi.dll` 运行测试，再由 [package_windows.ps1](../scripts/package_windows.ps1) 生成 `Paste-windows-x64.zip`。脚本会拒绝缺失或空的必需文件，以及与 Rust 构建结果不同的 DLL。Windows 包目前未做代码签名。

手动试跑时下载 `windows` 产物，解开外层工作流归档后，再解压内部的 `Paste-windows-x64.zip`。检查 `Paste\paste_app.exe` 能否启动、导入并重新打开中文文件名的 PDF、显示关系图谱，以及在切换阅读标签后恢复页面清晰度。正式发布页直接提供内层 ZIP。

## 配置 Android 签名

跨版本更新需要保管好同一份签名密钥。请按 [Flutter 的 Android 签名指南](https://docs.flutter.dev/deployment/android#sign-the-app) 准备密钥库，离线备份密钥库和密码。在仓库的 **Settings → Secrets and variables → Actions** 添加以下四项仓库机密。

| 名称 | 值 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 密钥库文件的 Base64 文本，在 Linux 上可用 `base64 -w 0 < upload-keystore.jks` 生成。 |
| `ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `ANDROID_STORE_PASSWORD` | 密钥库密码 |
| `ANDROID_KEY_PASSWORD` | 签名密钥密码 |

只有推送版本标签时的 Android 签名步骤会使用这些值。四项均留空时，发布 `Paste-android-arm64-test.apk`，并在发布页标明测试签名。配置不完整、签名失败或验证失败都会阻止发布。完整配置会生成 `Paste-android-arm64.apk`。请勿将密钥库、密码或 Base64 内容提交到仓库。

## 发布新版本

1. 更新 `app/pubspec.yaml` 中的版本与构建号。若扩展有变化，同步更新 `connector/src/manifest.json` 里的扩展版本。
2. 在 `docs/releases/vX.Y.Z.md` 记录本次改动、已知限制和升级注意事项，参见 [v1.0.0](releases/v1.0.0.md)。提交改动并合入 `main`。
3. 在确认过的 `main` 提交上创建并推送一个新标签。

```bash
git switch main
git pull --ff-only
version=$(awk '/^version: / { print $2 }' app/pubspec.yaml)
tag="v${version%+*}"
git tag -a "$tag" -m "Paste $tag"
git push origin "refs/tags/$tag"
```

4. 在 [Actions](https://github.com/RippyKuang/Paste/actions) 检查标签版本校验、插件测试、Rust 测试、Flutter 分析和测试、三端打包结果。全部通过后，发布任务用工作流自带的 `GITHUB_TOKEN` 和 [GitHub CLI](https://cli.github.com/manual/gh_release_create) 创建 Release。只有该任务取得 `contents: write` 权限。
5. 打开 [Releases](https://github.com/RippyKuang/Paste/releases)，下载五个发行包、`Paste-source.tar.gz`、`LICENSE` 和 `SHA256SUMS`，在同一目录中运行 `sha256sum --check SHA256SUMS`。确认发布说明中的许可证和源码链接可用。Firefox 包供临时安装，发布到浏览器商店需另行提交审核。

Android 任务会缓存 Gradle 依赖。若 Gradle 下载依赖时收到 HTTP 429，工作流会等待两分钟，再用已编译的 Rust 库重试一次 APK 构建。若仍被限流，请稍后在 Actions 中只重跑失败任务。需要改动源码时应使用新版本和新标签，保留已发布标签的指向。

## 许可证与源码

工作流用 `git archive` 从构建所用的提交生成 `Paste-source.tar.gz`，其中包含项目源码、依赖锁文件和构建脚本。Windows、Linux 和浏览器插件包在根目录附带 [LICENSE](../LICENSE)。Flutter 从 [app/LICENSE](../app/LICENSE) 收集应用许可证，构建前会校验两份文件完全一致。Android、Windows 和 Linux 用户可以从文库菜单打开「开源许可」。

更新 `typst-assets` 时，请对照 `rust/Cargo.lock` 中的版本，同步该 crate 的 `LICENSE` 和 `NOTICE` 到 [app/assets/licenses/typst-assets](../app/assets/licenses/typst-assets/)。
