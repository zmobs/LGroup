# lgroup_hub_core

LGroup 主终端中心化（Primary Hub）的纯 Dart 内核：协议契约、本地 SQLite 存储与迁移、幂等命令、
Hub daemon 骨架（单实例锁、回环控制端点、日志轮转）与 Fake Hub / Fake Peer 测试夹具。

设计真源：[`desktop/doc/primary-hub-design.md`](../../desktop/doc/primary-hub-design.md)。

- 不依赖 Flutter、不读主力端数据层；`test/no_flutter_import_test.dart` 守护。
- 协议帧（`hub_hello` / `hub_auth` / `relay_envelope` / `blob_*` / `backup_*`）在
  `core/chat_core/lib/src/hub_protocol.dart`，本包直接复用。
- 数据目录 `<数据目录>/hub/`：`hub.db`、`attachments/`、`logs/hub.log`、`hub.lock`、
  `hub.endpoint.json`（回环控制端点 + 每次启动随机 token）、`hub.port`。
- daemon 入口：`bin/lgroup_hub.dart`（`serve` / `status` / `invoke` / `shutdown` / `host export|import|verify|handoff|handoff-cancel`）。
- Host 迁移/交接：`lib/src/host/hub_host_migration.dart`（离线加密迁移包 `LGHUBMIG1`；`hub.host.*` 控制命令；旧机只读交接 `handoff_state=readonly`）。
- 服务安装脚本：`deploy/windows/{install,uninstall}.ps1`、`deploy/macos/{install,uninstall}.sh`、
  `deploy/linux/{install,uninstall}.sh`，约定与 `lg-agent-worker/agent/deploy/` 对齐。
- 构建 daemon 产物：在 `desktop/` 下运行 `scripts/build_hub_cli.ps1`（或 `.sh`）。`sqlite3`
  3.x 带 build hook，`dart compile exe` 不支持，必须用 `dart build cli` 产出 `bin/` + `lib/`
  布局（`lgroup-hub` 按相对路径加载 `../lib` 下的 sqlite 动态库），详见 `deploy/README.md`。

## 门禁

```
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
```
