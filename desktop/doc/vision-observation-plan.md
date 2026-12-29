# 千里眼观测层方案（观测点 / 指标 / 日历调度）

> 状态：方案（2026-12-21 定稿，2026-12-21 修订「大盘即千里眼视图」）；
> P0–P2 已实施；P3 的插件 `vision.points` 契约、宿主装配与大盘观测点网格
> 已实施（不建独立千里眼页面）；P4 未实施。
>
> 已实施：`packages/calendar_core`、`packages/vision_core`、常驻
> `VisionService`（按点调度 / 需求判定 / 退避 / 本机缓存）、数据大盘接入、
> 法定工作日内置观测点与数据源、首页多指标弹窗、桌面主终端执行门禁、
> 法定节假日数据包客户端分发（ETag / checksum / Ed25519 / 覆盖期校验 /
> 原子写回 / 失败退避）、日历更新事件接线，以及服务端自动入库与分发端点
> （`/api/calendar/ingest` 从上游自动入库，`/api/calendar/cn-workdays`、`/api/calendar/pubkey` 分发；手工发布已下线）。
> 未实施：opencode 指标采集搬回插件侧、账号级结果集云同步、
> 移动端/分身只读页、日历规则编辑 UI。
>
>
> 定位：**数据大盘**是展示面，**千里眼**是观测层。数据大盘即千里眼在 UI 层
> 的展示宿主：所有已注册有效观测点按「格子 = 观测点」聚合展示，不另建独立
> 千里眼页面；面板管理保留为观测点/面板的注册入口。内部模块 id 继续用
> `dashboard`，界面叫法与内部名分离，避免无谓迁移。
>
> 关系：本文承接 [`reminder-center-inbox-redesign.md`](./reminder-center-inbox-redesign.md)
> §3.1 的「千里眼（观测层）契约」，并取代 [`data-dashboard-plan.md`](./data-dashboard-plan.md)
> 中「面板即采集器、插件提供卡片」的后续演进方向。规则与提醒仍归提醒中心。

---

## 1. 目标与非目标

### 1.1 目标

- 观测点是**纯数据单位**：声明、采集、新鲜度、生命周期的单位，输出 1..N 个指标。
- 插件/工具体只注册观测点与指标，**不提供卡片、`ui.json` 或任何 View**。
- 千里眼在桌面主终端常驻，统一调度、统一执行队列、统一缓存；最小化到托盘后照常采集。
- 周期支持固定间隔、每天时刻、日历规则（精确到分钟）与手动；插件给默认值，并可声明用户能否修改。
- 法定工作日作为内置数据能力，支持日历规则；工作日本身以只读观测点形式出现在网格第一格。
- 账号级结果集写云端，换设备后可直接复用未过期缓存；移动主终端与分身只读结果，不执行观测。
- 规则只消费指标，不直接访问数据源；指标新鲜度、严重度与阈值语义在观测点/宿主统一。

### 1.2 非目标

- 不把千里眼做成通用日历应用；日历只提供重复规则、日期计算和月网格原语。
- 不允许插件在千里眼里渲染自定义 Widget/DSL 卡片。
- 移动主终端、分身不注册观测执行器，不在本地评估规则。
- v1 不开放任意 cron 字符串；日历规则使用结构化字段。
- 不保证桌面主终端完全退出后继续采集；该场景需要后续下沉到常驻 daemon/worker。
- 不在账号缓存里同步原始 HTML、大文件、凭据类数据。

---

## 2. 术语与分层

| 概念 | 职责 | 归属 |
| --- | --- | --- |
| **观测点 ObservationPoint** | 注册、采集、新鲜度、生命周期的单位；输出 1..N 个指标 | 插件 / 内置能力 |
| **指标 Metric** | 一个可判定、可绑定规则的值 | 观测点声明 |
| **规则 Rule** | 对某个指标做比较、持续、恢复与投递 | 用户 / 预设 |
| **结果集 ObservationSnapshot** | 一次采集产出的点级样本，缓存与同步的单位 | 千里眼服务 |
| **工作日本地数据 WorkdayCalendar** | 法定节假日、调休与工作日判定 | 宿主内置服务 |
| **视图 View** | 网格怎么画、主指标怎么选、弹窗怎么排 | 千里眼宿主，不属于数据模型 |

