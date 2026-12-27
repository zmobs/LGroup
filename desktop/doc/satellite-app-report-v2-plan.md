# 分身能力上报收敛方案（应用投影 v2）

- **状态**：已实施（2026-12-27，全量升级，无旧客户端兼容）
- **范围**：`LGroup`（`core/app_core`、`core/app_kit`、`core/chat_core`、`core/runtime_core`、`desktop`）、`lg-agent-worker`、`lg-server`
- **前提**：**不做旧客户端兼容**，主终端 / 分身 / 服务端全量升级；协议直接切到新结构。
- **关联**：[satellite-default-dialog-capability-plan.md](./satellite-default-dialog-capability-plan.md)、[capability-module-plan.md](./capability-module-plan.md)、[capability-unification-plan.md](./capability-unification-plan.md)、[complex-task.md](./complex-task.md)

## 0. 一句话

上报的本质是「分身向主终端声明：我这里有谁、每个智能应用能干什么、能不能接远程会话、怎么调用」。现状把这句声明拆成四层过滤、三份真源，主终端只能从「动作在不在」反推，导致灰 `+`、假已安装、默认对话抢名等一连串问题。本方案改成：**设备端生成一份按「分身 → 智能应用 → 动作」组织的投影清单，状态与原因显式上报；服务端只校验形状与预算；主终端只做展示，不做二次猜测；执行端保留二次安全校验。**

## 1. 目标与非目标

**目标**

1. 单一投影生成器：worker 与本机主终端共用 `core/app_core` 里的同一份实现，不再各写一套过滤。
2. 显式状态：每个应用带 `status`（为什么不能建会话一目了然），UI 直接读字段渲染，不靠动作有无反推。
3. 安装检测统一：一个探测入口同时服务应用页、设备档案、执行前校验。
4. 账号启用清单语义修正：缺省 = 启用，`enabled=false` 只表达用户主动停用；去掉历史粘滞 false。
5. 服务端不再做业务过滤，预算只裁剪描述、不丢应用。
6. `dialog`（默认对话）从应用列表剥离为兜底引擎，不再冒充智能应用。

**非目标**

- 不改派发任务协议（仍是 `app.invoke` + `args{app, action, args}`）。
- 不改登录、配对、房间与权限模型；账号白名单仍是授权真源，只是从「上报前静默删除」改为「上报里写明停用原因」，并在执行端继续强制校验。
- 不改 LLM 提示词的 240 字描述预算与既有能力手册格式（另由紧凑索引生成）。

## 2. 新数据模型

`app.invoke` 能力 spec 增加层级投影字段（`reportVersion: 2`）：

```jsonc
{
  "id": "app.invoke",
  "description": "…（仍为 ≤240 字紧凑索引，供大模型读取）",
  "write": true,
  "risk": "standard",
  "parameters": {
    "type": "object",
    "properties": {
      "app": { "type": "string", "enum": ["workbuddy", "opencode", "dialog"] },
      "action": { "type": "string", "enum": ["workbuddy.run", "opencode.run", "dialog.dispatch"] },
      "args": { "type": "object" }
    },
    "required": ["app", "action"]
  },
  "reportVersion": 2,
  "reportedAt": 1798350000000,
  "apps": [
    {
      "appId": "workbuddy",
      "name": "WorkBuddy",
      "kind": "smart",              // smart | ordinary
      "status": "ready",            // 见 §3.2 状态枚举
      "detail": "",                 // 机器可读补充，如 "missingAction:remoteSession"
      "installedPath": "D:\\AppData\\Local\\Programs\\WorkBuddy\\WorkBuddy.exe",
      "actions": [
        {
          "id": "workbuddy.run",
          "label": "执行 WorkBuddy 任务",
          "description": "…",
          "parameters": { "type": "object", "required": ["instruction"], "properties": {} },
          "remoteSession": true,
          "sessionResume": true,
          "projectDirectory": true
        }
      ]
    }
  ],
  "fallbackEngine": {
    "appId": "dialog",
    "actionId": "dialog.dispatch",
    "label": "默认对话",
    "description": "按账号已启用的智能应用择优执行自然语言指令",
    "parameters": { "type": "object", "required": ["instruction"], "properties": {} },
    "enabled": true
  }
}
```

约定：

- `apps` 列出该平台应用目录里的**全部**应用（智能 + 普通），按目录顺序；不再按账号清单删条目。
- 普通应用保留原来的非对话动作（`deskflow.client`、`rustdesk.connect` 等），`status` 标 `notSmart`，主终端的分身对话树不展示它们。
- `fallbackEngine` 仅在 `dialog.defaultEngine.enabled=true` 时出现；派发仍走 `app: "dialog", action: "dialog.dispatch"`，worker 现有入口不变。
- `reportedAt` 由设备填写，服务端落库原样透传；UI 可显示「能力清单更新于 xx」。

