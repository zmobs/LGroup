# 分身默认可对话能力：服务端落地实施清单

> **给执行者**：这是一份自包含任务单，只需要 `lg-server` 仓库即可完成，不需要 LGroup / lg-agent-worker 的代码。
> 目标：修掉服务端对 `app.invoke` 子动作的二次削减，并确保客户端新增的默认对话子动作 `dialog.dispatch` 能透传。
> 行号引自方案撰写时的 `lg-server/src/room.ts`，**仅供定位参考**；请按 §1 的命令先定位实际代码再改。
> 主方案见 [satellite-default-dialog-capability-plan.md](./satellite-default-dialog-capability-plan.md)；客户端已完成部分见 §7。

## 0. 任务范围与边界

| 项 | 是否要做 |
| --- | --- |
| `lg-server/src/room.ts`：`sanitizeCapabilityActions` 按「应用分组 + 可对话优先」截断 | **必做（P0）** |
| `lg-server/src/room.ts`：`sanitizeCapabilityActions` / `sanitizeCapabilitySpecs` schema 超限时压缩而非清空 | **必做（P0）** |
| `lg-server/src/room.ts`：`capabilitySpecsFor` 保持 240 字描述预算不变，确认 `dialog.dispatch` 出现在其中 | **必做（核对）** |
| 确认 `dialog.dispatch` 不被 `user_apps` 过滤、允许 `args.app = 'dialog'` | **必做（P1 配合）** |
| 新增 `sanitizeCapabilityActions` 单测（§5 共 8 条） | **必做** |
| 新增能力 id / 派发映射 / 协议变更 | **不做**（P1 采用 B 形态，复用现有 `app.invoke`；协议 v2 属 P2） |
| `inventoryStale` / 新账号默认启用智能应用 | 属 P3，已于 2026-12-24 实施（见主方案 §11） |

## 1. 执行前定位

在 `lg-server` 根目录执行，把输出记入交付回执：

```bash
grep -n "MAX_CAPABILITY_ACTION_COUNT\|MAX_CAPABILITY_SCHEMA_LENGTH\|sanitizeCapability" src/room.ts
grep -n "capabilitySpecsFor\|240" src/room.ts
grep -rn "user_apps\|args\.app\|allowedApp" src/ | head -40
```

方案撰写时的位置（约值）：

| 规则 | 常量 | 位置 | 后果 |
| --- | --- | --- | --- |
| 子动作条数上限 | `MAX_CAPABILITY_ACTION_COUNT = 12` | `room.ts:579`，截断约 `:9954` | 按上报顺序取前 12 条；`server_manager`（10 条）排在智能应用前时，`opencode.run` / `workbuddy.run` / `qodercn.run` / `traecli.run` / `dialog.dispatch` 会被挤掉 |
| 子动作 schema 上限 | `MAX_CAPABILITY_SCHEMA_LENGTH = 2000` | `room.ts:577`，处理约 `:9941-9945` | 超长时把 `parameters` 整个替换为 `{}`，`required: ['instruction']` 丢失 → 主终端判成 `instructionMissing` |
| 父能力 schema 超长 | 同上 | 约 `:9888` | 整条 `app.invoke` 被丢弃 → 主终端判成 `appInvokeOff` |

客户端已把带 `instruction` 的子动作稳定排到上报顺序最前，但服务端仍需按下面的策略修复，避免依赖上报顺序的脆弱性。

## 2. 现状契约（客户端实际上报内容，供构造单测）

`app.invoke` 的每个子动作形如：

```json
{
  "id": "dialog.dispatch",
  "description": "默认对话：按账号已启用的智能应用择优执行自然语言指令；未启用对话引擎时返回 noDialogEngine 与可选引擎清单。",
  "parameters": {
    "type": "object",
    "properties": {
      "instruction": { "type": "string", "description": "要执行的自然语言指令" },
      "engine": { "type": "string", "description": "可选：指定智能应用 id" }
    },
    "required": ["instruction"]
  },
  "remoteSession": true,
  "sessionResume": true,
  "projectDirectory": true
}
```

