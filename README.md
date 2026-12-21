# main-app

DoBuilder 主终端仓库（公开）：Flutter 桌面端 + 鸿蒙主终端 + 20 个共享纯 Dart 包。

```
main-app/
├─ core/                # 共享包（原 packages/，直接平铺）
│  ├─ app_kit/          # 共享 Flutter 层
│  ├─ agent_protocol/ chat_core/ app_core/ runtime_core/ ...
│  └─ plugin_ui_runtime/ plugin_core/ ...
├─ desktop/             # Flutter 项目根（pubspec.yaml 在这里）
├─ mobile/              # 鸿蒙 ArkTS 工程（原 harmony_primary/）
└─ .github/workflows/   # CI（quality / packages / app_kit / shellcheck）
```

## 常用命令

```powershell
cd desktop
flutter pub get
flutter analyze
flutter test
flutter build windows --release

# 桌面端全量门禁（含各 core 包）
powershell -NoProfile -File tool/check.ps1
```

```bash
# 鸿蒙端
cd mobile && devecocli build
```

## 依赖关系

- `desktop/pubspec.yaml` 通过 `path: ../core/<pkg>` 引用共享包；`core` 内部包之间仍是 `path: ../<pkg>`，迁移后无需改动。
- 无头 worker 与部分工具脚本各自 vendor 了 `core` 的副本（`../lg-agent-worker/packages`），改共享契约要两边同步；`plugin_ui_runtime` 的权威源在 `../weex-lite`，本仓 `core/plugin_ui_runtime` 是公开可构建的副本。