## 3. 设备端：唯一投影生成器

新增 `core/app_core/lib/src/app_projection.dart`（纯 Dart，worker 通过现有同步脚本拿到副本）：

```dart
enum AppReportStatus { ready, disabledByAccount, notInstalled, unsupportedPlatform, notSmart, noSessionAction }

class AppActionReport { /* actionId / label / description / parameters / remoteSession / sessionResume / projectDirectory */ }
class AppReport { /* appId / name / kind / status / detail / installedPath / actions */ }
class AppCapabilityReport { /* reportVersion / reportedAt / apps / fallbackEngine? */ }

AppCapabilityReport buildAppCapabilityReport({
  required List<ManagedApp> catalog,
  required AppInstallProbe probe,              // §3.3
  required Set<String>? enabledAppIds,         // null = 清单不可用，按全部启用（fail-open）
  required bool dialogEnabled,
  required String platform,
  required Map<String, String> runtimePaths,   // 本机 apps/config.json 的 executablePath 等
});
```

### 3.1 输入与单一消费点

| 输入 | 来源 |
| --- | --- |
| 应用定义与动作 | `core/app_core` 内置快照 + `AppRuntimeContract`（唯一真源，不再两端各读一份） |
| 账号启用清单 | `/api/me/inventory` 的 `user_apps`（缺省 = 启用，见 §6） |
| 安装态 | `AppInstallProbe`（§3.3）+ 本机配置里的 `executablePath` |
| 平台 | `agent_platform.dart` / 主终端当前平台 id |

替换点：

- worker：`AppInvokeService.actions()`（`lg-agent-worker/agent/lib/src/app_invoke_service.dart:86`）不再自行拼列表，改调 `buildAppCapabilityReport`；`app_capability.dart:43` 原样放进 `app.invoke` spec。
- 主终端：`BotCapabilities._appInvokeActions()`（`core/app_kit/lib/services/chat/bot_capabilities.dart`）同样改调该函数；订阅清单作为 `enabledAppIds` 传入。
- 两端都删掉各自的 `_prioritizeDialogueActions`（排序只保留在生成 `description` 紧凑索引时用）。

### 3.2 状态判定（按顺序短路）

| 顺序 | status | 条件 | `detail` 示例 |
| --- | --- | --- | --- |
| 1 | `unsupportedPlatform` | 应用目录不支持当前平台 | `platform:macos` |
| 2 | `notInstalled` | 探测未安装且无 `executablePath` 配置 | `probeMissed` |
| 3 | `notSmart` | `kind != smart`（普通应用，不参与分身对话） | `kind:ordinary` |
| 4 | `disabledByAccount` | 账号清单有显式 `enabled=false` | `user_apps.enabled=false` |
| 5 | `noSessionAction` | 已安装、已启用，但没有任何动作同时满足 `instruction + remoteSession + sessionResume + projectDirectory` | `missing:remoteSession,sessionResume` |
| 6 | `ready` | 至少一个动作满足全部会话资格 | |

`actions` 无论什么状态都照实带上（供机器人/提示词索引使用），只是非 `ready` 时不参与「新建远程应用会话」候选。

### 3.3 统一安装探测

新增 `core/app_core/lib/src/install_probe.dart`，供应用页、设备档案、worker 三处共用：

- 路径来源优先级：`executablePath` 配置 > 应用目录 `detect` 路径 > 平台额外探测（Windows 注册表 `User Shell Folders` 的真实 `LOCALAPPDATA`；macOS `/Applications`、`~/Applications`、`~/Library/Application Support`）。
- 支持版本子目录通配（`versions/*/WorkBuddy-app.exe`）与自定义盘符安装（探测结果覆盖 `%LOCALAPPDATA%` 落在非系统盘的情况）。
- 返回 `{ installed, path, source }`，`source` 进日志，便于定位漏检。
- WorkBuddy Windows 检测路径补：`%LOCALAPPDATA%\Programs\WorkBuddy\WorkBuddy.exe`、`%LOCALAPPDATA%\Programs\WorkBuddy\versions\*\WorkBuddy-app.exe`、配置里的 `executablePath`。

## 4. 上报与刷新链路

1. 设备生成投影 → 放进注册帧/设备档案的 `app.invoke` spec（`ws_client.dart` 现有 `capabilitySpecs` 通道不变）。
2. **刷新即上报**：
   - worker：每 5 分钟拉账号清单（`cli.dart:936-945`，已有），rev 变化即 `refreshRegistration()`；安装态变化由 `app_state` 监听触发同样刷新。
   - 主终端：应用目录/配置/订阅变化后防抖 `refreshRegistration()`（a6eb0a4 已有）。
   - 服务端新增 `capability_rev` 比较：投影内容无变化时不重复写库；`reportedAt` 仅在内容变化时更新。
