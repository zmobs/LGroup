# 分身多平台落地与实现声明注册方案

> 状态：方案（已评审方向，待实施）｜ 制定：2026-12-22
> 适用范围：`lg-server`（产物分发 / 注册 API）、`LGroup/desktop`（分身 UI / 席位页）、
> `lg-agent-worker`（无头 daemon / 安装脚本）
> 相关文档：[dual-artifact-design.md](./dual-artifact-design.md)（双产物架构）、
> [primary-satellite-delegation-plan.md](./primary-satellite-delegation-plan.md)（委托托管，本次修订其非目标）、
> [satellite-implementation.md](./satellite-implementation.md)（实现 / 实例 / 名词）、
> [agent-deploy.md](./agent-deploy.md)（部署形态）、
> [satellite-ci.md](./satellite-ci.md)（CI 通道）

## 0. 一句话

> 分身仍是「一份 official 实现 + 平台产物矩阵」；本次把矩阵扩到
> **windows/app 与 linux/app 两个 UI 产物**，把实现的平台声明从客户端硬编码改为
> **「产物上传即注册」（服务端索引派生）**，并为 Ubuntu 桌面机补**用户会话安装形态**。

## 1. 本次拍板（对话确认，登记）

1. **三平台独立分身 UI**：macOS（已有）+ **Windows（解禁，修订 2026-12-20
   「不做 Windows 独立 Flutter 分身 UI」拍板）** + **Ubuntu 桌面（Linux app 产物立项）**。
2. **Debian 维持无头**（与 Ubuntu 共用同一个 linux/agent 产物）；**CentOS 暂不支持**。
3. **分身 UI 不含音频**；Linux 构建不引入媒体播放库。
4. **daemon 为主、UI 附带**；实现的平台声明采用「产物上传即注册」（官方）+
   显式注册表（第三方预留）。
5. Ubuntu 桌面机的 daemon 走**用户会话形态**，点亮截屏 / 系统通知等桌面能力。

## 2. 目标产物矩阵（验收时的 COMBOS）

| platform | arch | kind | 现状 | 用途 |
|---|---|---|---|---|
| macos | arm64 / x64 | agent | ✅ 已有 | Mac mini 无头 daemon |
| macos | arm64 / x64 | app | ✅ 已有 | Mac mini 分身 UI |
| linux | x64 / arm64 | agent | ✅ 已有 | **Ubuntu 与 Debian 共用**的无头 daemon |
| linux | x64 | app | 🆕 阶段 B | Ubuntu 桌面分身 UI |
| windows | x64 | agent | ✅ 已有 | Windows 无头 daemon |
| windows | x64 | app | 🆕 阶段 C | Windows 独立分身 UI |

> 关键口径：**没有「Debian 专用产物」**。Debian 装 `linux/agent` 即可；
> Ubuntu 桌面机在 agent 之外多装一个 `linux/app`。kind 是实现声明的一等维度，
> 创建界面据此标注「无头 / 无头+UI」。

## 3. 实施阶段

### 阶段 A：实现声明「上传即注册」（地基，无新表）

官方实现的平台支持矩阵不再硬编码，改为从服务端产物索引派生——CI 上传产物
即完成注册，日常出产物不再需要客户端发版同步。

- [ ] A1 `lg-server/src/artifacts.ts`：`COMBOS` 增加 `['linux','x64','app']`、
      `['windows','x64','app']`（`upload_artifact.sh` 已参数化 kind，无需改）。
- [ ] A2 客户端声明派生：`satellite_implementations.dart` 的 builtin 实现
      `supports()` **签名不变、数据源更换**——按 `(platform, arch, kind)` 从产物
      索引派生（分身页已在拉产物清单，`SatelliteArtifact` 补 kind 维度）；
      `kSatellitePlatformArches` 降级为索引不可用时的兜底，注释改为「与
      COMBOS 对应：新增产物组合时**只改服务端**，客户端跟随索引」。
- [ ] A3 分身页 `_presets` 从硬编码（macos/linux）改为按索引派生，
      修复「windows 有 agent 产物却不可建」的不一致。
- [ ] A4 席位编辑对话框：平台下拉已按 `impl.supports()` 渲染（零改动）；
      补充 UI 形态标注——所选平台存在 app 产物时显示「可装分身界面」。
- [ ] A5 测试：`satellite_implementations_test`（派生 + 兜底降级）、
      分身页产物加载测试、服务端 COMBOS 白名单用例。

### 阶段 B：Ubuntu 分身 UI（linux/app）