- 派发形式沿用现有协议：`actionId: 'app.invoke'`，`args: { app: 'dialog', action: 'dialog.dispatch', args: { instruction: '...', engine?: 'opencode' } }`。
- `dialog.dispatch` 由客户端**无条件追加**（不受账号 `user_apps` 过滤），仅当本机回滚开关 `dialog.defaultEngine.enabled = false` 时才不上报。
- `app.invoke` 的 `description` 首行是紧凑索引，格式 `应用动作必填参数：instruction→dialog.dispatch opencode.run …；其它必填组→…；<无必填动作列表>`，按必填参数分组、省略空括号；240 字预算内必须能看到 `dialog.dispatch` 与 `instruction`。

## 3. 必做改动（P0）

### 3.1 `sanitizeCapabilityActions`：按「应用分组 + 可对话优先」截断

总条数上限保持 12 不变，不改变对外协议。策略：

1. 按 `id` 第一段分组（`opencode.run` → `opencode`，`server_manager.env` → `server_manager`），组内、组间保持上报原顺序。
2. 优先级：`P0` = `parameters.required` 含 `'instruction'`（或 `id === 'dialog.dispatch'`，防上游 schema 已被压缩）；`P1` = `remoteSession === true`；`P2` = 其余。
3. 轮转分配：第 1 轮从每个优先级、每个应用组各取 1 条（保证每个应用都有代表、P0 优先全纳入）；第 2 轮起取各组第 2、3… 条，直到达到上限或取空。这样 `server_manager` 的 10 条不会独占预算。
4. 输出顺序仍按 `P0 → P1 → P2`，组内保持目录原顺序，便于主终端与解析模型先看到可对话动作。
5. 截断发生时打结构化日志：`totalActions` / `keptActions` / `truncatedActionIds`。

参考实现（签名按实际函数适配，纯函数无副作用）：

```ts
const DIALOG_DISPATCH_ACTION_ID = 'dialog.dispatch';
const MAX_CAPABILITY_ACTION_COUNT = 12;

type CapabilityActionLike = {
  id?: string;
  parameters?: unknown;
  remoteSession?: boolean;
  [key: string]: unknown;
};

function isPlainObject(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

function requiredKeysOf(parameters: unknown): string[] {
  if (!isPlainObject(parameters) || !Array.isArray(parameters.required)) return [];
  return parameters.required.filter((k): k is string => typeof k === 'string');
}

function priorityOf(action: CapabilityActionLike): 0 | 1 | 2 {
  if (requiredKeysOf(action.parameters).includes('instruction')) return 0;
  if (action.id === DIALOG_DISPATCH_ACTION_ID) return 0;
  if (action.remoteSession === true) return 1;
  return 2;
}

function appGroupOf(id: string): string {
  return id.split('.')[0] || id;
}

function selectCapabilityActions<T extends CapabilityActionLike>(
  actions: T[],
  limit = MAX_CAPABILITY_ACTION_COUNT,
  logTruncation?: (info: {
    totalActions: number;
    keptActions: number;
    truncatedActionIds: string[];
  }) => void,
): T[] {
  if (!Array.isArray(actions)) return [];
  if (actions.length <= limit) return actions;

  const indexed = actions.map((action, index) => ({ action, index }));
  const buckets: Array<Map<string, Array<{ action: T; index: number }>>> = [
    new Map(), new Map(), new Map(),
  ];
  for (const item of indexed) {
    const group = appGroupOf(String(item.action.id ?? ''));
    const bucket = buckets[priorityOf(item.action)];
    if (!bucket.has(group)) bucket.set(group, []);
    bucket.get(group)!.push(item);
  }

  const kept = new Set<number>();
  for (let round = 0; kept.size < limit; round++) {
    let progressed = false;
    for (const bucket of buckets) {
      for (const items of bucket.values()) {
        if (round < items.length) {
          kept.add(items[round].index);
          progressed = true;
          if (kept.size >= limit) break;
        }
      }
      if (kept.size >= limit) break;
    }
    if (!progressed) break;
  }

  const selected = indexed
    .filter((item) => kept.has(item.index))
    .sort((a, b) => {
      const p = priorityOf(a.action) - priorityOf(b.action);
      return p !== 0 ? p : a.index - b.index;
    });
  logTruncation?.({
    totalActions: actions.length,
    keptActions: selected.length,
    truncatedActionIds: indexed
      .filter((item) => !kept.has(item.index))
      .map((item) => String(item.action.id ?? '')),
  });
  return selected.map((item) => item.action);
}
```

### 3.2 `sanitizeCapabilityActions` / `sanitizeCapabilitySpecs`：schema 超限时压缩而非清空