3. 服务端落库保存完整投影（新增列或复用 `capability_specs_json`，按现有 JSON 列存）；下发设备名册时原样透传。
4. 主终端 `ChatDeviceStatus.tryParse` 解析 `apps` / `fallbackEngine` / `reportedAt`。

## 5. 服务端：只校验形状与预算

`lg-server/src/capability_specs.ts`：

- 删除按账号清单/业务规则对 `app.invoke` 子动作的过滤与「只保留 12 条」截断。
- 改为结构校验：`apps[].status` 必须在枚举内；`appId`/`actionId` 非空且去重；`parameters` 为对象。
- 预算策略：
  - `app.invoke` spec 总长上限提高到 8 KB（应用数量有限，按目录规模估算远低于此值）。
  - 超限时先压缩各动作 `description`，再压 `apps[].detail`；**绝不删除应用条目**，`fallbackEngine` 最后才压缩。
  - `description` 仍是 ≤240 字的紧凑索引，由设备端从投影生成。
- 派发校验（`room.ts:7680`）改为读目标设备投影：`args.app` 必须存在于 `apps` 且 `status == ready`（或命中 `fallbackEngine`），且 `args.action` 在该应用 `actions` 内；否则拒绝并返回对应 `status` 文案。
- `user_apps` 语义修正见 §6。

## 6. 账号启用清单语义修正

现状问题：`AppConfigSyncService.syncAll()` 把目录里所有未配置应用都上传 `enabled=false`（12-20 留下的 `workbuddy.enabled=false` 就是这么来的），worker 再按它把动作删掉。

新语义：

- **缺省 = 启用**：`user_apps` 没有该行或 `enabled=1` 都算启用；只有用户主动停用才写 `enabled=0`。
- 主终端 `AppConfigSyncService`：不再为「从未配置过」的应用上传 `false`；「配置即启用」只在用户保存了配置/显式开启时上传 `true`；用户主动停用才上传 `false`。
- 服务端一次性迁移（全量升级后执行）：清掉历史自动写入的停用行，例如 `DELETE FROM user_apps WHERE enabled = 0 AND (config_json IS NULL OR config_json IN ('','{}'))`；保留带真实配置的停用行（那是用户主动停用）。
- worker `AppInvokeService` 执行前校验同步改成「缺省允许、显式停用拒绝」；`shouldFailOpen` 保留（清单拉不到时按全部启用）。

## 7. 主终端 / 客户端：只消费投影

1. `core/chat_core` / `core/app_kit/models/chat_models.dart`：`ChatCapabilitySpec` 增加 `apps`、`fallbackEngine`、`reportVersion`、`reportedAt`（解析 + 序列化 + 测试）。
2. `complex_task_readiness.dart`：
   - 就绪判定改为读投影：有任一 `status == ready` 的应用，或 `fallbackEngine.enabled`；
   - `dialogDisabled` 仍有独立原因；`noSessionAction` / `disabledByAccount` / `notInstalled` 等直接对应到已有枚举或新增枚举，文案直接取状态。
3. `topics_page.dart`：
   - 分身 → 智能应用树直接用 `projection.apps.where(kind == smart)` 渲染，去掉 `sessionApps` 反推；
   - `+` 可用条件：`status == ready`；禁用时悬停/点击原因由 `status + detail` 直接给，不再判断「账号是否订阅」；
   - 新建会话表单：候选 = `ready` 应用 +（可选）`fallbackEngine`；`dialog` 永远排最后且需要显式选择，不参与默认名称生成（名称仍用 `应用 · 工程`，`dialog` 时显示「默认对话 · 工程」）；
   - `_orderedAppIds` / `_pinnedAppId` 保留防抖保护，但不再承担“修正默认对话”的职责。
4. `chat_page.dart` / 终端页 / 详情弹窗：身份行继续展示「分身 · 应用 · 会话」，就绪原因改为读投影状态（见已落地的身份行改造）。
5. 日志：`SatDialog` 现有名册日志改为直接打印投影摘要（每个 app 的 status/detail），保留排障价值。

## 8. 改动清单