- [ ] B1 `LGroup/desktop` 新建 `linux/` runner
      （`flutter create --platforms=linux .`），核对生成的插件注册表。
- [x] B2 **音频排除**：已验证——`flutter create` 生成的 Linux 插件注册表
      只有 desktop_drop / flutter_qjs_next / screen_retriever / url_launcher /
      window_manager（+ jni FFI），没有任何媒体插件，无需排除动作。
- [x] B3 托盘：**决策修订（实施中确认）**——`tray_manager 0.8.3` 没有
      Linux 实现（包内无 linux/ 目录），v1 分身 UI 在 Ubuntu 上不带托盘：
      `isSupported` 保持 Win/macOS，`initialize()` 安全空转，窗口关闭即退出，
      目标机零额外依赖；`exitApp`/`showWindow` 全程有守卫，安全。Ubuntu
      托盘（AppIndicator，需换 system_tray 系包）后置为独立任务。
- [x] B4 `flutter_qjs_next`：已在生成注册表中确认有 Linux CMake 实现
      （generated_plugins.cmake 含它），可随 Linux 构建编译；真实编译在
      CI 首跑验证，如失败再评估从分身入口裁掉。
- [x] B5 `main_agent.dart` 平台守卫审计完成：`SecretProtector.initialize()`
      非 macOS 直接返回（无误导告警）；`resolveSatelliteRoot` 平台无关；
      修复 SingleInstanceService——原 `_acquireLock()` 在非 Windows 直接
      返回成功（锁形同虚设，可双开），已改为 macOS/Linux 统一走 POSIX
      文件锁；linux runner 窗口标题改为「LGroup 分身」。运行时备注：
      sqflite_ffi 依赖系统 libsqlite3（Ubuntu 默认自带）。
- [x] B6 CI：`build-agents.yml` 增加 linux-app job（ubuntu-22.04 基线，
      装 clang/cmake/ninja/pkg-config/libgtk-3-dev，flutter 3.47.5，
      构建后 tar.gz 上传 artifact + 可选产物服务器 kind=app）。
- [x] B7 打包：`desktop/scripts/build_linux_bundle.sh`（镜像
      build_macos_bundle.sh 的纯出包逻辑），产出解压即用目录 +
      `DoBuilder-Agent-linux-app-<arch>.tar.gz`；deb 后置。
- [ ] B8 下载通道：ticket 接口已支持 kind 参数（INSTALL_SH 的 payload 是
      示例）；app 产物走分身页「最新产物」入口，与 macos app 同路径，
      不改 `artifact_install.ts` 的引导脚本语义。

### 阶段 C：Windows 分身 UI（windows/app）

- [ ] C1 构建：`windows/` runner、托盘 `.ico`、DPAPI（`SecretProtector`）
      全部现成；`flutter build windows -t lib/main_agent.dart
      --dart-define=DOBUILDER_ARTIFACT=satellite`。
- [ ] C2 CI：`build-satellite.yml` 增加 windows-app job（不计费额度内）；
      打包 zip。
- [ ] C3 并存边界写进文档：独立分身 UI 用于**另一台 Windows 机器**；
      同一台机器上主终端的内置委托 worker 已承担分身执行（同一机器只能
      一条 `role=agent`），不再装第二份。
- [ ] C4 拍板登记：修订 `primary-satellite-delegation-plan.md` 非目标 3，
      同步 `dual-artifact-design.md`「分身端首发 macOS」口径。

### 阶段 D：Ubuntu 桌面机的用户会话安装形态

- [ ] D1 `agent/deploy/install.sh` 增加 `--user-session` 分支：
      `systemd --user` unit（`Wants/PartOf=graphical-session.target`，
      随图形会话起停、继承 `DISPLAY`/`WAYLAND_DISPLAY`）+
      `loginctl enable-linger` 保持常驻 + 凭据目录迁到
      `~/.local/state/dobuilder-agent`（与 `defaultConfigDirectory`
      的 HOME 解析对齐）。
- [ ] D2 桌面能力验证：会话检测（`DISPLAY`/`WAYLAND_DISPLAY`）、
      `notify-send` 通知（`chat_notifier` 已支持）、截屏类
      `requiresDesktopSession` 能力点亮。**X11 会话优先验证；Wayland 下
      截屏受 xdg-desktop-portal 限制，标注为已知限制。**
- [ ] D3 Debian 机维持系统服务形态（`dobuilder-agent.service` 硬化参数
      不动），不装 UI。
- [ ] D4 `agent-deploy.md` 增补「用户会话安装（Linux 桌面机）」一节。

