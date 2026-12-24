# 插件网络与定时能力修复计划

> 来源：2026-12-24 插件开发能力审查（网络请求 / 定时任务）。
> 目标：把审查发现的问题落成可独立执行的修复项；每个问题都给出根因、方案、验收与涉及文件。
> 本文只做计划，不含代码改动。

## 0. 结论回顾

- **网络请求与定时任务都是宿主能力**，QuickJS 只是接口壳：
  - 网络：`plugin.network.get/post` → 宿主 `fetchPluginHttp(fetchPluginHttpPost)`，先过 `PluginPermissionPolicy`（`network` 权限 + `networkHosts` 白名单 + 私网拦截）。
  - 定时：无 JS 定时器（`webApis: JsWebApis.none()`），只有宿主 tick（大盘卡片）与千里眼 `vision.points[].schedule`。
  - 事件订阅（`subscriptions`）是宿主推送，不是定时器。
- 方向正确，但存在 **出口注入不统一、超时不自洽、观测点引擎泄漏、文档缺语义** 等可修问题。

## 1. 问题清单

### P0-1 网络 / 通知出口只在工具页注入

**现象**：同一份 `main.js`，在「工具页」里 `plugin.network.get` / `plugin.notify` 可用；在「首页面板 / 数据大盘卡片」和「千里眼观测点」里调用会失败（`宿主没有提供网络出口` / `宿主没有提供通知出口`）。

**根因**：
- `pluginDispatcherForEntry` 的 `httpFetcher / httpPostFetcher / notifier` 全是可选参数，无默认值：
  `core/app_kit/lib/services/plugins/plugin_dispatchers.dart:129-189`
- 只有工具页传了：
  `desktop/lib/screens/tools_page.dart:309-314`（`fetchPluginHttp`、`fetchPluginHttpPost`、`_notifyPlugin`）
- 两处桥接没传：
  - `desktop/lib/composition/plugin_dashboard_bridge.dart:141-144`
  - `desktop/lib/composition/vision_points_bridge.dart:113-116`

**影响**：卡片 tick、千里眼观测点里的联网采集只能绕成宿主动作；插件作者会以为「网络权限没用」。

**方案（推荐 A，统一默认出口）**：
1. 在 `core/app_kit/lib/services/plugins/` 新增 `plugin_host_bindings.dart`：
   - `PluginHttpFetcher? httpFetcher` / `PluginHttpPostFetcher? httpPostFetcher` / `PluginNotifyHandler? notifier`
   - `static void configure({...})` + `reset()`（测试用）
2. `pluginDispatcherForEntry` 内改成：
   ```dart
   httpFetcher: httpFetcher ?? PluginHostBindings.httpFetcher,
   httpPostFetcher: httpPostFetcher ?? PluginHostBindings.httpPostFetcher,
   notifier: notifier ?? PluginHostBindings.notifier,
   ```
3. 启动时统一注册（`desktop/lib/app.dart` 初始化数据目录之后，或 `main.dart` 组合根）：
   ```dart
   PluginHostBindings.configure(
     httpFetcher: fetchPluginHttp,
     httpPostFetcher: fetchPluginHttpPost,
     notifier: (pluginId, title, body) =>
         DesktopNotificationService.instance.notify(title, body),
   );
   ```
4. 把 `_notifyPlugin` 从 `tools_page.dart` 抽到共享位置（例如 `plugin_host_bindings.dart` 内的 `notifyPlugin` 默认实现或 app_kit 的 `plugin_notification_service.dart`），工具页改为复用，避免三份行为漂移。

**备选 B**：给 `PluginDashboardBridge._apply` 与 `PluginVisionPointBridge._apply` 增加依赖注入参数，由 `app.dart` 传入。改动更显式，但要动桥接公共签名，测试面更大。

**验收**：
- 一个新的“三入口”集成测试：同一个 `manifest` + `main.js`（脚本动作里 `plugin.network.get('https://api.example.com')` 与 `plugin.notify(...)`），分别通过
  - `pluginDispatcherForEntry`（模拟工具页）
  - 大盘卡片 `dispatcherFactory`
  - `PluginVisionPointExecutor`
  调用，三处都拿到注入的假 fetcher / notifier 结果。
- 手工：用假 fetcher 跑通后再用真实白名单域名验证一次。