| 仓 | 文件 | 改动 |
| --- | --- | --- |
| LGroup | `core/app_core/lib/src/app_projection.dart`（新增） | 投影模型 + 生成器 + 状态判定 |
| LGroup | `core/app_core/lib/src/install_probe.dart`（新增） | 统一安装探测 |
| LGroup | `core/app_core/lib/src/catalog.dart` / 快照 | WorkBuddy 等检测路径补版本子目录 |
| LGroup | `core/chat_core/lib/src/chat_models.dart` | `ChatCapabilitySpec` 新字段解析/序列化 |
| LGroup | `core/app_kit/.../bot_capabilities.dart` | 改用投影生成器；删本地过滤/排序 |
| LGroup | `core/app_kit/.../complex_task_readiness.dart` | 就绪/原因改读投影 |
| LGroup | `core/app_kit/.../app_config_sync_service.dart` | 只上传显式启用/停用 |
| LGroup | `desktop/lib/screens/topics_page.dart` | 树与 `+` 改读投影状态 |
| LGroup | `desktop/lib/screens/chat_page.dart` / `terminal_platforms_page.dart` | 候选与就绪原因改读投影 |
| lg-agent-worker | `agent/lib/src/app_invoke_service.dart` | `actions()` 改用投影；执行前校验按新清单语义 |
| lg-agent-worker | `agent/lib/src/app_capability.dart` | 上报投影进 `app.invoke` |
| lg-server | `src/capability_specs.ts` | 形状校验 + 预算策略，去业务过滤/截断 |
| lg-server | `src/room.ts` | 派发校验改读投影 |
| lg-server | `src/inventory.ts` + 迁移脚本 | 缺省启用语义 + 清理历史停用行 |

## 9. 分阶段实施

- **P0（共享内核）**：`app_core` 投影模型 + 生成器 + 统一安装探测；单测覆盖状态判定顺序与 WorkBuddy 路径；同步包到 worker。
- **P1（切协议）**：`chat_core` 模型 → worker/主终端改调生成器 → 服务端形状校验与保存 → 主终端解析投影。两端同时切，不保留旧字段。
- **P2（客户端消费）**：就绪/树/`+`/表单/详情改读投影状态；`fallbackEngine` 与默认名称收口；`SatDialog` 日志切投影摘要。
- **P3（账号语义与迁移）**：`AppConfigSyncService` 修正上传语义；服务端清理历史停用行；上线后回归 mac mini + 本机两条链路。
- 每阶段跑各仓门禁：`LGroup` desktop `dart format` + `dart analyze` + 相关 `flutter test`；`core/app_core`、`core/chat_core`、`core/runtime_core` 各自 `dart test`；worker `dart analyze && dart test`；server `npm test`。

## 10. 测试与验收

**单测**

- `app_projection`：六种 status 的判定顺序；`detail` 内容；`fallbackEngine` 开关；普通应用 `notSmart` 仍带动作。
- `install_probe`：`executablePath` 优先；版本子目录通配；非系统盘安装（D 盘 WorkBuddy）；未安装回落。
- 服务端：超长预算只压缩描述不丢应用；非法 status 拒绝；派发按投影校验拒绝 `disabledByAccount`/`notInstalled`。
- 客户端：`ChatCapabilitySpec` 新字段往返；就绪枚举与 status 映射；`+` 仅 `ready` 可点；表单候选排序；默认名称不再落空。

**端到端验收（全量升级后）**

1. 本机（WorkBuddy 装在 D 盘）：设备档案 `workbuddy.status == ready`，树上 `+` 可点，新建会话名「WorkBuddy · 工程」，顶部身份行显示「本机 · WorkBuddy · 会话名」。
2. 账号停用 WorkBuddy 后：5 分钟内（或目录变化即刻）投影变为 `disabledByAccount`，`+` 灰且点击直接显示「账号已停用」，提供前往「应用」页入口。
3. mac mini 未安装某应用：`notInstalled`；旧版 worker 平台不支持：`unsupportedPlatform`。
4. `dialog.defaultEngine.enabled=false`：`fallbackEngine` 不出现，就绪原因显示「默认对话已关闭」。
5. 全部升级后日志 `SatDialog` 不再出现「已安装却无动作」的悬空状态，状态可在投影中一一对应。

## 11. 风险与边界

- **安全不降级**：账号白名单仍在执行端 `invoke` 与派发前校验强制生效；上报只是把「停用」从删除改成显式状态。
- **提示词预算**：`app.invoke` 的描述仍按现有 240 字紧凑索引生成，模型可见范围不因新增字段膨胀；投影只给协议与 UI。
- **数据量**：应用目录约十余个、单应用动作有限，投影 8 KB 上限有充足余量；超限兜底是压描述不丢条目。
- **全量升级窗口**：协议直接切 v2，旧客户端/旧服务端/旧 worker 混跑会解析不到 `apps`；发布顺序建议 服务端先发（兼容解析未知字段）→ worker 与主终端同批升级，灰度期间在服务端对缺 `reportVersion` 的旧设备显式标灰「需要升级分身」，不静默。
