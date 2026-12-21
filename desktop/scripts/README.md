# desktop/scripts

构建、打包、安装入口。质量门禁与代码生成在 `../tool/`，不要混。

| 脚本 | 平台 | 产物 | 用途 |
| --- | --- | --- | --- |
| `build_release.bat` | Windows | `dist/DoBuilder-release/` + `.zip` | 正式发布包（含 config，保留 user data） |
| `build_debug.bat` | Windows | `build/windows/x64/runner/Debug` | 调试构建 |
| `build_windows.ps1` | Windows | `build/windows/x64/runner/Release` | 构建 + 可选打包 worker |
| `package_worker_windows.ps1` | Windows | `<Release>/worker/windows/` | 按 `worker_release.json` 复制并校验 worker |
| `worker_release.json` | — | — | worker 的 repo / commit / 协议 / 文件锁 |
| `build_macos.sh` | macOS | `dist/macos/{release,debug}/DoBuilder Agent.app` | 分身 UI 主入口（含按 SHA 复用产物） |
| `build_macos_bundle.sh` | macOS | 同上 | 纯出包（CI 直接调用，不做安装/重启） |
| `macos_release.sh` | macOS | GitHub Release asset | 产物按 SHA 上传 / 拉取 |
| `install_macos.sh` | macOS | `/Applications` | 安装分身 |
| `install_power_helper_macos.sh` | macOS | `/Library/...` + sudoers | 系统电源 helper |
| `build_remind_cli.ps1` / `.sh` | Win / Unix | `dist/remind/` | remind CLI |
| `build_version_cli.ps1` / `.sh` | Win / Unix | `dist/version/` | dobuilder-version CLI |
| `build_vault_cli.ps1` | Windows | `dist/vault/` | vault CLI |
| `build_plugin_cli.ps1` | Windows | `dist/pluginctl/` | pluginctl（插件发布） |
| `publish_official_plugins.ps1` | Windows | 官方插件包 | 构建 CLI 并发布官方插件 |
| `upload_artifact.sh` | Unix | 自建产物服务器 | CI 上传产物 |
| `generate_build_info.ps1` | 任意 | `core/app_kit/lib/core/build_info.g.dart` | 从 pubspec 生成版本常量 |

## 约定

- 所有脚本都以 `desktop/` 为仓库根定位（`$PSScriptRoot/..`、`%~dp0..`），移动目录时不要改层级。
- 新增入口按 `<动作>-<平台>.<扩展名>` 命名；同一动作的 Windows / Unix 版本保持同名同目录，便于对照。
- Windows 的 `.ps1` 必须是 **UTF-8 with BOM**，否则 Windows PowerShell 5.1 会按 GBK 解码中文，可能把反斜杠当转义符导致解析失败。
- 构建前若仓库搬过目录，`scripts/` 里的入口会自动清理失效的 CMake 缓存（`build/windows/x64`）。