`MAX_CAPABILITY_SCHEMA_LENGTH = 2000` 适用两处：子动作 `parameters`，以及父能力 `app.invoke` 的 `parameters`（约 `:9888`）。按序降级：

1. 先做无损紧凑 JSON（`JSON.stringify` 无缩进）。
2. 删除说明性字段：`title` / `description` / `examples` / `default` / `pattern` / `format`（顶层与每个 `properties.*`）。
3. 放宽约束：删除 `enum` / `const` / `maxLength` / `minLength` / `maximum` / `minimum` / `additionalProperties`；**保留 `required` 数组、每个 `properties` 键和每个参数的 `type`**，尤其不得删除 `required` 列出的键。
4. 仍超限时只保留 `required` 数组 + 必填键的 `{ type }`（可选属性全部移除）。
5. 只有在 `required` 本身或必填键的 `type` 就超长等极端情况下才降级为 `{}`，并打错误日志（含 `actionId` / `originalLength` / `required`）。

参考实现：

```ts
const MAX_CAPABILITY_SCHEMA_LENGTH = 2000;

function shrinkCapabilityParameters(
  parameters: unknown,
  maxLength = MAX_CAPABILITY_SCHEMA_LENGTH,
  context: { actionId?: string } = {},
  logDegraded?: (info: {
    actionId?: string;
    originalLength: number;
    required: string[];
  }) => void,
): unknown {
  if (parameters === undefined || parameters === null) return parameters;
  const originalLength = JSON.stringify(parameters).length;
  if (originalLength <= maxLength) return parameters;
  if (!isPlainObject(parameters)) return {};

  const schema: Record<string, unknown> = JSON.parse(JSON.stringify(parameters));
  const required = requiredKeysOf(schema);
  const requiredSet = new Set(required);
  const properties = isPlainObject(schema.properties) ? schema.properties : {};

  const steps: Array<() => void> = [
    // 1. 删说明性字段
    () => {
      for (const key of ['title', 'description', '$comment', 'examples', 'default']) {
        delete schema[key];
      }
      for (const prop of Object.values(properties)) {
        if (!isPlainObject(prop)) continue;
        for (const key of ['title', 'description', 'examples', 'default', 'pattern', 'format']) {
          delete prop[key];
        }
      }
    },
    // 2. 放宽约束、精简可选属性；必填键只删约束不删键、不改 type
    () => {
      for (const [name, prop] of Object.entries(properties)) {
        if (!isPlainObject(prop)) continue;
        if (requiredSet.has(name)) {
          for (const key of ['enum', 'const', 'maxLength', 'minLength', 'maximum', 'minimum']) {
            delete prop[key];
          }
        } else {
          properties[name] = { type: prop.type };
        }
      }
      delete schema.additionalProperties;
    },
    // 3. 极端压缩：只留 required 与必填键的 type
    () => {
      const minimal: Record<string, unknown> = {};
      for (const name of required) {
        const prop = isPlainObject(properties[name]) ? properties[name] : null;
        minimal[name] = { type: isPlainObject(prop) ? prop.type : 'string' };
      }
      for (const key of Object.keys(schema)) delete schema[key];
      schema.type = 'object';
      schema.properties = minimal;
      schema.required = required;
    },
  ];

  for (const step of steps) {
    step();
    if (JSON.stringify(schema).length <= maxLength) return schema;
  }
  logDegraded?.({ actionId: context.actionId, originalLength, required });
  return {};
}
```

> 父能力 `app.invoke` 的 `parameters` 里含 `actions` 数组；对它调用同样的降级函数时，`required` 通常是 `['app', 'action', 'args']`，绝不能把 `actions` 清空成 `{}` 之外导致主终端判 `actionSpecsMissing`。应先做步骤 1/2/3，只有极端情况才降级，并打日志。

### 3.3 `capabilitySpecsFor`：确认 240 字描述预算不变

- 描述字段仍按 240 字截断投给解析模型，**不要扩大预算**（客户端已压缩紧凑索引适配该预算）。
- 确认 `app.invoke` 的 `description` 前 240 字同时包含 `dialog.dispatch` 与 `instruction`（示例格式见 §2）。不要按旧格式假设每个动作都是 `id(required)`。

## 4. P1 配合确认（含 P1 收口后新增项）