### 阶段 E：升级通道（收尾）

- [ ] E1 `dobuilder-agent upgrade` 子命令（**手动触发，不自动升级**：
      升级要重启 daemon，自动重启可能打断在跑的任务；该升级时主终端
      分身页已有「版本落后」标签提示）。流程：读凭据 server 地址 → 拉
      `latest.json` 对比 `build_info` → 下载校验 → 自替换 →
      `systemctl restart`（用户会话形态为 `systemctl --user restart`）。
      **设计点（已定）**：首次安装用一次性配对码，是因为机器上还没有身份；
      升级时 daemon 已持有长期凭据（token），改用「token 换下载票据」——
      服务端 artifacts 的 ticket 接口增加一种已配对身份认证方式即可，
      不需要新通道。
- [ ] E2 重启安全性已有保障：断线重连后服务端重发 `pendingTasks`，
      终态帧有缓存；升级窗口丢任务风险可控。

### 阶段 F：第三方实现注册表（预留接口，入口仍不开放）

官方实现走「上传即注册」；第三方分身项目按既有预留语义
（`SatelliteImplementationSource.registered`：「登记固定下载地址与 SHA256，
仅登记账号可见」）走显式注册表。

- [ ] F1 D1 migration `satellite_implementations` 表：
      `id / owner_account / name / vendor / status(active|revoked) /
      declarations JSON([{platform, arch, kind, downloadUrl, sha256}]) /
      visibility / 时间戳`。
- [ ] F2 注册 API：owner-scoped 的登记 / 撤销 / 查询（撤销只禁新装，
      不远程停用已装设备——沿用既有边界）。
- [ ] F3 客户端实现下拉合并 `builtin`（索引派生）+ 自注册（表数据，
      仅本人可见）；SHA256 校验对齐登记值。
- [ ] F4 **本期只建表 + API + 客户端合并逻辑**，公共市场 / 自注册入口
      仍不开放（v1 边界不变）。

## 4. 风险与边界

| 风险 | 说明 | 对策 |
|---|---|---|
| glibc 门槛 | Flutter Linux 产物要求较新 glibc；22.04 构建跑不了 18.04 | ✅ 已确认目标机 Ubuntu 24，满足 22.04+ |
| Wayland 限制 | 截屏等桌面能力受 xdg-desktop-portal 约束 | X11 会话优先验证；Wayland 标注已知限制 |
| GNOME 托盘 | 托盘依赖 AppIndicator 生态 | Ubuntu 自带支持；非 Ubuntu 桌面需装扩展，文档说明 |
| 同机 role=agent 唯一性 | 一台机器只能一条 agent 连接 | Windows UI 用于第二台机器；文档写明 |
| CI 耗时 | Flutter GUI 构建比 `dart compile` 慢，Linux runner 计费 | 公开仓标准额度免费；必要时拆 job 缓存 |
| 门禁回归 | UI 在 desktop 仓，worker 仍纯 Dart | `no_flutter_import_test` / parity 门禁不受影响，照常跑 |

## 5. 实施顺序与工作量粗估

```
A（声明派生，1d） → B（Ubuntu UI，2-3d） ∥ C（Windows UI，1d）
                  → D（用户会话安装，0.5-1d） → E（升级通道，0.5-1d）
F（注册表，2-3d，表结构设计可与 A 并行，实现后置）
```

验收顺序建议：A 合入后 B/C 产物即可出现在创建界面；D 保证 Ubuntu 桌面
能力可用；E 是长期运维的最后一公里。

## 6. 每设备验收清单

| 设备 | 形态 | 验收动作 |
|---|---|---|
| Mac mini | agent（launchd）+ app | 现状回归：对话、设置页、版本对齐 |
| Ubuntu 桌面 | agent（`--user-session`）+ app | 一键装 agent → pair → 在线 → 装app → 托盘可见 → 派发 `runtime.shell` 成功 → `notify-send` 通知可达 → 截屏能力可用（X11） |
| Debian 无头 | agent（系统服务） | 现有装法冒烟：一键安装 → pair → 在线 → 派发任务 → `journalctl -u` 看日志；桌面能力报 `noDesktopSession`（干净降级） |
| Windows（另一台） | agent（登录计划任务）+ app | 装 agent → pair → 装 app → 托盘驻留 → 控制台模式展示 daemon 状态 → 派发任务成功 |
| 同机 Windows（开发机） | 主终端内置委托 worker | 回归主终端分身模式（P0-P3 既有验收），确认不与独立 UI 冲突 |
