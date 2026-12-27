# 交接文档：mac-mini 勾选「被控」后键鼠不生效

时间：2026-12-27  
工作区：`D:\DQQ\LBuilder`（Mac 端请按实际仓库根目录对应）

> 写给 Mac 上新开的对话用。目标：定位并修复「主终端分身网格勾选 mac-mini「被控」后，主端鼠标键盘无法在 Mac 上生效」。

---

## 〇、最小上下文

- **入口**：Windows 主终端 `LGroup/desktop/lib/screens/terminal_platforms_page.dart` 分身卡片「被控」复选框（勾选即生效）。
- **主端**：写 `server.conf` / `server-links.conf`，直启 `deskflow-core server`（本地进程，TCP 24800）。
- **分身（mac-mini - 2，macOS Intel / x64）**：主端派发远程任务 `app.invoke(deskflow / deskflow.client, {remoteHost, slotId, enabled:true})`，worker 的 `AppInvokeService` 转给 `DeskflowClientManager` 写 `<实例目录>/deskflow/client.conf` 并启动 `deskflow-core client -s <conf>`。
- **worker 版本**：mac-mini - 2 之前已升级到含 dmg 安装的版本（`0.1.0+9c147be` / `4909eff`，见 `HANDOFF-2026-12-26-deskflow.md`）；Deskflow 1.27.0 已通过官方 dmg 装到 `/Applications/Deskflow.app`。

## 一、头号嫌疑（先验证这条）

**worker 侧共享包 `app_core` 副本落后，缺少 `boolean` 参数类型校验支持，导致 `deskflow.client` 的 `enabled` 布尔参数在参数校验阶段就被拒绝，client 进程根本没启动。**

链路：

1. `lg-agent-worker/agent/lib/src/app_invoke_service.dart:201` 在特判 `deskflow.client`（第 208 行）**之前**先调用 `_invoker.validate(spec, invokeArgs)`。
2. `core/app_core/lib/src/app_runtime_contract.dart` 里 `deskflow.client` 的 `enabled` 参数声明为 `type: 'boolean'`，主端勾选时固定带 `enabled: true`。
3. `LGroup` 已修复（远端提交 `db35c78 fix(终端): 修复 Deskflow 被控布尔参数校验并消费派发失败回滚`，2026-12-27 08:10）：
   - `core/app_core/lib/src/app_invoker.dart` 的 `_validateValue` 增加 `case 'boolean'`，并在参数拼装处把 bool 转成字符串；
   - `desktop/lib/screens/terminal_platforms_page.dart` 消费 `bot_task_result`，失败时回滚勾选并报错。
4. **但 `lg-agent-worker/packages/app_core/lib/src/app_invoker.dart` 副本尚未同步**：仍是旧版，`_validateValue` 没有 `case 'boolean'`，走到 `default: return '暂不支持的参数类型：$type'`。
5. 结果：worker 返回 `invalidArguments`（`暂不支持的参数类型：boolean`），`DeskflowClientManager.handle` 从未被调用，Mac 上不会有 `deskflow-core client` 进程，自然键鼠无法生效。

### 验证方式（Mac 上）

```bash
# worker 实例日志（默认 ~/.dobuilder-agent/logs/，含 agent.log / launchd.out.log / launchd.err.log）
grep -nE "DeskflowClient|deskflow|暂不支持|invalidArguments" ~/.dobuilder-agent/logs/*.log | tail -40
# 是否有 client 进程
pgrep -fl deskflow-core
# 配置文件是否被写过
ls -l ~/.dobuilder-agent/deskflow/ 2>/dev/null || true
```

- 日志里出现 `暂不支持的参数类型：boolean` 或任务结果 `invalidArguments` → 命中本嫌疑。
- 日志里有 `DeskflowClient` 的 `启动 Deskflow 被控` / `已在后台启动 pid=` → 已越过这一关，转第二节。

### 修复步骤（命中后按顺序做）

1. 拉取 `LGroup`（已含 `db35c78`，当前本地 main 在 `0a4f83e` 之后 rebase 到 `db35c78`，含 7 个本地未推送提交 + 本交接文档，推送后以 `origin/main` 为准）与 `lg-agent-worker`。
2. 在 `lg-agent-worker` 执行 `bash tool/sync_packages.sh <LGroup路径>`（或 `.ps1`），把最新 `app_core`（含 boolean 校验修复）同步进 worker 副本；跑 `bash tool/check_packages_sync.sh <LGroup路径>` 复核。
   - 注意：当前 LGroup 有 7 个未推送的音乐/插件提交会改动部分共享包，同步后先在 worker 仓 `cd agent && dart analyze && dart test` 确认无回归再提交推送。
3. 提交并推送 `lg-agent-worker`；用主仓 `zmobs/LGroup` 的 `build-satellite.yml`（`worker_ref: main`）重新出 `macos-x64/agent` 产物。
4. Mac 上 `dobuilder-agent upgrade --check` → `dobuilder-agent upgrade`（或直接部署新产物并 `manage_agent_service.sh restart`），确认上报版本含新 sha。
5. 主终端侧：Windows 客户端也需重新构建，使 `db35c78` 的两处改动（主端 `AppInvoker` 的 boolean 支持 + 派发失败回滚提示）生效，否则仍可能显示假成功/无法提示失败。

## 二、macOS 权限与网络（已实测确认，2026-12-27 更新）