「观测源」不作为独立数据层：多个观测点如果共用同一个采集动作，宿主可以在运行时合并请求，
但它们仍然是独立观测点、独立周期、独立新鲜度。

### 2.1 不变量

1. **同一个观测点内的所有指标共享同一次采集、同一时间戳、同一新鲜度、同一失败语义。**
   不满足就拆成两个观测点。
2. 规则绑定指标，不绑定观测点；网格格子绑定观测点，不绑定规则。
3. 插件只声明数据与元数据；展示由千里眼统一渲染。
4. 只有**桌面主终端**执行观测、评估规则、写结果；移动主终端与分身只读。
5. 日历规则统一按 `Asia/Shanghai`（北京时间）计算，不跟随设备时区。
6. 账号缓存只同步非敏感、紧凑的结果集；原始内容与凭据默认只留本机。

---

## 3. 数据模型

### 3.1 观测点

```text
ObservationPoint {
  id                 全局唯一，插件命名空间内，如 opencode.quota
  title
  owner              plugin id / builtin
  description
  mode               pull | push
  schedule           见 §4.1
  scheduleEditable   none | range | free
  scheduleBounds     minInterval / maxInterval（range 时生效）
  timeout
  stalenessTtl       超过该时长标记 stale
  stalePolicy        block | warn | allow
  cost               low | normal | high（额度/流量预算用）
  exposure           local | remote（默认 local）
  execution          primary（当前固定为桌面主终端）
  resultScope        account | device
  cache              cacheScope / ttl / sensitive
  primaryMetricId    首页格子默认展示的指标；为空时取 metrics 第一项
  metrics            1..N
  builtin            bool
  removable          内置点为 false
}
```

id 规则：

- 观测点 id 必须全局唯一，建议 `<插件命名空间>.<对象>`，例如 `opencode.quota`、`system.info`；
- 指标 id 只在观测点内唯一，全局地址为 `<pointId>.<metricId>`，例如
  `opencode.quota.rolling.usedPercent`；
- 不要把面板 id 当观测点 id；面板只是宿主布局条目；
- 观测点重命名视为破坏性变更，规则按 id 保留并标记「来源已移除」。

### 3.2 指标

```text
MetricDescriptor {
  id              点内唯一
  label
  kind            number | bool | enum | text
  role            gauge | state | event | display
  unit
  range           [min, max]（number）
  polarity        higherIsWorse | lowerIsWorse | neutral
  precision
  bands           默认严重度分档
  valueLabels     enum/bool 的显示映射
  ruleable        false 时只展示，不参与规则
  primary         可选，等价于观测点 primaryMetricId 的点内标记
}
```

`role` 的用途：

| role | 含义 | 是否进规则 |
| --- | --- | --- |
| `gauge` | 连续数值，有阈值语义 | 是 |
| `state` | 枚举/布尔状态 | 是 |
| `event` | 发生次数/最近发生时间 | 是（边沿） |
| `display` | 纯展示值，如座右铭、播放进度 | 否 |

严重度约定：

- 采集器只报原始值、文本和错误，不自己算 `warning/error`；
- 宿主按 `bands` 统一计算 `severity`，规则、卡片、CLI 共用同一份口径；
- `bands` 示例：

```json
[
  { "at": 80, "severity": "warning" },
  { "at": 100, "severity": "critical" }
]
```

- 枚举/布尔指标用 `valueLabels` + `severityByValue` 表达，例如
  `{ "stopped": "critical", "running": "ok" }`。

### 3.3 结果集

结果集是**观测点级**的，不是指标级：

```json
{
  "schemaVersion": 1,
  "pointId": "opencode.quota",
  "observedAt": "2026-12-21T09:15:00+08:00",
  "freshness": "fresh",
  "error": null,
  "producerTerminalId": "desktop-primary-1",
  "checksum": "sha256:...",
  "metrics": {
    "rolling.usedPercent": { "value": 72.5 },
    "weekly.usedPercent": { "value": 41.0 },
    "monthly.usedPercent": { "value": 18.3 }
  }
}
```

- `freshness`：`fresh | stale | error | unsupported`，与严重度分开；
- 一次失败是整点失败，不能出现「一个指标还在、另一个已经断了」；
- 指标值只放结果，不放描述；描述来自 `MetricDescriptor`；
- 账号缓存里只存结果集，不存原始响应。

### 3.4 规则