**涉及文件**：
- 新增：`core/app_kit/lib/services/plugins/plugin_host_bindings.dart`
- 修改：`plugin_dispatchers.dart`、`desktop/lib/app.dart`、`tools_page.dart`（复用 notifier）
- 测试：新增 `desktop/test/plugin_host_bindings_test.dart`；扩展 `plugin_bundles_test.dart` / `vision_points_bridge_test.dart`

---

### P0-2 脚本动作超时与网络超时互相打架

**现象**：`PluginScriptConfig` 默认 `timeout = 10s`、`httpTimeout = 15s`（`plugin_script_runtime.dart:62-63`）。网络动作在 10s 就被 QuickJS Promise 超时打断，HTTP 层 15s 永远等不到；超时后底层请求仍继续跑（`_activeReporter.cancel()` 只通知宿主动作）。

**方案**：
1. 默认值改为 `httpTimeout = 8s`（< `timeout`），或在 `PluginScriptConfig` 构造里加 `assert(httpTimeout < timeout)`，并对宿主自定义配置做 `normalize`（上限不超过 `timeout`）。
2. `_networkGet/_networkPost` 传给 fetcher 的超时取 `min(config.httpTimeout, config.timeout)`，并在错误文案里写清是“插件动作超时”还是“网络超时”（错误码区分 `script_timeout` / `network_timeout`，后者需在 fetcher 层抛可识别异常或宿主包一层 `TimeoutException`）。
3. 文档注明：脚本动作整体超时 10s，单次 HTTP 最多 8s；插件若要更长网络时间，需要在宿主动作里实现（`uses` 动作有自己的 `timeoutFor`）。

**验收**：单测构造 `PluginScriptConfig(timeout: 10s, httpTimeout: 15s)` 断言归一化后为 8s；并测一个假 fetcher 延迟 9s 时返回明确的网络/动作超时错误码，不出现“两个超时都触发”的歧义。

**涉及文件**：`plugin_script_runtime.dart`、`plugin_http_client.dart`（如需抛 `PluginNetworkTimeout`）、文档。

---

### P1-1 千里眼观测点的 QuickJS 引擎泄漏

**现象**：插件观测点停止、被改定义（`vision.unregisterPoint`）或插件卸载后，`PluginVisionPointExecutor.stop()` 只把 `_dispatcher = null`，并不释放；`disposeDispatcher()` 已实现但**全仓没有调用点**（`vision_points_bridge.dart:246-271`）。每次停止/重注册都会留下一个 QuickJS 运行时。

**方案**：
1. `stop()` 内调用 `disposeDispatcher()`（下次 `start()` 会重新 `dispatcherFactory()`）。
2. 注释里“调度器由插件页生命周期管理”是错误前提（观测点没有插件页），一并改掉。
3. `PluginVisionPointBridge` 在 `unregisterPoint` 的路径上保留 executor 引用并显式释放（如果 `stop()` 已经释放，则只需确保 `stop` 一定被调用；`VisionService.unregisterPoint` 仅在 `started == true` 时调用 `stop`，要补一个“未 start 但持过 dispatcher”的释放兜底，或在 `disposeDispatcher` 前不依赖 started）。

**验收**：
- 用 fake dispatcher（实现 `DisposablePluginActionDispatcher`）计数 `dispose()`：`start → fetch → stop` 后计数 +1；`start → stop → start` 后仍可再次 fetch。
- 现有 `vision_points_bridge_test.dart` 增加“注销后释放”断言。

**涉及文件**：`desktop/lib/composition/vision_points_bridge.dart`、`vision_points_bridge_test.dart`。

---

### P1-2 `_parseHeaders` 缺控制字符校验（头部注入面）

**现象**：`plugin_script_runtime.dart` 的 `_parseHeaders` 只限制数量（20）与长度（name 64 / value 256），不拒绝 `\r`、`\n` 等控制字符；是否安全取决于底层 `http` 包行为。

**方案**：在宿主桥层显式校验：
- name：``^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$``（RFC 7230 token）
- value：拒绝 `\r`、`\n`、`\0` 与不可见控制字符（允许水平 Tab）
- 违规返回 `FormatException('header 名称/值包含非法字符')`，不要透传给 HTTP 客户端。

**验收**：新增用例：`headers: {'X-Test': 'a\r\nHost: evil'}` 被拒绝；正常 header 通过。

**涉及文件**：`plugin_script_runtime.dart`、`desktop/test/plugin_script_network_post_test.dart`（或新增 runtime 测试）。

---

### P1-3 私网/重定向策略已做，DNS rebinding 未覆盖（加固项）

