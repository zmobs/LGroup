# 统一管理台（manage_console）

状态：已实施 P0–P6（2026-12-21）；P7（下线 `admin_console/`）待人工验证账号分区后执行。
2026-12-21 后续调整：管理台插件页只读浏览市场目录与发布，插件安装/启停/回退/卸载由
主程序或各终端插件页负责。
> **管理台只读例外**：统一管理台（含 lg-admin）对市场目录保持「只读浏览 / 发布」，不提供安装入口；这是 [plugin-host-boundary.md](./plugin-host-boundary.md) 里「市场列表只读可保留」的既定例外，不与桌面主终端门禁冲突。

## 1. 为什么拆分

DoBuilder 主界面原本把「使用」和「设置」放在同一个弹窗里：

- 应用详情弹窗（`lib/screens/apps/app_detail_dialog.dart`）同时有订阅/安装/打开与
  「高级设置」（安装包归档、静默参数、运行选项、调用说明）；
- 插件页（`lib/screens/tools_page.dart`）头部同时有「插件市场」与「插件管理」
  （安装本地包、启停、回退、卸载）。

使用面不该出现安装路径、静默参数、插件启停这类管理动作。拆分时曾把管理动作全部移到
管理台；现行分工（2026-12-21 后续调整）是：

- **DoBuilder 主界面**：应用页 = 状态 + 订阅/取消订阅 + 安装 + 打开 + 只读调用说明；
  插件页 = 「插件市场」（下载安装/更新）与「插件管理」（安装本地包、启停、回退、卸载）
  入口，以及打开插件与插件自己的配置页。
- **`manage_console/`（现 `lg-admin/`）**：owner 账号登录后管理本机应用设置、插件市场的
  只读浏览与发布、账号认证器重置；不再负责插件安装、启停、回退、卸载。

## 2. 登录与权限

- 登录：邮箱 + TOTP（复用 `POST /api/auth/login`）；响应里的 `user.role` 必须是
  `owner`，否则拒绝进入。会话（access / refresh）**只存内存**，关闭窗口即失效。
- 服务端管理接口双通道（`server/src/accounts.ts`）：

  | 通道 | 凭据 | 审计主体 |
  | --- | --- | --- |
  | `token` | `ADMIN_TOKEN`（CI / 脚本 / 应急） | `admin:<sha256 前缀>` |
  | `owner` | owner 账号 access token | `owner:<userId>` |

  `resolveAdminActor` / `requireAdminActor` 接入 app center（`server/src/apps.ts`）、
  插件市场（`server/src/market.ts`）与 `admin-reset`（`server/src/accounts.ts`）。
  `owner.ts` 的账号认领/转移仍只认 `ADMIN_TOKEN`——那是引导期能力。
- 「账号」分区保留 `ADMIN_TOKEN` 输入框作为应急通道（例如 owner 自己的 TOTP 丢了），
  口令同样只留内存。

## 3. 分区与数据归属

| 分区 | 内容 | 数据 |
| --- | --- | --- |
| 本机应用设置 | 账号目录里每个应用的「高级设置」 | `<数据目录>/apps/config.json`、`apps/installers/`（本机） |
| 本机插件 | 市场：只读浏览与发布（安装/启停/回退/卸载由主程序或各终端插件页完成） | `<数据目录>/plugins/*`（本机）+ `user_plugins`（账号清单） |
| 账号与审计 | owner 会话信息、认证器重置 | 服务端 `users` / `user_sessions` |

插件页（主程序或各终端）操作插件后必须同时回写账号清单：启停走
`PluginExtensionSync.syncOne`，卸载走 `markRemoved`（空版本 = 卸载留痕，重装时不再被关回停用态）。

## 4. 两个进程共享本机状态

管理台与主程序是独立进程，共享同一份数据目录：

- 写 `installed.json` 走 `PluginInstallService` 的跨进程锁文件
  `<数据目录>/plugins/.installed.lock`（独占创建 + 最多等 3 秒，超过 30 秒的锁视为
  遗留直接接管；拿不到锁只告警继续写，绝不阻塞界面）。
- 主程序用 `LocalManageWatch`（`packages/app_kit/lib/services/plugins/plugin_install_watch.dart`）
  每 2 秒比对 `plugins/installed.json` 与 `apps/config.json` 的文件签名：
  - 插件变化 → `PluginCatalogService.reload()`，插件页 / 快捷入口 / 大盘随之刷新；
  - 应用配置变化 → 应用页重新检测。
  `flutter_test` 下不启动定时器（`FLUTTER_TEST=true`），测试直接调 `checkNow()`。
- `writeStringAtomically` 在 Windows 上对 rename 共享冲突退避重试，仍失败才退回
  原地覆盖，保证「两个进程同时写」不丢内容。

## 5. 代码位置

- 管理台：`manage_console/lib/`
  - `src/session/`：`AdminSession`（内存模型）、`AdminApi`（登录/刷新/重置）、
    `AdminController`（登录态 + 数据目录解析）
  - `src/pages/`：`login_page`、`home_page`（NavigationRail）、`apps_page`、
    `plugins_page`、`account_page`
- 共享面板（app_kit，主程序与管理台共用）：
  - `packages/app_kit/lib/widgets/apps/app_advanced_settings_panel.dart`
  - `packages/app_kit/lib/widgets/plugin_manager_dialog.dart`（`PluginManagerPanel`）
  - `packages/app_kit/lib/widgets/plugin_market_dialog.dart`（`PluginMarketPanel`）
- 服务端：`server/src/accounts.ts`（`resolveAdminActor`）、`apps.ts`、`market.ts`、
  `server/test/apps.test.ts`（owner/member/token 三种情形）

## 6. 门禁

```
cd server && npm run typecheck && npm test

cd manage_console && flutter pub get &&
  dart format --output=none --set-exit-if-changed lib test &&
  flutter analyze && flutter test

# 根包与 app_kit 仍跑原有门禁
./tool/check.ps1
```

CI：`.github/workflows/ci.yaml` 的 `manage_console` job；本地由 `tool/check.ps1`
的 `Invoke-FlutterAppGates 'manage_console'` 触发。

## 7. 剩余事项

- P7：确认 `manage_console` 的账号分区可用后删除 `admin_console/`、对应 CI job
  与 `tool/check.ps1` 里的 gate，并更新 `doc/account-deploy.md` 的入口说明。
- 插件市场发布（发布/下架/撤销）暂未做 UI，仍用 `pluginctl`
  （`packages/plugin_publish_core`）；插件下载安装/更新在主程序插件页的「插件市场」完成，
  管理台插件页只读浏览目录与发布。
- 管理台暂不展示审计日志（服务端 `app_audit_log` / `market_audit_log` 已按
  `owner:<id>` 记录），后续可在「账号与审计」分区补一个只读列表。
