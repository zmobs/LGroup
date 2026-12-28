# LGroup

LGroup 主终端仓库（公开）：Flutter 桌面端 + 鸿蒙主终端 + 21 个共享纯 Dart 包；插件执行内核在私有仓 `lg-plugin-engine`（本地并列检出）。

```
LGroup/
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

分身 worker（源码在私有仓）由本仓 CI 构建，三平台产物走公开仓的免费额度：
工作流 `.github/workflows/build-satellite.yml`，配置与用法见
[`desktop/doc/satellite-ci.md`](desktop/doc/satellite-ci.md)。

## 依赖关系

- `desktop/pubspec.yaml` 通过 `path: ../core/<pkg>` 引用共享包；`core` 内部包之间仍是 `path: ../<pkg>`，迁移后无需改动。
- 无头 worker 与部分工具脚本各自 vendor 了 `core` 的副本（`../lg-agent-worker/packages`），改共享契约要两边同步；`plugin_ui_runtime` 与 `plugin-template` 的唯一源就在本仓。
- 插件执行引擎在私有仓 `../lg-plugin-engine/packages/plugin_engine`，`desktop` 与 `core/app_kit` 通过相对路径依赖它；CI 通过 `DOBUILDER_ENGINE_REPO` + `DOBUILDER_ENGINE_TOKEN` 检出并链接到工作区父目录的 `lg-plugin-engine`。
- 公开契约留在本仓：`core/plugin_core`、`core/plugin_ui_runtime`、`core/plugin_publish_core`、`core/platform_core` 与 `desktop/plugin-template`。

## 许可证

- 代码：[Apache License 2.0](LICENSE)，版权声明见 [NOTICE](NOTICE)。
- 商标：Apache-2.0 不授予商标权，`LGroup` / `DoBuilder` 名称与图标的使用规则见 [TRADEMARK.md](TRADEMARK.md)。
- 贡献：除非另有书面约定，提交的 PR 按 Apache-2.0 第 5 条视为以同一许可提交。
