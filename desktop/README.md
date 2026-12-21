# DoBuilder

面向 Windows / macOS 桌面的本地优先工作台：日记、工程文件、Git 状态与备份集中在一个应用内。

## 开发

Windows：

```powershell
flutter pub get
flutter run -d windows
```

## macOS

工程位于 `macos/`，要求 macOS 12+、Xcode（含命令行工具）与 CocoaPods。Mac 日常只需要分身端；主力端仍在 Windows。

```bash
flutter pub get
flutter run -d macos -t lib/main_agent.dart --dart-define=DOBUILDER_ARTIFACT=satellite
```

一键构建分身端（默认 release，自动定位 Flutter 与 CocoaPods，并绕开 Ruby 2.6 的 pod 启动问题，不需要配 PATH）：

```bash
bash scripts/build_macos.sh           # release → dist/macos/release/DoBuilder Agent.app
bash scripts/build_macos.sh --debug   # 快速迭代 → dist/macos/debug/
bash scripts/build_macos.sh --install # 构建后装到 /Applications，旧版留 *.app.bak，并打开分身
```

构建前如果检测到分身正在运行，脚本会先优雅退出它，避免替换 `dist/` 下同一路径时碰到运行中的 bundle；构建完成后默认从**新产物**自动重启。加 `--no-restart` 可只退出不重启；`--install` 模式下由安装后的打开动作完成重启（配合 `--no-open` 则不启动）。

产物会改成独立 bundle id `com.dobuilder.agent`、显示名「DoBuilder Agent」、隐藏 Dock 图标，可以和主力端同机运行。钥匙串服务名是硬编码的，改 bundle id 不会丢凭据。

如需在 Mac 上临时装主力端（非日常路径），旧脚本仍可用：

```bash
bash scripts/install_macos.sh
```

首次构建会联网下载 SQLCipher（pubspec 的 hooks 配置）与 libmpv 预编译框架，网络受限时先配好代理。应用为 ad-hoc 签名，本机使用无需开发者账号；拷到其他 Mac 首次打开若被 Gatekeeper 拦，执行 `xattr -dr com.apple.quarantine "/Applications/DoBuilder Agent.app"`。

## 质量门禁

```powershell
.\tool\check.ps1
```

等价于：

```powershell
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
```

macOS 上没有 PowerShell，直接跑上面三条等价命令。CI 在 `.github/workflows/ci.yaml` 中执行同一组检查（仅 Windows runner）。

## 文档

- [架构与分层](doc/architecture.md)
- [工程模块（源码版本管理 → 构建 → 发布 → 部署验证）](doc/engineering-module.md)
