# Hub daemon 部署脚本

与 `lg-agent-worker/agent/deploy/` 同一套生命周期约定：脚本安装、登录自启、守护重启、
卸载/升级脚本；桌面 UI 只是客户端，关闭或重启不影响 Hub daemon。

## 产物

`sqlite3` 3.x 带 build hook，`dart compile exe` 不支持，必须用：

```bash
# 在 LGroup/desktop 下
bash scripts/build_hub_cli.sh
# 或 Windows
powershell -NoProfile -File scripts/build_hub_cli.ps1
```

产物为 `desktop/dist/hub/`，保持 `bin/` + `lib/` 相对布局（可执行文件按 `../lib` 加载
`sqlite3.dll` / `libsqlite3.*`）：

```
dist/hub/
  bin/lgroup-hub(.exe)
  lib/sqlite3.dll (或平台对应的 libsqlite3.*)
```

## 平台安装/卸载

| 平台 | 自启方式 | 安装 | 卸载 |
| --- | --- | --- | --- |
| Windows | 当前用户登录计划任务 `LGroupHub`（不用 Session 0 服务） | `powershell -NoProfile -File deploy/windows/install.ps1 -Binary ..\..\desktop\dist\hub` | `powershell -NoProfile -File deploy/windows/uninstall.ps1 [-Purge]` |
| macOS | 登录用户 LaunchAgent `com.dobuilder.hub` | `bash deploy/macos/install.sh --binary ../../desktop/dist/hub` | `bash deploy/macos/uninstall.sh [--purge]` |
| Linux | `systemd --user` 单元 `lgroup-hub.service` | `bash deploy/linux/install.sh --binary ../../desktop/dist/hub` | `bash deploy/linux/uninstall.sh [--purge]` |

默认数据目录与桌面主程序一致：Windows `%APPDATA%\DoBuilder\data`、macOS
`~/Library/Application Support/DoBuilder/data`、Linux `~/.do_builder/data`；可用
`--data-dir` / `-DataDir` 覆盖。Hub 自己的数据在 `<数据目录>/hub/`（`hub.db`、`attachments/`、
`logs/hub.log`、`hub.endpoint.json`、`hub.lock`）。

安装脚本会把可选启动参数写入自启单元并原样传给 `lgroup-hub serve`（Linux/macOS 用
kebab-case，Windows 用 PascalCase）：

- `--relay-url` / `--relay-token`（Windows `-RelayUrl` / `-RelayToken`）：云端中继地址（`ws://` / `wss://`）与鉴权 token；
- `--backup-enabled` / `--backup-url` / `--backup-token` / `--backup-interval`（Windows `-BackupEnabled` / `-BackupUrl` / `-BackupToken` / `-BackupInterval`）：可选加密备份；
- `--blob-stage-url` / `--blob-stage-token` / `--blob-stage-threshold`（Windows `-BlobStageUrl` / `-BlobStageToken` / `-BlobStageThreshold`）：R2 临时加密投递；
- `--lan-inbound-port` / `--primary-terminal-id`（Windows `-LanInboundPort` / `-PrimaryTerminalId`）。

未传的选项不写入启动命令；`hub_cli serve` 本身已支持上述全部参数（见 `hub_cli.dart` 用法）。

- `-Purge` / `--purge` 只删除 `<数据目录>/hub/`，不会动桌面主程序的日记/数据库等数据。
- Windows 可用 `-TaskName` / `-InstallDir` / `-StartupDir` / `-NoAutostart` / `-NoStart`
  做隔离测试；`NoAutostart` 时只复制二进制。正常注册登录计划任务；在某些受限机器上
  `Register-ScheduledTask` 被拒绝时自动回退到当前用户启动文件夹快捷方式
  （`<StartupDir>/<TaskName>.lnk`，仍为当前用户登录交互会话启动），卸载时两者都会清理。
- Linux `systemd --user` 需要用户登录会话；无人登录也要常驻时执行
  `loginctl enable-linger <user>`。

## 控制命令

```bash
lgroup-hub status --data-dir <数据目录>
lgroup-hub invoke hub.ping --data-dir <数据目录>
lgroup-hub shutdown --data-dir <数据目录>
```

退出码：`0` 成功；`1` 一般错误；`2` 主终端服务未运行；`3` 已在运行；`64` 用法错误。