**现状**：`fetchPluginHttp` 已禁止跟随重定向（`plugin_http_client.dart:27,76`），`PluginPermissionPolicy.isBlockedHost` 拦截字面量私网地址，但不做 DNS 解析，防不住 DNS rebinding。

**方案（可分期）**：
- P1 先做：请求前 `InternetAddress.lookup`，解析结果里出现私网/回环/CGNAT 就拒绝；并对解析出的 IP 建立连接（`HttpClient.connectionFactory` 固定 IP）避免二次解析漂移。
- P2 再做：仅允许白名单域名的 443/80，禁止自定义 `Host`。
- 评估成本：`package:http` 走 `IOClient` + 自定义 `HttpClient`，改动集中在 `plugin_http_client.dart`。

**验收**：单测用可注入的 `lookup` 假实现，验证解析到 `127.0.0.1` 时被拒；白名单域名解析到公网放行。

**涉及文件**：`plugin_http_client.dart`、`plugin_http_client_test.dart`。

---

### P2-1 文档缺“定时任务真实语义”与限额表

**问题**：`doc/plugin-sdk.md` 只说“脚本没有定时器”，没写清：
- `dashboard.panels[].tick` 只在卡片挂载期间跑（页面关闭/切走/后台暂停都停），1–3600s，失败 3 次停表（`dashboard_card_ui.dart:299-345`、`plugin_core/lib/src/dashboard.dart:49-57`）。
- `vision.points[].schedule` 支持 interval（最小 30s）/ daily（`HH:mm`、周几、cn-workday）/ manual；插件观测点 `alwaysOn=false`，只有大盘可见或有条件规则引用时才采集（`vision_service.dart:452-468`、`vision_points.dart:105-153`）。
- 事件订阅是宿主推送，不是定时器。
- **插件不能声明 cron 或应用关闭后仍运行的任务**；需要后台执行要走自动化任务 / worker / 宿主动作。

**同时补一张限额表**（写进 `plugin-sdk.md` 新增小节，或 `plugin-host-api.generated.md` 的固定段落，后者是生成物，需改生成源）：
| 项目 | 当前值 | 位置 |
| --- | --- | --- |
| 脚本动作超时 | 10s | `plugin_script_runtime.dart:62` |
| HTTP 超时 | 15s（计划改 8s，P0-2） | 同上 |
| HTTP 响应上限 | 2 MiB，仅 UTF-8 文本 | `plugin_http_client.dart:10` |
| 重定向 | 不跟随 | `plugin_http_client.dart:27,76` |
| headers | ≤20 个，name ≤64、value ≤256 | `plugin_script_runtime.dart:_parseHeaders` |
| POST body | ≤2 MiB | `plugin_script_runtime.dart:_networkPost` |
| URL | ≤2048 字符 | 同上 |
| 单次动作宿主调用 | ≤100 次 | `plugin_script_runtime.dart:maxHostCalls` |
| 脚本内存 | 32 MiB | 同上 |
| 通知 | title ≤80、body ≤2000 | `_notify` |
| 面板 tick | 1–3600s，默认 30s | `dashboard.dart:55-57` |
| 观测点 interval | ≥30s | `vision_points.dart:285` |

**涉及文件**：`desktop/doc/plugin-sdk.md`、`desktop/doc/plugin-script-ui.md`；若涉及 Host API 目录，则改 `core/plugin_core/lib/src/host_api.dart` 后运行 `dart run tool/generate_plugin_sdk.dart`（禁止手改生成物）。

---

### P2-2（可选）增加受控通用 HTTP 宿主动作

**现状**：`manifest.uses` 只有业务窄动作（`network.public_ip`、`gsm.*` 等），没有通用 HTTP；想发请求只能写 `main.js`。
**方案**：新增 `http.request`（或 `plugin.http`）宿主动作：
- 参数：`method`（先只允许 GET/POST）、`url`、`headers`、`body`、`timeoutSeconds`（上限 10s）
- 权限：`network` + `networkHosts`，复用 `PluginPermissionPolicy` 与 `fetchPluginHttp*`
- 暴露面：`ui` + `script`；是否只给官方插件按 `kOfficialPluginActionAccess` 决定
- 必须走同一份限额与错误码，不新开一条不受控通道

**交付**：`host_api.dart` 增量 + 动作实现（`plugin_ui_action_registry.dart` 或独立 handler）+ 生成 SDK 资产 + 测试 + 文档。
**风险**：扩大 SSRF 面，建议排在 P0/P1 全部落地并稳定后再做。