```text
Rule {
  id
  pointId
  metricId
  comparator          > >= < <= == !=
  threshold           数值或枚举值
  sustain             持续满足多久才触发（可选）
  rearm               回落到什么条件后重新武装
  delivery            轻提示 / 确认弹窗 / 托盘 / 系统通知 / 静默
  origin              preset | user
  enabled
  timezone            Asia/Shanghai（固定）
}
```

- v1 规则只绑定**一个指标**，组合条件以后再加；
- 规则不访问数据源、不自己发请求；采集、缓存、重试、健康度都归千里眼；
- 指标 `ruleable=false` 时不能建规则；
- 默认分档 `bands` 与预设规则分开：`bands` 影响展示与默认严重度，`presetRules` 物化为
  `origin=preset` 的规则；用户删除后不自动复活。

---

## 4. 周期与日历

### 4.1 周期联合类型

v1 支持四种：

```text
interval   固定间隔，如 30s / 15m / 2h
daily      每天固定时刻，如 ["09:15", "18:00"]
calendar   日历规则，精确到分钟
manual     只在手动刷新或规则首次启用时采集
```

声明示例：

```json
{
  "schedule": {
    "kind": "calendar",
    "time": "09:15",
    "weekdays": [1, 2, 3, 4, 5],
    "timezone": "Asia/Shanghai",
    "calendar": "cn-workday"
  },
  "scheduleEditable": {
    "mode": "range",
    "minSeconds": 300,
    "maxSeconds": 86400
  }
}
```

`calendar` 支持字段：

| 字段 | 说明 |
| --- | --- |
| `time` | `"09:15"` 或数组；分钟级 |
| `weekdays` | 1–7 |
| `daysOfMonth` | `[1, 15]` |
| `months` | 可选，限制月份 |
| `timezone` | 固定 `Asia/Shanghai` |
| `calendar` | `cn-workday` 或 `null` |
| `exceptions` | `skip` / `extra` 日期，处理临时调休或某天不拉 |

不使用任意 cron 字符串：结构化模型可校验、可预览下一次触发时间，插件市场也能安全解析。

### 4.2 可改性与覆盖

- `none`：插件锁定，用户只能看；
- `range`：用户只能在 `minSeconds`–`maxSeconds` 内改，适合消耗额度的观测点；
- `free`：用户自由改，宿主仍保留最小间隔保护。

约定：

- 插件默认值与用户覆盖值分开存；
- 插件升级只更新默认值，不覆盖用户已保存的覆盖值；
- 用户点「恢复默认」才回到插件值；
- 用户覆盖值随账号同步（见 §6）；
- 宿主校验 `schedule` 不慢于 `stalenessTtl`，过慢时提示会频繁「观察中断」。

### 4.3 调度语义

- `interval` 从「上次开始采集」起算，不从上一次完成起算；
- 同一观测点上一次还没结束又到点时，跳过并合并，不排请求队列；
- `daily` / `calendar` 只认下一次未来时刻，错过的历史时刻不补跑；
- 手动刷新后，`interval` 点重置下一次时间，`daily` / `calendar` 点不改变原有下一次时刻；
- 固定间隔加小抖动，避免多个点整点同时发出；精确时刻不加或只加几秒；
- 日历规则的 `nextOccurrence` 必须检查节假日数据覆盖范围；覆盖不到时标记
  「日历数据未覆盖」，不猜测。

### 4.4 法定工作日数据

国内法定节假日没有稳定的官方 JSON API，通常是国务院公告。采用「官方公告 → LGroup
整理为带版本的数据包 → 客户端拉镜像」的链路，不让每台设备直连官网：

```text
官方公告（国务院办公厅）
  → holiday-cn 开源数据集（年度 JSON）
  → LGroup 服务端自动入库：抓取 → 转换 → 校验 → 签名 → 发布（每日 cron）
  → 客户端每周检查（ETag / If-None-Match，未变化不下载）
  → 校验通过后原子替换；旧数据保留到新数据可用
  → 离线时使用内置兜底表
```

约定：

- **服务端镜像自动入库**，不再人工上传：统一流水线见 `lg-server/doc/observation-dataset-ingest.md`
  （`src/observation_ingest.ts` 通用框架 + `src/calendar_ingest.ts` 数据集描述符）；
  上游 `NateScarlet/holiday-cn` 只是数据源，客户端仍只连本项目服务端。
