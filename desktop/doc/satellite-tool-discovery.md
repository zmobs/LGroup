# 分身本机 CLI 工具发现与 rsync 受管应用

> 状态：现行（2026-12-31）。
> 相关：[satellite-app-report-v2-plan.md](./satellite-app-report-v2-plan.md)、[host-component-adr.md](./host-component-adr.md)、[apps-capability-plan.md](./apps-capability-plan.md)。

## 1. 定位

- **发现 ≠ 可调用**：分身按候选清单扫描本机 PATH，上报「装了哪些 CLI、版本是多少」，只用于展示与后续规划参考；不会自动生成可调用动作，也不让模型传任意命令行。
- **受管工具** = 应用定义（`config/apps/*.json`）+ 代码侧 `AppRuntimeContract` 动作；`rsync` 是第一个受管 CLI 应用。
- 发现结果不含绝对路径（设备状态会广播到房间）；精确位置需要时走 `app.status` 单查。

## 2. 冻结协议

`device_state` 帧（worker → 服务端）在 `apps` 之外增加 `tools`；服务端落 `device_bots.tools_json`，随 `device_status` 下发同名 `tools`：

```json
{
  "scannedAt": 1798776329000,
  "tools": [
    { "name": "rsync", "version": "3.2.7", "appId": "rsync" }
  ]
}
```

- `name`：候选表内的规范小写 id（`^[a-z0-9][a-z0-9._+-]{0,31}$`）；`version`：首行截断 ≤48 字符，可为空；`appId`：可选，仅当该工具已对应受管应用时填写。
- 服务端清洗：去掉其它字段，按 `name` 去重排序，最多 64 条；空/非法快照保留上次值；乱序 `seq` 丢弃。
- 主终端模型：`ChatDiscoveredTool` / `ChatDeviceStatus.tools`（`core/chat_core/lib/src/chat_models.dart`）。

## 3. 发现实现

- 候选清单与探测：`core/app_core/lib/src/tool_discovery.dart`（`kToolDiscoveryCandidates`、`discoverTools`、`ToolDiscoveryReport`）。v1 候选：`rsync, 7z, tar, unzip, zip, curl, wget, jq, sqlite3, ssh, scp, git, node, npm, python3, docker, ffmpeg, make, gcc, rg`。
- 只扫 `PATH` 中的候选名，不递归磁盘；命中后跑固定版本参数（单次 1.5s 超时，异常/超时版本留空）。
- 分身能力：`device.tools.discover`（只读，`windows/macos/linux`），返回 `{ok, scannedAt, tools}`；扫描后写 `<实例目录>/tools/discovered.json` 并触发一次 `device_state` 上报。暴露面由 worker 能力投影提供（cli + remote）。
- 触发：主终端分身详情「本机工具」区块的「扫描本机工具」按钮；也可由机器人/任务/CLI 直接调用该能力。
- 缓存快照随定时/状态上报发送，未扫描时不上报 `tools` 字段。

## 4. rsync 受管应用

- 定义：`desktop/config/apps/rsync.json`（`surfaces:["cli"]`、`launchable:false`、`managedInstall:false`、`capabilityPack:"rsync"`，不托管安装包；Windows 需自行安装 cwRsync/MSYS2）。
- 受控动作（`core/app_core/lib/src/app_runtime_contract.dart`）：
  - `rsync.version`：只读，`rsync --version`。
  - `rsync.sync`：写操作（需确认）；参数 `source` / `destination`（必填，本机绝对路径 pattern）、`delete` / `dryRun`（boolean → 固定 `--delete` / `--dry-run`），固定 `-a --itemize-changes`；不接受 `host:path`、`-e` 或任意开关。
- 发现结果里 `appId=rsync` 时 UI 标「受管应用」，点击调用仍需走 `app.invoke` 的参数 Schema 与写确认。
- 许可证：GPL-3.0-or-later；首版只支持本机目录同步。

## 5. 回滚

删除发现模型/服务/能力与 UI 区块，移除 `rsync.json` 与契约条目并重跑快照同步即可；服务端 `tools_json` 为新增列，回退代码后保留无副作用。
