# 远程协助插件下线 → 终端实例 extra 注册 + 应用受控调用

状态：**已实施（P0–P4 全部落地）**　日期：2026-12-12

本文记录结论与实施顺序，行号以实施前的工作区为准，仅供回溯；行号过期以代码为准。
验收：`dart analyze` 全项目无问题、`dart format` 全绿、`server npm run typecheck` 通过；
本机 `dart test` 因 MSVC 缺 Windows SDK 头文件（`crtdbg.h` / `windows.h`）在 build hook 阶段失败，
与本次改动无关，需在 CI 或完整 SDK 环境复跑。

## 0. 目标与边界

1. 删除内置「远程协助」插件：插件页卡片、页面、`/remote` 命令一起下线。
2. RustDesk 只作为**应用**存在：检测/安装留在「应用」页；调用走 `rustdesk.connect` spec，
   CLI（机器人 / 自动化）从 spec 自动生成的调用文档取参数，不写第二份文档。
3. 给终端名额（`terminal_slots`）增加通用 `extra` kv 存储，第一个 key 是 `rustdesk.id`。
4. UI：终端平台列表每个实例的操作区增加「注册信息」，填 ID 后可一键 RustDesk 连接；
   连接动作走 `AppInvocationService.invoke`，复用确认卡与 `notInstalled` 语义。
5. 统一 RustDesk ID 正则（当前 4 套互不一致）。

前置决策（见文末「待拍板」）：`extra` 注册值与设备自报值谁优先；注册入口放按钮区还是
「更多操作」菜单。下列步骤按「注册值优先、入口放按钮区」写，改决策只影响 P3。

## P0 服务端：extra 列与接口（必须先发布）

1. 新建 `server/migrations/0012_slot_extra.sql`，仿 `0008_slot_bot_identity.sql` 形式：

   ```sql
   ALTER TABLE terminal_slots ADD COLUMN extra_json TEXT NOT NULL DEFAULT '{}';
   ```

2. `server/src/slots.ts:237` 附近新增 `parseExtra(raw)`：JSON.parse 后只收 string→string，
   限制条数（16）、key（`/^[a-z0-9_.-]{1,64}$/`，建议 `<应用id>.<字段>`）、值长度（256）；
   解析失败返回 `{}`，降级风格照 `readTerminalIdentities`（`:263` 的 catch）。
3. `server/src/slots.ts:269-354` `listSlots`：SELECT 已是 `s.*`（`:271`），`extra_json` 自动带出；
   返回对象（`:318-351`）加一行 `extra: parseExtra(row['extra_json'])`。
4. `server/src/slots.ts:474-564` `updateSlot`：
   - SELECT（`:480-494`）补 `extra_json`；
   - 读取 body 的 `extra`，复用与 `parseExtra` 相同的校验（可提一个 `readExtra(body)` 返回
     `{ok, value|error}`，校验失败回 400）；按**整体替换**处理（注册表单一次性提交，低频操作）；
   - UPDATE（`:539-555`）SET 增加 `extra_json = ?`，bind 同步加一项；返回体（`:557-563`）带上 extra；
   - 权限沿用 `updateSlot` 现有 owner 校验，不新增能力。
5. `server/src/room.ts` 暂不动：`syncSlotBots`（`:1868-1884`）的 SELECT 是显式列，不读 extra；
   `device_bots.rustdesk_id`（`:2171-2178`、`:2209`、`:4822`、`:4841`）保留为设备自报值真源。

## P1 客户端：模型与解析

6. `lib/models/terminal_slot.dart:42-68` 构造函数加 `this.extra = const <String, String>{}`；
   `:70-128` 加字段 `final Map<String, String> extra`；`:130` 附近加
   `String extraValue(String key) => extra[key] ?? '';`。
7. `lib/models/terminal_slot.dart:238-313` `tryParse` 解析 `value['extra']`：仅收 string→string，
   旧服务端无字段时给 `const <String, String>{}`。
8. `lib/services/chat/pairing_service.dart:456-478` `updateSlot` 增加命名参数
   `Map<String, String>? extra`，序列化进 body（`:468-475`）；不传时省略字段，兼容旧服务端。
9. 新建 `test/terminal_slot_extra_test.dart`：旧服务端无 extra、脏数据（非 Map / 非 string 值）
   忽略、`extraValue` 缺失返回空串。

## P2 应用侧承接 ID 探测（删插件的命门）

10. 把 `lib/services/plugins/remote_assist_service.dart:109-134` 的 `readLocalId` 迁到应用侧：
    推荐新建 `lib/services/apps/rustdesk_id_service.dart`，复用
    `AppManagerService.resolveExecutable`（`app_manager_service.dart:1078` 附近，全项目唯一定位入口），
    只暴露「读本机 ID」。配置路径 `remote_assist/config.json`（`remote_assist_service.dart:72-73`）
    可保留兼容或一并迁到 apps 数据目录，文档里注明。
11. `lib/services/chat/remote_bot_agent.dart` 改用新服务：import（`:23`）、构造注入（`:85`）、
    字段（`:119`）、定时器（`:218-223`）、探测方法（`:592-608`）。上报字段 `rustdeskId`
    （`:508-524`）不变，服务端 `room.ts:2171-2178` 不用改。