- 覆盖范围至少「今年 + 明年」；明年安排通常 11–12 月公布，次年文件出现后自动纳入；
- 签名密钥统一在管理台「密钥」页生成（服务端 D1 `signing_keys`），客户端固定公钥验签；
- 数据更新后发出 `calendar.data.updated`，所有日历规则重算下一次触发；
- `WorkdayCalendarService` 是宿主内置纯 Dart 服务，规则引擎直接消费 `HolidayDataSet`；
- 同时注册内置观测点 `builtin.workday.calendar`：
  - 固定网格第一格；
  - 标记「内置」，不可删除；建议不可停用；
  - 指标：`dataVersion`、`coverageEnd`、`today.isWorkday`、`nextHoliday`；
  - 这个点只是数据服务的状态出口，不是日历规则的取数通道。
- 配 `calendar: cn-workday` 时校验时区为 `Asia/Shanghai`，否则数据与规则语义不一致。

### 4.5 时区

- 固定 `Asia/Shanghai`，存储 IANA 名称，不用「北京时间」字符串；
- 界面统一标「北京时间」，不跟随设备时区；
- 移动端展示时如需换算，只做展示换算，执行仍按规则时区；
- 中国无夏令时，固定时区避免 DST 边界问题。

---

## 5. 调度与执行

### 5.1 常驻千里眼服务

千里眼服务挂在应用组合根，不挂在数据大盘页面：

```text
VisionService
  ├─ 观测点注册表
  ├─ 单一 tick 扫描：按每个点的 nextDueAt 分发
  ├─ 执行队列：全局并发上限、在途去重、同动作合并
  ├─ 失败退避与预算
  ├─ 结果集缓存（本机 + 账号）
  └─ 快照通知：网格、弹窗、规则、CLI 只读
```

- 在任务中心注册一个常驻 job `vision:service`，扫描间隔 5–15 秒，满足分钟级精度；
- 常驻 job `record: false`，不把每次成功刷新写进任务中心；
- 需求判定：

```text
需要采集 = 首页/弹窗可见 ∪ 有启用的规则 ∪ 手动刷新中
```

- 规则启用必须把观测点钉住，页面切走、窗口最小化都不能停；
- 同一动作被多个观测点引用时合并为一次请求，再分发结果；
- 全局并发建议 2–4，单点单次在途去重；
- 失败按点做指数退避，连续失败降频并标 `error`，恢复后回到正常周期；
- 请求预算在服务层做：每分钟上限、单点最小间隔、全局「省额度模式」；
- 推送型数据源不进 `nextDueAt` 扫描，由服务去抖合并，规则按边沿判定。

### 5.2 执行端与读取端

| 角色 | 调度/采集 | 规则评估 | 结果写入 | 读取 |
| --- | --- | --- | --- | --- |
| 桌面主终端 | 是 | 是 | 账号云缓存 | 本机缓存 |
| 移动主终端 | 否 | 否 | 否 | 账号云缓存 |
| 分身/无头 agent | 否 | 否 | 否 | 账号云缓存 |

- 执行端只认**桌面主终端**，移动主终端不参与观测；
- 如果账号可能出现两台桌面主终端，仍按现有控制权租约（`control_lease`）由持有者执行；
  控制权交接后，新执行端按结果集的 `observedAt` 与周期重算 `nextDueAt`，不立即全量重拉；
- 服务端写入按角色校验：只接受桌面主终端（且持有控制权）的结果，移动端与分身只读；
- 移动端/分身不实例化调度器、不评估规则；界面标注「来自桌面主终端 / 最后更新时间」；
- 移动端手动刷新不直接采集：做成「请求桌面主终端刷新」，桌面离线时置灰；
- 桌面主终端离线时，移动端显示过期缓存与「观察中断」，规则不触发；是否以后增加
  常驻 daemon 兜底，另行评审。

### 5.3 最小化、托盘与休眠

- 服务使用普通 `Timer` 或任务中心常驻 job，不依赖 `Ticker` / `addPostFrameCallback`；
- 最小化到托盘、切分区、关闭页面都不停止服务；
- 最小化期间 UI 不重建，但规则评估与缓存更新照常；
- 系统休眠恢复后，每个点只补采一次并重置下一次时间，不补跑所有漏掉的周期；
- 可用墙钟跳变判断休眠/唤醒（本次 tick 与上次相差远大于 tick 间隔），不分别接平台事件；
- 应用完全退出后不采集，这是当前边界。