**授权对象是 `dobuilder-agent` 守护进程，不是 `deskflow-core` 或 `Deskflow.app`。**
`deskflow-core` 是裸二进制，由 LaunchAgent 的 daemon 派生时继承其「责任进程（responsible process）」归属；TCC 按责任进程判定，实测 `responsibility_get_pid_responsible_for_pid` 指向 `~/.dobuilder-agent/bin/dobuilder-agent`。给 `Deskflow.app` / `deskflow-core` 单独开辅助功能无效，报 `failed to create quartz event tap` → `FATAL: process is not trusted anymore, quitting`。

现行流程（`lg-agent-worker` `a48e1bb` / `e5e02cb` 已实现）：

1. 主终端勾选「被控」时，daemon 主动调 `AXIsProcessTrustedWithOptions(prompt: true)` 与 `CGRequestListenEventAccess()` 弹系统授权框，授权对象必然正确；权限不足时返回 `permission_missing` 并弹错误提示，不再假成功。
2. macOS 15 对 ad-hoc 二进制的弹窗只有「拒绝 / 系统设置」两项：点**「系统设置」**→ 跳到「辅助功能」→ 把 `dobuilder-agent` 开关**关闭再打开**并输开机密码（列表显示已开但绑定旧二进制哈希时，必须关掉再开才刷新）。
3. daemon 后台轮询到新授权后自动 `launchctl kickstart -k` 重启自身刷新 TCC 的进程级缓存（已运行进程会缓存旧判定，不重启不生效）；随后回主终端重新勾选「被控」即可。
4. **每次 daemon 升级都会使授权失效**：ad-hoc 签名的 designated requirement 是 `cdhash H"..."`，固定 `--identifier` 无效。新版 daemon 启动时若发现此前授权过（`deskflow/mac_permission_granted` 标记存在）会主动弹授权引导。
5. 网络：两端同一 /24 网段；Mac 到主端 TCP 24800 可达；daemon 必须装在登录用户 `~/Library/LaunchAgents`（`gui/$(id -u)`），不能是 root LaunchDaemon。

排查命令：

```bash
~/.dobuilder-agent/bin/dobuilder-agent cap list --socket ~/.dobuilder-agent/worker.sock --json \
  | grep -A2 'native.accessibility'
pgrep -fl deskflow-core
tail -30 ~/.dobuilder-agent/logs/agent.log
```

## 三、关键代码位置速查

| 内容 | 路径 |
| --- | --- |
| 主端「被控」复选框 / 启停派发 / 结果回滚 | `LGroup/desktop/lib/screens/terminal_platforms_page.dart` |
| 主端 server 配置与进程管理 | `LGroup/core/app_kit/lib/services/deskflow/deskflow_lan_service.dart` |
| 主端/worker 共享 `app_core`：参数校验 | `LGroup/core/app_core/lib/src/app_invoker.dart`（`_validateValue` 的 `case 'boolean'`） |
| `deskflow.client` 契约（`enabled` 为 boolean） | `LGroup/core/app_core/lib/src/app_runtime_contract.dart` |
| worker 侧调用与特判 | `lg-agent-worker/agent/lib/src/app_invoke_service.dart:201-210` |
| worker 侧 client 进程管理（写 `client.conf`） | `lg-agent-worker/agent/lib/src/deskflow_client.dart` |
| worker 共享包副本（本次落后处） | `lg-agent-worker/packages/app_core/lib/src/app_invoker.dart` |
| Deskflow 应用定义 / 检测路径 | `LGroup/desktop/config/apps/deskflow.json` |
| 方案与 macOS 权限口径 | `LGroup/desktop/doc/deskflow-lan-kvm-plan.md`（§14 权限、防火墙与安全） |
| 上一轮 dmg 安装交接 | `LGroup/desktop/doc/HANDOFF-2026-12-26-deskflow.md` |

## 四、仓库状态（2026-12-27）

- `LGroup`：`main` 已 rebase 到 `origin/main`（含 `db35c78`），其上 7 个本地未推送提交 + 本交接文档；已推送。
- `lg-agent-worker`：`main` 与 `origin/main` 一致（`a5c76e4`），工作区干净；`packages/app_core`、`packages/chat_core` 相对 LGroup 副本落后（缺 `db35c78` 的 boolean 校验与 `chat_session` 新增 listener），待 Mac 侧同步后推送。
- 拉取/推送若 GitHub 22 端口被重置，走 `ssh.github.com:443`：
  ```powershell
  $env:GIT_SSH_COMMAND = "ssh -o StrictHostKeyChecking=no -p 443 -o HostName=ssh.github.com"
  git -C <repo> pull --rebase origin main
  ```

## 五、2026-12-27 实测闭环（已可用）

- 关键提交：`lg-agent-worker` `a48e1bb`（主动弹窗授权 + 3s 稳定等待 + `permission_missing` 回报），`e5e02cb`（授权后自动重启 daemon 刷新 TCC + 精准分步提示 + `install.sh` bootstrap 兜底）。
- 双仓 tag：`worker-v0.1.0-20261227-perm` / `worker-v0.1.0-20261227-perm2` 触发 `build-satellite.yml`，macOS x64 产物成功。
- 13:40 实测确认主终端键盘控制分身成功，daemon 侧 `native.accessibility.*` 全部 `available: True`、`deskflow-core` 常驻。
- 主端假成功根因：`deskflow_client.dart` 原只等 1.2s 就回报 `ok:true`，而 TCC 崩溃发生在约 1.8s；已改 3s 并识别 `quartz event tap` / `not trusted` 关键字，主端 `db35c78` 的失败回滚得以生效。
