# 分身版本巡检（dobuilder-version）

排查「分身是不是旧构建」时，不要只看它报的语义版本（一直是 `0.1.0`）。分身握手帧
`device.version` 上报的是 `AgentBuildInfo.label`：

```
0.1.0+aef88ee.20261217          # 提交号 + 构建日期（UTC）
0.1.0+aef88ee.20261217-dirty    # 构建时工作区有未提交改动
0.1.0                           # 未注入提交号，版本不可比
```

主终端把这份标签存进服务端 `terminals.version`，再经席位接口投影成 `slots[].version`。
巡检就是拿它与「当前最新产物」的 commit 做比对。

## 数据来源

| 数据 | 接口 | 说明 |
|---|---|---|
| 分身版本 | `GET /api/terminals/slots?room=` | 主终端凭据；读 `slots[].version`（已认领且未停用的席位） |
| 最新产物 | `GET /api/artifacts/latest` | 终端凭据；返回各 `(platform, arch, kind)` 的 `latest.json` |
| 主终端代码（兜底） | `git rev-parse HEAD` | 产物索引为空时用本机当前提交；`--ref-sha` 可显式指定 |

服务端不需要新增接口，也不需要迁移。旧部署没有产物接口时按「无产物」降级；
如果产物索引为空（例如只往 GitHub Release 传产物、没配 R2 分发），CLI 默认退回
「主终端当前提交」并明确标注参考来源。`--no-git` 可关闭这个兜底。

## 判定口径（只比 SHA）

| 结论 | 条件 | 是否算不一致 |
|---|---|---|
| `consistent` | 任一架构的 agent 产物与运行版本 SHA 前 7 位相同 | 否 |
| `mismatch` | 该平台所有架构产物 SHA 一致，但与运行版本不同 | 是 |
| `ambiguous` | 多架构产物 SHA 不同且都不匹配（席位不上报 arch） | 否（提示，不武断判错） |
| `uncomparable` | 设备版本标签没有 `+<sha>`（旧构建） | 否 |
| `unknown` | 设备没上报版本（从未上线 / 老数据） | 否 |
| `noArtifact` | 该平台没有 agent 产物 | 否 |

> 刻意不说「落后」：设备可能跑着比产物更新的本地构建，文案只说「产物是哪个」。

## CLI

构建：

```powershell
powershell -NoProfile -File scripts/build_version_cli.ps1      # dist/version/dobuilder-version.exe
```

```bash
bash scripts/build_version_cli.sh                              # dist/version/dobuilder-version
```

运行（在主终端本机，读它已保存的终端凭据）：

```powershell
dist\version\dobuilder-version.exe check
dist\version\dobuilder-version.exe check --json
dist\version\dobuilder-version.exe check --include-primary
dist\version\dobuilder-version.exe lan
dist\version\dobuilder-version.exe lan --json
```

常用选项：`--json`、`--data-dir DIR`、`--include-primary`、`--ref-sha SHA`、
`--repo DIR`、`--no-git`、`-h/--help`；显式凭据见下一节。

### 凭据优先级

1. 显式参数：`--server-url` / `--terminal-id` / `--token`（必须三项一起给）
2. 环境变量：`DOBUILDER_SERVER_URL` / `DOBUILDER_TERMINAL_ID` /
   `DOBUILDER_TERMINAL_TOKEN` / `DOBUILDER_TERMINAL_ROOM`
3. `<数据目录>/chat/credentials.json`

数据目录：`--data-dir` → `DOBUILDER_DATA_DIR` → `%APPDATA%/LGroup/config.json`
的 `dataDirectory` → `%APPDATA%/LGroup/data`。

- Windows 上 token 以 `dpapi:v1:` 包裹，CLI 用与 `SecretProtector` 完全一致的
  DPAPI entropy / flags 解开，**不会**退回明文。
- macOS 的 token 是 `mek:v1:` + 钥匙串主密钥，纯 Dart CLI 没有 MethodChannel，
  无法解开；CLI 会明确报错并提示改用显式参数/环境变量。
- Linux 上凭据为明文，直接读取。

### 输出与退出码

- 人读：设备 / 平台 / 在线 / 运行版本 / 构建日期 / 参考 / 结论，最后一行汇总；
  参考来源是 git 时会额外打印「参考版本：主终端代码 xxx」。
- `--json`：`{"ok":true,"data":{...}}`；错误为
  `{"ok":false,"code":"...","error":"..."}`，与 `remind` CLI 同构。

| 退出码 | 含义 |
|---|---|
| 0 | 没有明确不一致（含不可比 / 无产物 / 产物不唯一） |
| 1 | 至少一台分身与最新产物明确不一致 |
| 2 | 参数错误 |
| 3 | 本机凭据/数据目录不可用或解不开 |
| 4 | 网络失败或服务端拒绝（401 / 403 / 5xx） |

## 主界面

「终端 → 分身平台」的设备「详情」里新增两行：

- **最新产物**：该平台最新 agent 产物的短 SHA 与构建时间；
- **版本对齐**：与 CLI 完全相同的结论文案。

设备「详情」另有「构建日期」行（版本标签里的 `yyyyMMdd`，UTC），旧构建显示
「未上报（旧构建）」。分身网格上方还有一条「分身版本」概览：每个平台一行
「最新 `<sha7> · <arch> · 构建 MM-dd HH:mm`」+「N 台：一致 / 待升级 / 未上报｜运行版本分布」，
只做展示，不触发升级。汇总口径在 `core/satellite_core` 的 `rollupPlatformVersions`，
界面与脚本共用同一份判定。设备本机可直接 `dobuilder-agent version [--json]` 查自己的构建。

版本条右侧的「升级指引」给出设备端命令并可一键复制：
`dobuilder-agent upgrade --check`（只比对，有更新退出 1）与 `dobuilder-agent upgrade`
（下载 + SHA256 校验 + 解压，随后按提示用包内安装脚本替换并重启）。**主终端不远程替换
二进制**：Linux 需要 sudo、Windows 运行中的 exe 不可覆盖，最后一步必须留在设备本机。

有 `mismatch` / `ambiguous` 时分身区块顶部会提示数量，并指引运行
`dobuilder-version check`。产物索引按凭据隔离缓存 5 分钟，20 秒的名额轮询不会重复打接口。

> 界面只读服务端产物索引（`/api/artifacts/latest`）；该索引为空时详情不显示这两行，
> 也不会误报。此时用 CLI 的 git 兜底（主终端代码）判断是否需要重建分身。

## 排查案例

`osascript -e 'delay 60...'` 返回 `exitCode 1` / `系统拒绝了电源操作：命令执行超时`，
是 `aef88ee`（macOS 关机先探自动化权限并后台执行延迟命令）之前的旧分身：

1. `dobuilder-version check` 看到该 Mac 的 SHA 早于 `aef88ee`；
2. 在 Mac 上拉代码、重新构建/安装分身；
3. 再次巡检，SHA 与最新产物一致即修复。

## 门禁

```bash
cd packages/satellite_core
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
```

根包 `tool/check.ps1` 与 CI 的 `satellite_core` job 跑同一组命令；
`test/no_flutter_import_test.dart` 守住「包内不得 import Flutter / 主工程」。