### 5.4 与任务中心

- 常驻 job 成功不写记录；
- 观测点从正常转为持续失败、或从失败恢复时，按状态边沿写一条记录；
- 手动刷新可以写记录，用户能回看；
- 千里眼服务的健康状态（在途数、失败点数、下次触发）可以在任务中心/千里眼页展示。

---

## 6. 缓存与账号同步

### 6.1 缓存策略

观测点声明：

```text
cacheScope     none | device | account
cacheTtlSeconds
stalePolicy    block | warn | allow
sensitive      bool
```

- `device`：CPU、IP、本机进程等，只留本机；
- `account`：节假日数据、账号额度、网页抓取结果等，同账号设备共用；
- `none`：不缓存，仅当前会话可用；
- `sensitive=true` 默认不进账号同步；
- 账号缓存只同步结果集，不同步原始响应。

### 6.2 账号结果集

```text
{
  pointId, schemaVersion, fetchedAt, expiresAt,
  etag, producerTerminalId, checksum, payload
}
```

- 单条建议上限 64 KB；超过上限的观测点只能 `cacheScope=device`；
- 原始 HTML、附件、凭据类数据一律不同步；
- 服务端校验写入者角色，桌面主终端（持有控制权）可写，移动端/分身只读；
- 新设备启动流程：
  1. 先读账号缓存；
  2. 未过期 → 标记 fresh，按 `fetchedAt` 与周期算下一次，不立即重拉；
  3. 已过期 → 由执行端拿采集租约去拉，其他设备先用旧缓存；
  4. 拉取失败 → 按 `stalePolicy` 处理；日历数据可 `allow`，额度类建议 `warn`/`block`。
- 采集租约用短 TTL 的 `leaseOwner / leaseExpiresAt` 存在同步元数据里；没有服务端原子操作时
  退化为「缓存新鲜就不拉 + LWW」，一周一次的数据重复拉一两次可以接受。
- 控制权交接时，新执行端直接复用未过期缓存，不重置 `fetchedAt`。

### 6.3 推送型数据

- 高频推送（音乐进度、系统实时采样）不进定时调度；
- 服务做去抖与合并，只保留最新结果；
- `role=display` 的推送值不进规则；
- 需要规则的高频值，按事件边沿判定，不轮询。

---

## 7. 插件注册契约

### 7.1 manifest

插件在 manifest 里声明 `vision.points`，不再声明千里眼卡片：

```json
{
  "vision": {
    "points": [
      {
        "id": "opencode.quota",
        "title": "OpenCode 额度",
        "mode": "pull",
        "action": "quota.refresh",
        "schedule": { "kind": "interval", "seconds": 900 },
        "scheduleEditable": {
          "mode": "range",
          "minSeconds": 300,
          "maxSeconds": 3600
        },
        "stalenessTtlSeconds": 2700,
        "cache": {
          "scope": "account",
          "ttlSeconds": 900,
          "sensitive": false
        },
        "primaryMetricId": "rolling.usedPercent",
        "metrics": [
          {
            "id": "rolling.usedPercent",
            "label": "5 小时额度",
            "kind": "number",
            "role": "gauge",
            "unit": "%",
            "range": [0, 100],
            "polarity": "higherIsWorse",
            "bands": [
              { "at": 80, "severity": "warning" },
              { "at": 100, "severity": "critical" }
            ]
          },
          {
            "id": "weekly.usedPercent",
            "label": "本周额度",
            "kind": "number",
            "role": "gauge",
            "unit": "%",
            "range": [0, 100],
            "polarity": "higherIsWorse"
          }
        ]
      }
    ]
  }
}
```

约定：

- 插件不声明 `card` / `settings` / `display=dsl`；
- `action` 由宿主动作通道执行，返回结果集或原始值，由宿主归一化；
- 插件必须声明 `cost`、权限与 `exposure`；远程暴露默认关闭；
- 内置观测点用同一套 Dart 描述符注册，不走 manifest；
- 旧 `dashboard.panels` 保留兼容解析，迁移完成后删除。

### 7.2 网页数据观测点

「工作日 9:15 拉某个网页的某个数据」属于普通观测点：