12. 正则统一，基准取 `room.ts:2176` 的 `^[0-9A-Za-z_.-]{4,64}$`：
    - `lib/services/apps/app_manager_service.dart:330-349` 的 `rustdesk.connect` spec：
      `:341` pattern 改为该规则，`:340` description 同步说明 ID 来源（终端实例注册 / 设备自报）；
    - `lib/services/plugins/remote_assist_service.dart:145` 的 connect 校验随之删除（文件随插件下线）；
    - `remote_assist_service.dart:121` 的 `^[0-9]{6,}$` 是**识别 RustDesk 命令输出**，不是用户输入校验，
      迁到新服务后保留；
    - `test/app_invoke_specs_test.dart:196`、`:212` 补带 `-`/`_` 的 ID 用例，确认不再被拒。

## P3 UI：注册入口与一键连接

13. `lib/screens/terminal_platforms_page.dart:1546-1842` `_InstanceTile`：
    - 构造函数（`:1547-1567`）与字段（`:1569-1591`）加 `onRegisterExtra`、
      `onRustdeskConnect`；调用点（`:1516-1535`）透传；
    - `_buildActions()`（`:1773-1842`）在已认领分支（`:1825-1834`）和本机分支（`:1784-1797`）
      都加「注册信息」按钮；新增「RustDesk 连接」，仅当 `slot.extraValue('rustdesk.id')` 非空
      且 `slot.isOnline` 时可用；
    - 注册弹窗新建 `lib/widgets/terminal_extra_dialog.dart`：动手前先读 `doc/ui-conventions.md`，
      二次确认走 `showAppConfirm`，轻提示走 `app_feedback`；表单只填 `rustdesk.id`，校验同 P2 正则；
      保存调 `_pairing`（`:205-206`）的 `updateSlot(..., extra: {'rustdesk.id': id})`；
    - 连接动作调 `AppInvocationService.invoke`：由页面构造参数注入（参照 `service` 的注入方式
      `:131`、`:205-206`），或 `AppScope.maybeOf(context)` 取 `appInvocation`
      （`lib/composition/app_scope.dart:60-63`）；从 catalog 取 `rustdesk` 应用与
      `rustdesk.connect` spec，参数 `{'peerId': id}`。
14. 数据优先级：UI 展示与连接均用 `slot.extraValue('rustdesk.id')`，自报值只作为注册表单的预填。
15. 测试：`test/terminal_platforms_page` 相关_TEST 补「有/无 extra 时按钮可用性」与
    「保存后回调参数」；不真实起进程，用注入的假 `AppInvocationService`。

## P4 删除插件与清理引用

16. `lib/services/plugins/plugin_descriptor.dart:89-95` 删 `remote_assist` descriptor。
17. `lib/composition/plugin_registry.dart:10` 删 import；`:56-62` 删 AppPlugin 条目。
18. 删除 `lib/screens/remote_assist_page.dart` 整个文件。
19. `lib/screens/chat_page.dart`：删 import（`:36`）、`_handleLocalCommand`（`:821-839`）与
    调用点（`:858`）、`_openRemoteAssist`（`:841-853`）；`:2457` hintText 去掉「/remote 打开远程协助」。
20. `lib/services/plugins/remote_assist_service.dart`：P2 迁走 `readLocalId` 后删除整个文件；
    其 `connect`/`launchHost`/配置读写不再有调用方。
21. `tool/architecture_guard.dart:74` 删 baseline 条目；按扫描提示下调 `layerDirectionBaseline`
    （`:69`，AGENTS.md 要求修完存量不要留虚高基线）。
22. 文档同步：
    - `doc/apps-capability-plan.md:123`「AppsPage 与 RemoteAssistService 各自…」改为只讲 AppsPage；
      `:208`「UI 与远程协助共用同一实例」改为「UI 与常驻代理共用同一实例」；
    - `doc/architecture.md:197`「远程协助与受控调用都复用它」改为「ID 探测与受控调用都复用它」；
    - `doc/chat-core-ipc-plan.md:263` 从页面清单里去掉 `RemoteAssistPage`；
    - `doc/dual-artifact-design.md:189` 的 `"app": "remote_assist"` 是旧示例，核对上下文后决定改写或删除；
    - `doc/README.md` 索引登记本文（放在 `apps-capability-plan.md` 一行附近）。

## P5 验收与发布顺序

23. 质量门禁：`./tool/check.ps1`（format + analyze + test）；服务端 `cd server && npm run typecheck`。
    本机如受 MSVC/Windows SDK 问题阻断 `flutter test`，至少保证 `dart format` / `dart analyze` /
    `npm run typecheck` 通过，并在交付说明里写明未跑的部分。
24. 发布顺序：**先服务端执行 0012 迁移并发布，再发新客户端**。旧服务端 + 新客户端时 extra 为空，
    注册入口应禁用并提示服务端未升级；新服务端 + 旧客户端忽略 extra 字段，不会崩。
25. 回归清单：① 机器人 / 自动化 `app.invoke(rustdesk, rustdesk.connect)` 正常，未安装返回
    `notInstalled`；② 设备名册仍有 `rustdeskId`（自报链路未断）；③ 终端实例注册 ID 后按钮可用，
    点击弹出确认卡再启动 RustDesk；④ 插件页不再有「远程协助」卡片；⑤ `/remote` 不再响应。

## 待拍板

- **A. extra 真源**：注册值覆盖自报值（本文采用）还是自报值写回 extra、废弃 `device_bots.rustdesk_id`？
  后者改动更大（要动 auth 注册链路 `room.ts:2171-2278`），但只有一个真源。
- **B. 注册入口位置**：按钮区（本文采用，和「派发」平级）还是 `_moreMenu()`
  （`terminal_platforms_page.dart:1686`，低频操作收进菜单，按钮更清爽）。
- **C. 是否保留一键连接**：也可以只做「注册信息」，连接继续从应用页/机器人发起，UI 改动更小。