1. **不要按 `user_apps` 过滤 `dialog.dispatch`**：`sanitizeCapabilitySpecs` / `sanitizeCapabilityActions` 及任何 `allowedAppIds` 校验都要放行 `app: 'dialog'` / `id: 'dialog.dispatch'`。账号清单只决定「能选哪些引擎」，不决定「有没有对话能力」。
2. **允许 `args.app = 'dialog'`**：若服务端有对 `args.app` 的枚举校验，把 `dialog` 加入允许值；不要因为它不在应用目录里就拒绝派发。
3. **保留三个会话资格标志**：`remoteSession` / `sessionResume` / `projectDirectory` 清洗时不得剥离（主终端 `complex_task_readiness.dart:isRemoteAppSessionAction` 按这三个标志 + `instruction` 判定就绪）。
4. **回滚开关是客户端本地配置，服务端无需新增开关**：`dialog.defaultEngine.enabled` 由 daemon `config.json` / `settings.set` 与 Flutter `chat/bot_capabilities.json` 控制；关闭时客户端不上报 `dialog.dispatch`，服务端**不得**从缓存或目录补发它。
5. **「一键启用对话引擎」复用现有订阅接口**：主终端 `AppCatalogStore.subscribeAndSave` → `controller.save()` 写回账号清单，服务端无需新增 API；但需确认 `user_apps` 写回后，分身端下次刷新账号清单即可看到新引擎（无需重启分身）。

## 5. 单测用例清单

在 `lg-server` 的 `sanitizeCapabilityActions` 单测文件中新增（或补齐）以下用例，签名按实际测试框架适配：

1. **动作总数 > 20 时保留智能应用动作**：构造 `server_manager.*` 10 条 + `rustdesk.*` / `deskflow.*` / `git.*` / `wrangler.*` 若干 + `opencode.run` / `workbuddy.run` / `dialog.dispatch` 等带 `instruction` 动作，断言清洗结果包含全部带 `instruction` 的动作且长度 ≤ 12，且 `dialog.dispatch` 排在最前。
2. **单个应用不独占预算**：同一应用 10 条 P2 动作 + 其他 4 个应用各 1 条，断言其他 4 个应用各至少保留 1 条代表动作，且总长 ≤ 12。
3. **schema 超 2000 字符时保留 required**：构造 `parameters` 含大量 `description` 与必填 `instruction`，断言清洗后 `parameters.required` 仍包含 `'instruction'`、`properties.instruction.type === 'string'`，且 `JSON.stringify(parameters).length <= 2000`。
4. **父能力 schema 超长时不整条丢弃**：构造超长 `app.invoke` 的 `parameters`，断言清洗后 `app.invoke` 仍存在且 `parameters.actions` 非空。
5. **默认子动作透传**：包含 `dialog.dispatch` 的清单经清洗后仍存在，且 `remoteSession` / `sessionResume` / `projectDirectory` 三个标志与 `required: ['instruction']` 均未被剥离。
6. **极端降级打日志**：必填字段自身超限（如超长 `required` 键名）时，`parameters` 降级为 `{}` 并产生错误日志（含 `actionId` / `originalLength` / `required`）。
7. **描述预算包含默认对话**：`capabilitySpecsFor` 对 `app.invoke` 产出的 `description.slice(0, 240)` 同时包含 `dialog.dispatch` 与 `instruction`，且长度预算仍为 240。
8. **账号未启用智能应用时不清空默认对话**：构造 `user_apps` 仅含 `rustdesk` 的上下文，断言上报清洗结果仍含 `dialog.dispatch`；另构造 `args.app = 'dialog'` 的派发请求，断言不被枚举校验拒绝。

## 6. 验收标准与交付回执

对应主方案 §7：

- 应用目录动作总数超过 20 条时，带 `instruction` 的智能应用动作仍在服务端下发结果里（验收 4）。
- `opencode.run` 等长 schema 动作下发后 `required` 仍包含 `instruction`（验收 5）。
- 未订阅任何智能应用的账号，其分身上报的 `dialog.dispatch` 仍能到达主终端，界面显示「未启用对话引擎 + 一键启用」而非「无可对话动作」（验收 2）。
- 账号启用 `opencode` / `workbuddy` / `qodercn` / `traecli` 后，同账号任意分身无需重启即可回到「可执行远程应用会话」（验收 3）。