```json
{
  "id": "example.web.metric",
  "title": "网页数据",
  "mode": "pull",
  "action": "web.fetch",
  "schedule": {
    "kind": "calendar",
    "time": "09:15",
    "weekdays": [1, 2, 3, 4, 5],
    "timezone": "Asia/Shanghai",
    "calendar": "cn-workday"
  },
  "cache": { "scope": "account", "ttlSeconds": 604800 },
  "metrics": [
    { "id": "value", "label": "数值", "kind": "number", "role": "gauge" }
  ]
}
```

具体抓取规则（URL、选择器、正则）属于插件配置，不出现在千里眼数据模型里。

---

## 8. 日历内核与共享

### 8.1 分层

| 层 | 内容 | 依赖 |
| --- | --- | --- |
| `packages/calendar_core`（纯 Dart） | 日期键、月网格、`RecurrenceRule`、`nextOccurrence`、`HolidayDataSet`、`WorkdayCalendar` 接口 | 无 Flutter |
| `packages/app_kit/lib/widgets/calendar/` | 月网格、日期装饰、星期表头、月份切换 | Flutter，app_kit 共享 |
| 业务层 | 日记日期选择与标记；千里眼规则编辑器与下次触发预览 | 各自模块 |

### 8.2 月网格复用

现有 `packages/app_kit/lib/widgets/month_calendar.dart` 是纯展示组件，只被日记侧栏使用。
抽出为共享组件：

```text
MonthGridView(
  month,
  selectedDate,
  markers: Map<String, List<CalendarMarker>>,
  onSelectDate,
  onPreviousMonth,
  onNextMonth,
)
```

- 日记传 `entry` / `reminder` 两类 marker；
- 千里眼传「今天有采集」「下次触发」等 marker；
- 网格组件不判断日记或千里眼，不做业务取数；
- 规则编辑器单独实现：星期选择、时间选择、节假日日历、下一次触发预览。

### 8.3 依赖边界

- 日记不依赖千里眼 / dashboard；
- 千里眼不依赖日记；
- `calendar_core` 不依赖 Flutter，可被 CLI、worker 复用；
- 节假日数据服务放在宿主，不放进 UI 组件。

---

## 9. 与现有代码的映射

| 现有 | 目标 | 说明 |
| --- | --- | --- |
| `DashboardPanel`（`packages/app_kit/lib/modules/dashboard/domain/dashboard_panel.dart`） | 宿主布局条目 `VisionPointConfig` | 不再由插件声明；`metricIds` 改为 `observationIds` |
| `DashboardContribution` | `VisionContribution` | 只贡献观测点，不再贡献 panels |
| `DashboardDataSource` | 观测点执行器 | `isPull` / `listenable` 留在 Flutter 适配层，不进纯 Dart 契约 |
| `DashboardMetric`（`packages/module_core/lib/src/dashboard_snapshot.dart`） | `MetricDescriptor` + `MetricSample` | 描述与值分开；补 `kind` / `role` / `freshness` / `bands` |
| `DashboardSnapshotDocument` | `VisionSnapshotDocument` | 保留 CLI 只读快照能力，版本号升级 |
| `PanelScheduler` | `VisionService` 内调度 | 去掉「面板不可见就取消」；按点 `nextDueAt` 扫描 |
| `AttentionRuleService` | 继续使用，改读结果集 | 保留 V0 指标新鲜度（`maxMetricAge` / `isRuleStale`） |
| `PanelScheduler` 的 `dashboard:refresh` | `vision:service` | 常驻 job，`record: false` |
| `PluginDashboardPanel`（`packages/plugin_core/lib/src/dashboard.dart`） | `VisionPoint` | 去掉 `card` / `settings` / DSL |
| `lib/composition/dashboard_contributions.dart` 的 opencode / 系统信息适配器 | 插件或内置观测点描述符 | opencode 指标采集搬回插件侧，宿主只留 action 通道 |
| `packages/app_kit/lib/widgets/month_calendar.dart` | 共享 `MonthGridView` | 日记与千里眼共用，marker 通用化 |
| `lib/main.dart` 的 `maxMetricAge` 注入 | 千里眼服务统一新鲜度 | 由服务按点 TTL 计算，规则只读 |

### 9.1 兼容与迁移

- 旧 `DashboardPanel` / `dashboard.panels` 保留一个迁移期：
  - 有 `dataSourceId` 的面板映射为观测点；
  - 有 `metricIds` 的映射为指标；
  - `display=dsl` 的卡片在千里眼新页面不渲染，旧数据大盘页面可暂时保留；