---

### P2-3（决策记录，不做）后台常驻定时

插件 SDK 明确不提供 App 关闭后仍执行的调度。若产品确需“每天 8 点同步”，由宿主加窄动作或做成自动化任务 / worker 能力；另立方案（涉及多终端唯一执行、崩溃恢复、权限与电量），不在本计划范围。

## 2. 实施顺序与提交拆分

1. **commit 1（P0-1）**：`plugin_host_bindings.dart` + `pluginDispatcherForEntry` 默认出口 + 启动注册 + notifier 复用 + 三入口测试。
2. **commit 2（P0-2）**：超时归一 + 错误码区分 + 单测。
3. **commit 3（P1-1）**：观测点 dispatcher 释放 + 计数测试。
4. **commit 4（P1-2）**：header 校验 + 单测。
5. **commit 5（P1-3）**：DNS 解析私网拦截 + 可注入 lookup 测试（如评估成本高可拆到独立计划）。
6. **commit 6（P2-1）**：文档语义 + 限额表。
7. **commit 7（P2-2，可选）**：通用 HTTP 宿主动作（独立评审后再做）。

每步独立可回滚；P0 两项优先，避免插件作者在卡片/千里眼里继续踩“网络不可用”。

## 3. 验证命令

```powershell
# 桌面端
cd LGroup/desktop
flutter analyze
flutter test test/plugin_script_runtime_test.dart test/plugin_script_network_post_test.dart `
  test/plugin_http_client_test.dart test/plugin_bundles_test.dart `
  test/vision_points_bridge_test.dart test/dashboard_card_ui_test.dart `
  test/plugin_host_bindings_test.dart

# 共享层
cd LGroup/core/app_kit && flutter test
cd LGroup/core/plugin_core && dart test
```

手工验收（装一个测试插件，`permissions:["network","notifications"]`）：
1. 工具页触发脚本动作 → 返回网络结果并弹一次通知；
2. 首页/数据大盘卡片 tick 触发同一动作 → 同样成功（修复前失败）；
3. 千里眼观测点按 schedule 触发 → 同样成功（修复前失败）；
4. 白名单外域名、私网地址 → 返回可读的 `network_host_not_allowed` / `network_private_host`；
5. 停止/卸载该插件后，观察日志与内存，确认 QuickJS 引擎释放。

## 4. 风险与注意事项

- `pluginDispatcherForEntry` 加默认出口后，所有调用点行为一致变化：需要检查现有测试里“未注入 fetcher 期望失败”的断言。
- 面板 tick 最小 1s，一旦脚本里发网络请求会形成高频请求；文档需明确警告，必要时对“声明了 network + tick < 10s”的面板在安装/装配时告警（不强制拦截）。
- 改动 `host_api.dart` 会触发 SDK 资产生成门禁（`test/plugin_sdk_assets_test.dart`），必须跑 `dart run tool/generate_plugin_sdk.dart` 再提交。
- P1-3 的 DNS 固定连接会引入新的平台差异（代理、IPv6），先做“解析校验”，固定 IP 连接单独评估。

## 5. 关键代码位置速查

| 主题 | 位置 |
| --- | --- |
| 脚本宿主桥 / 网络 / 通知 | `core/app_kit/lib/services/plugins/plugin_script_runtime.dart:597,694,927` |
| HTTP 出口与限额 | `core/app_kit/lib/services/plugins/plugin_http_client.dart` |
| 权限与白名单 | `core/plugin_core/lib/src/permission_policy.dart` |
| 调度器装配 | `core/app_kit/lib/services/plugins/plugin_dispatchers.dart:129-198` |
| 面板 tick 执行 | `core/app_kit/lib/modules/dashboard/presentation/dashboard_card_ui.dart:299-345` |
| tick 声明模型 | `core/plugin_core/lib/src/dashboard.dart:49-57` |
| 千里眼调度 | `core/app_kit/lib/modules/dashboard/application/vision_service.dart:230-256, 452-468` |
| 观测点声明 | `core/plugin_core/lib/src/vision_points.dart:105-153` |
| 观测点执行器 | `desktop/lib/composition/vision_points_bridge.dart:237-300` |
| 卡片桥接 | `desktop/lib/composition/plugin_dashboard_bridge.dart:129-152` |
| 工具页注入 | `desktop/lib/screens/tools_page.dart:221-224, 309-315` |