**请完成后回传以下信息**（便于客户端侧核验）：

```text
lg-server 分支 / commit:
改动文件与关键行号:
§1 定位命令输出摘要:
单测命令与结果（通过/总数）:
§5 八条用例逐条结果:
是否已推送到服务端远端:
线上实测（可选）: 主终端看到的 app.invoke 子动作数、是否含 dialog.dispatch、是否仍显示「无可对话动作」
```

## 7. 风险与回滚

- 截断策略变化会让主终端看到更多/不同的子动作，需确认 `capabilitySpecsFor` 的 240 字描述预算仍按条生效（§3.3）。
- schema 压缩只删说明性字段与可选约束，**不得改变 `required` 或必填参数 `type`**，否则会导致客户端参数校验与服务端执行不一致。
- 本清单只改服务端清洗与透传，不改变写操作确认策略；`app.invoke` 仍是 `BotWritePolicy.alwaysConfirmActionIds` 红线动作。
- 回滚：恢复 `slice(0, 12)` 与 schema 清空逻辑即可；客户端 P0 的排序仍能缓解大部分截断问题。

## 8. 客户端已完成部分（本工作区，供对照）

已推送至 `origin/main`：LGroup `c9b722a`，lg-agent-worker `54ee296`。

- `lg-agent-worker/agent/lib/src/app_invoke_service.dart`、`LGroup/core/app_kit/lib/services/chat/bot_capabilities.dart`：子动作按「带 `instruction` → `remoteSession` → 其余」稳定排序；`app.invoke` 紧凑描述索引改为按必填参数分组（`应用动作必填参数：instruction→dialog.dispatch …；…`）以适配 240 字预算。
- 两端无条件追加 `dialog.dispatch` 默认子动作（`app: 'dialog'`，`instruction` 必填，带 `remoteSession` / `sessionResume` / `projectDirectory`），执行时从已订阅/已启用智能应用中择优；无引擎返回结构化 `noDialogEngine` + `engines` 清单。`app.invoke` 的 `app` / `action` 枚举与 daemon cube 描述符同步加入 `dialog` / `dialog.dispatch`。
- `LGroup/core/app_kit/lib/services/chat/complex_task_readiness.dart`：`ComplexTaskReadinessInfo` 增加 `reportedActionCount` / `dialogueActionCount` / `withoutInstructionCount`，「无可对话动作」展开为「已上报 N 个动作，其中 X 个带文本输入、Y 个无文本输入」；`dialog.dispatch` 天然满足就绪判定。
- `LGroup/desktop/lib/screens/topics_page.dart`：`dialog` / `dialog.dispatch` 显示中文名「默认对话」「默认对话（自动择优引擎）」。
- **P1 收口：回滚开关 `dialog.defaultEngine.enabled`**（方案 §9）：默认开，关闭后 `dialog.dispatch` 不上报、不执行，回到「可对话完全由账号 `user_apps` 决定」的旧行为。
  - daemon：`AgentConfig.dialogDefaultEngineEnabled`（`config.json` 顶层或 `dialog.defaultEngine.enabled` 嵌套写法，兼容 `runtimeEnabled` 风格），控制面 `settings.set` 支持 `dialogDefaultEngineEnabled`，`AppInvokeService` 门控上报与执行。
  - Flutter 分身回退：`BotCapabilitySettings.dialogDefaultEngineKey` 显式覆盖，`forceAll` 模式也尊重显式关闭；`BotCapabilities` 上报、参数 enum、校验与执行统一门控。
- **P1 收口：未启用对话引擎 + 一键启用**（方案 §7 验收 2）：`complexTaskReadinessOf` 增加 `hasDialogEngine` 维度与 `hasDialogEngineOf(apps)`，「未启用对话引擎」标签与「一键启用对话引擎」建议不改变 `isReady`；`topics_page.dart` 复杂任务表单显示提示条与「一键启用对话引擎」按钮（复用 `AppCatalogStore.subscribeAndSave`）；`terminal_platforms_page.dart` 用同一口径展示。
- 单测：`lg-agent-worker/agent/test/app_invoke_service_test.dart`、`config_test.dart`、`LGroup/desktop/test/bot_capabilities_test.dart`、`complex_task_readiness_test.dart`；daemon `dart test` 419 passed / 29 skipped，主终端相关 54 passed。