- 旧指标 id 做别名映射，例如 `opencode_quota.rolling.usedPercent` →
  `opencode.quota.rolling.usedPercent`，规则同步时迁移；
- 旧 `dashboard_rules.json` 的运行态由提醒中心现有迁移逻辑处理，本文不重复；
- 迁移完成后删除旧面板贡献路径，避免两套模型长期并存。

---

### 9.2 已实施落点（2026-12-21）

| 模块 | 文件 |
| --- | --- |
| 日历内核 | `packages/calendar_core/`（重复规则、北京时间、工作日、月网格） |
| 千里眼契约 | `packages/vision_core/`（观测点 / 指标 / 结果集 / 执行器） |
| 常驻采集 | `packages/app_kit/lib/modules/dashboard/application/vision_service.dart` |
| 旧数据源适配 | `packages/app_kit/lib/modules/dashboard/application/dashboard_source_executor.dart` |
| 大盘接入 | `packages/app_kit/lib/modules/dashboard/application/dashboard_service.dart` |
| 组合根 | `lib/composition/vision_catalog.dart`、`lib/main.dart` |
| 工作日数据 | `packages/app_kit/lib/services/calendar/workday_calendar_service.dart`、`workday_package_client.dart` |
| 数据包分发 | `lg-server/src/calendar.ts`（发布 / 读取 / 公钥） |
| 工作日观测点 | `packages/app_kit/lib/modules/dashboard/application/workday_calendar_source.dart` |
| 多指标展示 | `packages/app_kit/lib/modules/dashboard/presentation/cards/dashboard_metric_card.dart`、`dashboard_metrics_dialog.dart` |
| 测试 | `test/vision_service_test.dart`、`test/workday_calendar_test.dart`、`test/dashboard_metric_card_test.dart`、两个纯 Dart 包的 `test/` |

未实施部分：账号结果集云同步、移动端/分身只读页、日历规则编辑 UI。

## 10. 分阶段实施

### P0：契约与内核（已实施）

- 新建纯 Dart 包 `packages/vision_core`（命名可按仓库习惯调整）：
  - `ObservationPoint` / `MetricDescriptor` / `ObservationSnapshot` / `MetricSample`；
  - `Schedule` 联合类型与 `nextOccurrence`；
  - 新鲜度、严重度、缓存策略枚举；
  - 结果集 JSON 往返与 schemaVersion。
- `calendar_core` 先落日期计算与 `RecurrenceRule`，节假日数据接口留桩。
- 单元测试：周期边界、错过触发、手动刷新、时区固定、结果集往返。
- 门禁：纯 Dart、无 Flutter import、`dart analyze` / `dart test`。

### P1：常驻服务与设备缓存（已实施）

- `VisionService` 挂组合根；任务中心注册 `vision:service`，`record: false`；
- 按点 `nextDueAt` 扫描、全局并发、在途去重、失败退避、抖动；
- 本机结果集缓存与 `builtin.dashboard.snapshot` 兼容；
- 迁入系统信息、opencode 额度两个观测点，旧数据大盘页面继续可用；
- 需求判定：可见 ∪ 规则启用；最小化不停；
- 验收：页面切走后规则仍能取到新值；最小化 30 分钟后恢复仍是最新结果。

### P2：日历与工作日（数据服务、内置点与客户端/服务端分发均已实施）

- `WorkdayCalendarService`：数据包拉取、校验、落盘、覆盖范围检查、内置兜底
  （客户端部分已实施：`workday_package_client.dart` + 同步元数据/退避）；
- 内置观测点 `builtin.workday.calendar`，固定第一格、不可删除；
- `calendar` 周期与 `nextOccurrence` 接入调度；
- 数据更新事件触发规则重算；
- 验收：工作日 09:15 规则在节假日跳过、调休日执行；断网使用兜底数据。

### P3：插件契约与观测点网格（2026-12-21 修订：大盘即千里眼视图，已实施）

- 定位修订：不新建独立「千里眼页面」。数据大盘保留，原地成为千里眼的 UI 层：
  观测点网格在大盘页新增「格子 = 观测点」区块（主指标 + 全指标最坏严重度 +
  剩余指标弹窗）；已有观测点承接的数据源不再重复渲染旧面板卡片；注册了
  DSL 卡片的插件面板继续兼容展示。
- `vision.points` manifest 解析与校验（`plugin_core/vision_points.dart`），
  旧 `dashboard.panels` 兼容映射保留；
- 宿主装配：`vision_points_bridge.dart` 把已安装插件的观测点注册进常驻
  `VisionService`，采集动作经插件调度器执行，结果归一化为快照；
  安装/卸载后由桥接增删对应观测点；
- 面板管理（大盘管理弹窗）继续作为用户侧注册/配置入口，与插件原生声明并存；
- 未实施：opencode 指标采集搬回插件侧、规则编辑器接入指标选择与日历周期；
- 验收：插件不提供卡片也能正常显示（已实现，观测点网格不依赖卡片）；
  多指标点告警不被主指标掩盖（已实现，格子严重度取全指标最坏）；卸载插件后
  其观测点从大盘消失并停止采集（已实现并用例覆盖：
  `desktop/test/vision_points_bridge_test.dart` 覆盖注册 / 幂等 / 定义变更 /
  卸载清理 / 禁用跳过，清理只作用于桥接自己登记的条目，不误删迁移观测点）。

### P4：账号缓存与只读端（未实施）

- 账号结果集同步与写入角色校验；
- 新设备缓存优先、租约、过期降级；
- 移动主终端/分身只读页面与「请求主终端刷新」；
- 控制权交接复用缓存；
- 验收：桌面采集后，移动端登录直接看到结果，不触发本机请求；移动端不能写。

---

## 11. 测试与门禁

- `vision_core` / `calendar_core`：纯 Dart 包门禁（format / analyze / test），
  `no_flutter_import_test` 守住反向依赖；
- 周期：interval、daily、calendar、manual、跨月、跨年、调休、数据未覆盖、错过触发；
- 时区：固定 `Asia/Shanghai`，不随设备时区变化；
- 缓存：device/account、过期、stalePolicy、新设备复用、租约、大小上限、sensitive；
- 角色：移动端/分身不创建执行器；服务端拒绝非桌面主终端写入；控制权交接；
- 服务：需求判定、在途去重、并发上限、退避、最小化继续、休眠只补一次；
- 规则：沿用 `test/attention_rules_test.dart` 的新鲜度用例，补「结果集 stale 不判定」；
- UI：主指标展示、多指标角标、全指标最坏严重度、弹窗规则入口；
- 架构门禁：`lib/` 与 `packages/app_kit/lib` 不得反向依赖；纯 Dart 包不得 import Flutter。

---

## 12. 风险与待定

1. **节假日数据维护**：官方公告整理、签名、版本与覆盖范围需要长期维护；数据包发布链路
   复用现有产物/服务端通道，避免每台设备直连官网。
2. **两台桌面主终端**：如果产品允许，需要明确控制权租约下的唯一执行者与交接行为。
3. **桌面主终端离线**：当前不采集、不触发规则；是否后续用常驻 daemon 兜底另行评审。
4. **账号缓存**：服务端存储、大小、加密与访问控制需要与账号模块同步方案一起定；
   默认只同步非敏感结果集。
5. **观测点下线**：插件卸载或指标删除时，规则保留并标「来源已移除」，不静默删除用户配置。
6. **推送型指标**：v1 先支持展示与边沿规则，复杂事件流后续再评估。
7. **插件成本滥用**：`cost` 只是声明，真正的预算与限流必须由宿主服务强制执行。

---

## 13. 参考代码

- `packages/module_core/lib/src/dashboard_snapshot.dart`：现有指标、刷新结果与快照文档；
- `packages/app_kit/lib/modules/dashboard/domain/dashboard_panel.dart`：现有面板模型；
- `packages/app_kit/lib/modules/dashboard/domain/dashboard_data_source.dart`：现有数据源契约；
- `packages/app_kit/lib/modules/dashboard/application/panel_scheduler.dart`：现有刷新调度；
- `packages/app_kit/lib/modules/dashboard/application/dashboard_service.dart`：现有装配与刷新；
- `packages/app_kit/lib/modules/dashboard/application/attention_rule_service.dart`：规则评估与 V0 新鲜度；
- `lib/composition/dashboard_contributions.dart`：opencode / 系统信息宿主动配器；
- `packages/plugin_core/lib/src/dashboard.dart`：插件面板声明；
- `packages/app_kit/lib/widgets/month_calendar.dart`：现有日记月历；
- `lib/main.dart`：`maxMetricAge` 注入与组合根。
