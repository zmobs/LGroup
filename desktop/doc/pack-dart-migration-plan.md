# InputStoryClient 打包脚本迁移到 Dart — 执行计划

> 供新会话直接接手。开始前先读本文件，再按「快速恢复上下文」检查两个仓库的当前状态。
>
> 目标：把 `ui/geo-client/tool/pack.ps1` 的打包流程迁移为 Dart 脚本，并由 DoBuilder 的「工程构建」直接调用；最终不再依赖 `.bat` / Windows PowerShell 才能启动打包。
>
> 重要前提：这只是「脚本」跨平台。交付物仍是 Windows exe，Flutter 不支持从 Linux/macOS 交叉编译 Windows，所以 CI 仍然是 Windows runner，产品本身依旧 Windows-only。

## 当前进度（2026-11-30）

- [x] **Phase 7** — `.dobuilder` 归位 + 列表构建入口（2026-11-30）。
  - InputStoryClient：`pack.dart` 主实现移到 `.dobuilder/pack.dart`；`toolDirectory()` 优先读 `DOBUILDER_PROJECT_ROOT` 拼 `ui/geo-client/tool`，原 `ui/geo-client/tool/pack.dart` 改为 re-export 转发（CLI/CI/单测 import 不变）。
  - 新增 `.dobuilder/build.json`：debug/release 的 scriptPath / arguments / workingDirectory / artifactPattern，不写指纹与打包时间。
  - `.dobuilder/` 建成独立 Dart 包（`pubspec.yaml` + `pubspec.lock`，只依赖 path），`dart pub get --offline` 生成 `.dart_tool/`（已忽略）；实测注入 `DOBUILDER_PROJECT_ROOT` 后 `toolDirectory()` 正确返回 `ui/geo-client/tool`。
  - DoBuilder：新增 `data/project_build_manifest.dart`；`ProjectRecord` 加 `buildSource`（project/local）；`ProjectRepository.touch` 打开工程时读清单并保留本机指纹（顺带修复原来 touch 丢 build 配置的问题）；`ScriptRunner` / `QuickToolsService.runScript` 支持注入 `DOBUILDER_PROJECT_ROOT`（复制父环境再覆盖，保住 PATH）；构建面板加「重置为工程打包清单」。
  - 工程列表卡片加 bolt 构建入口，按 `isConfigured` 只列已配置的 debug/release；修复 `_reloadRecordsQuietly` 不比较 build 配置导致按钮不刷新的问题。
  - 测试：新增 `test/project_build_manifest_test.dart`（6 项）、`test/project_card_build_test.dart`（2 项）；`project_build_service_test.dart` 增加工程根注入断言。

- [x] **Phase 0** — 基线：`InputStoryClient` `main@9e4ddc0a`，`pack.ps1` SHA256 `BADDD94F...7998` / 813 行，从未改动。
  - `ui/geo-client/pubspec.yaml` 的 `dev_dependencies` 增加 `path ^1.9.1` / `archive ^4.3.0` / `crypto ^3.0.7`（原已作传递依赖解析，lock 仅 3 条状态变更）。
  - 新增 `ui/geo-client/tool/pack.dart`（纯函数 + 入口骨架）与 `test/tool/pack_version_test.dart`。
  - 验证：`dart analyze tool/pack.dart test/tool/*.dart` 无问题；`flutter test test/tool/pack_version_test.dart` 5 项全过。
- [x] **Phase 1** — `pack.dart` 已实现参数解析 + 委托，未触碰 `pack.ps1`。
  - 同时支持位置参数（`debug admin` / `release creator`）、PowerShell 风格（`-Flavour/-Edition/-NoBuild/-Out/-ExpectVersion`）与 `--key=value`；`-NoBuild` + `Both` 在 Dart 层直接 exit 2。
  - `Admin`/`Both` 会先跑 `stage_seed_tree.ps1`，保持与 `startup\pack-<flavour>-<edition>.bat` 完整链路等价（否则 admin 包没有种子树）。
  - stdout/stderr 原始字节透传，退出码透传；`[pack-result]` 行与 `pack-result.json` 由 `pack.ps1` 原样产生。
  - 新增 `test/tool/pack_args_test.dart`（9 项），14 项测试全过，`dart analyze` 无问题。
  - 实测对照（两份仓库根目录均验证过 cwd 无关）：`-ExpectVersion 9.9.9`、`-NoBuild -Edition Both`、运行中客户端阻断三条错误路径，`dart run` 与直接跑 `pack.ps1` 退出码均为 2，`[pack-result]` 字段一致。
  - 未跑成功包：当前有用户正在运行 `geo_client_admin.exe`（PID 14392），ps1 会先拒绝；不杀用户进程。待其退出后用 `-Out <临时目录>` 做成功包对照（避免动现有 `dist` 包）。
- [x] **Phase 2** — 纯函数与前端校验完成，均未接入 `main`（仍走 Phase 1 委托）。
  - 新增 `ui/geo-client/tool/platform_windows.dart`：运行中客户端检测（`Get-Process` → JSON，避免中文本地化 CSV 解析）、`File.create(exclusive: true)` 锁 + 30 分钟陈旧锁判定。
  - `pack.dart` 追加：`formatDateStamp` / `normaliseGitStamp` / `readGitStamp` / `resolveOutBase` / `buildPackageName` / `SeedTreeStats` + `collectSeedTreeStats` + `validateSeedTree` / `relativeFilePaths` + `packageDllNames` + `checkPackageArtifacts` + `compareEditionDllSets` / `formatUtcIso` + `PackResult` + `emitPackResult`。
  - 新增 5 个测试文件（`pack_naming` / `pack_seed_tree` / `pack_artifacts` / `pack_result` / `platform_windows`），`test/tool` 共 48 项全过，`dart analyze` 干净。
  - 真实 build 输出只读对照：把 `pack.ps1` 的 `Test-PackageArtifacts`（行 293–432）单独 dot-source，对 Release 的 creator 与 admin 输出跑断言，Dart 与 PowerShell 的 Notes/Failures/Dlls **逐行完全一致**（creator 24 个资产文件、admin 16864 个种子树文件、两边各 6 个 dll）。对照用临时脚本已删除，未改动 `pack.ps1`。
- [x] **Phase 3** — 构建阶段迁移完成，`pack.dart` 的 `main` 仍走 Phase 1 委托（绞杀者模式，随时可回退）。
  - 新增 `ui/geo-client/tool/build_if_changed.dart`：指纹（内容/pubspec/listing/flutter/edition）、stamp 读写、freshness 决策、`flutter build windows` 参数（`--dart-define=CLIENT_EDITION`、`--no-pub`）、`-Check` 出口，以及独立 `main`。
  - `sync_app_identity.ps1` 仍由 Dart 通过 PowerShell 调用（计划允许的第一步），`stage_seed_tree.ps1` 仍在 `pack.dart` 层调用。
  - dev_dependencies 另加 `ffi ^2.2.0`：`dart:ffi` 调 `GetFileAttributesExW` 读原始 FILETIME。**关键**：Dart `DateTime` 只有微秒精度，会把 .NET 100ns ticks 截断（实测差 6 ticks），导致 listingHash 不一致；用 FFI 后与 ps1 逐位一致。
  - 新增 `test/tool/build_if_changed_test.dart`（17 项），`test/tool` 共 65 项全过，`dart analyze` 干净。
  - 实测对照：`dart run tool/build_if_changed.dart -Flavour Release -Edition Creator -Check` 与 ps1 同为 exit 10、指纹同为 `14e7d4576249`；把 stamp 临时改成匹配指纹后两者同为 exit 0（`stamp matches`），原 stamp 已恢复。
  - 未做 `flutter clean` 后完整重建（会打断用户现有 build 与运行中的 admin 客户端）；重建 stamp 路径由单测覆盖。
- [x] **Phase 4** — 组装/压缩/解压/清理迁移完成，仍未接入 `pack.dart` 的 `main`（Phase 5 切换）。
  - 新增 `ui/geo-client/tool/pack_artifacts.dart`：creator 删 seed_tree 并断言 / admin 断言 L1.json、`config.json` + `version.json` 写入、流式 zip（前缀 + 空目录 entry + 读回计数）、解压并校验 exe/文件数、清理旧包（删不掉 → exit 7）、`pack-result` 输出、D16 失败 → exit 8、锁释放、`restoreCreatorIdentity`（`-Edition Both` 收尾）。
  - 新增 `test/tool/pack_zip_test.dart`（10 项），`test/tool` 共 75 项全过，`dart analyze` 干净。
  - 真实产物对照：用户运行中的 admin 客户端已退出，跑 `pack.ps1 -NoBuild -Edition Creator -Out <临时目录>` 成功（exit 0，36 文件 / 38 entry），再对同一份 build 输出跑 Dart `PackJob`，两者 zip 的 **entry 名 + 未压缩大小逐条一致**，`config.json` 字节一致，`version.json` 语义一致（仅 builtAtUtc 与缩进不同）。`package:archive` 的压缩后 zip 字节数比 .NET 大约 1%（实现差异，解压结果一致）。临时产物已删除，`pack.ps1` 仍为原始哈希。
- [x] **Phase 5** — DoBuilder 切换完成，`pack.ps1` / `.bat` 保留作回退，未删除。
  - `lib/services/script_runner.dart`：`.dart` → `dart run "<script>" <args>`；`.ps1` / `.bat` / `.cmd` / `.exe` 行为不变。
  - 采用方案 A（显式 workingDirectory）：`BuildProfile` 增 `workingDirectory`（JSON/copyWith 兼容旧数据），`ProjectBuildService.build` 解析后传给 `QuickTool`，`ScriptRunner` 用它作 cwd；对话框增输入框与存在性校验，允许扩展名加 `.dart`。
  - DoBuilder 验证：`./tool/check.ps1` 三步中的 format + analyze 干净；`script_runner` / `build_profile` / `project_build_service` / `build_migration` / `artifact_resolver` 共 27 项测试全过。
  - InputStoryClient 配置已切：`recent_projects.json` 的 debug/release `scriptPath` → `ui\geo-client\tool\pack.dart`，`workingDirectory` → `ui\geo-client`，参数与产物通配符不变；备份 `recent_projects.json.bak-20261130-1705`。
  - CI `.github/workflows/package-windows.yml`：`package` 任务加 `flutter pub get`，打包改为 `dart run tool/pack.dart`；`client-gate` 不变。
  - `tool/pack.dart` 与 `startup/pack-dobuilder.bat` 头部说明 Dart 入口与回退关系；`pack.ps1` 哈希仍为基线值。
  - 注：切换时 DoBuilder 进程（PID 25508）仍在运行，外部改了配置文件，若该进程缓存了旧配置需重启后再打包。
- [x] **Phase 6** — 文档与验收完成。
  - 新增 InputStoryClient `doc/pack-script-usage.md`（按 AGENTS.md 的 `-usage.md` 命名，99 行）：入口、两套参数、前置条件、构建链路、产物布局、退出码、`pack-result.json` 字段、回退。
  - 同步 `doc/ci-package-alive.md`（CI 步骤改为 `flutter pub get` + `dart run tool/pack.dart`）、InputStoryClient `AGENTS.md`（tool/startup/打包前置/旧包作废段落）、DoBuilder `doc/engineering-module.md` 与 `doc/architecture.md`（`.dart` 与 workingDirectory 契约）。DoBuilder `AGENTS.md` 无构建契约段落，无需改。
  - §8 可执行项实测：仓根 `dart run ui\geo-client\tool\pack.dart -NoBuild -Edition Both` → exit 2；`-ExpectVersion 9.9.9` → exit 2；`-NoBuild -Edition Creator -Out <临时目录>` → exit 0，产出 zip + 解包目录 + `pack-result.json`（36 文件）。默认/`-Edition Both`/`-Flavour Debug -Edition Admin` 三项需要完整 build + 种子树暂存，未在本轮跑（会改动用户 build 与 dist）。
  - DoBuilder `./tool/check.ps1`：format 与 analyze 干净；`flutter test` 全量 875 通过 / 16 失败，失败集中在 bookmark / diary 等既有测试，与本迁移无关；构建相关 5 个文件 27 项定向测试全过。
   - **阻塞**：收尾时发现 InputStoryClient 出现并行任务的 git 合并冲突（`ui/client-li-field` 多个 `UU`/`DU` 文件），已按该仓 AGENTS.md 停止触碰冲突文件，等待用户处置。
   - 注（2026-11-30 复查）：该仓 `git status` 干净，无冲突；上面一条仅为当时快照，已失效。

---

## 1. 快速恢复上下文

### 涉及的两个仓库

| 仓库 | 路径 | 角色 |
| --- | --- | --- |
| DoBuilder | `D:\DQQ\DoBuilder` | Flutter 桌面工作台；「工程」模块负责按配置调用打包脚本 |
| InputStoryClient | `D:\DQQ\DoStory\InputStoryClient` | Gradle 多模块 + Flutter UI；打包逻辑目前是 PowerShell |

### 当前已存在（上一个会话的成果，勿重复/勿回退）

- `D:\DQQ\DoStory\InputStoryClient\startup\pack-dobuilder.bat`：为 DoBuilder 写的 `.bat` 入口，参数 `<debug|release> [creator|admin] [extra]`，内部转调 `startup\pack-<flavour>-<edition>.bat`。
- DoBuilder 数据目录 `C:\Users\Administrator\AppData\Roaming\DoBuilder\data\recent_projects.json` 已加入 InputStoryClient 记录：
  - debug → 参数 `["debug","admin"]`，产物 `...\dist\debug\admin\*\geo_client_admin.exe`
  - release → 参数 `["release","creator"]`，产物 `...\dist\release\creator\*\geo_client_creator.exe`
  - 备份：`recent_projects.json.bak-20261130-145250`
- DoBuilder 已完成的构建模块改动（当前工作区，未提交）：
  - `lib/core/build_paths.dart`（新增）：脚本路径/产物通配符支持相对工程根。
  - `lib/services/script_runner.dart`：`.ps1` 经 `powershell -NoProfile -ExecutionPolicy Bypass -File` 启动；`.bat/.cmd/.exe` 走 cmd。
  - `lib/services/project_build_service.dart`：相对路径解析；退出码 0 但匹配不到产物时不写指纹基线；产物时间戳过旧仅告警。
  - `lib/widgets/project_build_dialogs.dart`：保存时校验脚本扩展名/存在性；提示相对路径。
  - `lib/services/build_migration.dart`：修复已存在记录未写回 `records`、以及路径被小写化的迁移 bug。
  - `doc/engineering-module.md` 新增「打包脚本契约」；`doc/architecture.md` 同步。
- DoBuilder 工作区有大量未提交改动，其中 `lib/models/build_profile.dart`、`lib/services/project_build_service.dart`、`build_migration.dart`、`test/build_migration_test.dart` 等仍是 **untracked**（新功能）。新会话不要 `git clean` / 不要回退这些文件。
- 上一轮验证：`flutter analyze` 干净；构建相关 4 个测试文件 20 项全过；全量 `flutter test` 仍有与本功能无关的既有失败（quick_tool_navigation、bookmark、diary、music 缺 `libmpv-2.dll`）。

### 工具链现状

- Flutter `3.47.5`（`D:\SDK\flutter\flutter_windows_3.47.5-stable\flutter\bin`，已在 PATH）
- Dart `3.13.4`
- Node `v24.16.0`（本方案不需要 Node）
- 系统：Windows PowerShell 5.1；`dart format` / `flutter analyze` / `flutter test` 可用

---

## 2. 现有打包流程（必须对齐的契约）

入口链路：

```
startup\pack-<flavour>-<edition>.bat
  -> startup\pack.bat
     -> ui\geo-client\tool\stage_seed_tree.ps1   （仅 admin/all，先暂存种子树）
     -> ui\geo-client\tool\pack.ps1
        -> ui\geo-client\tool\sync_app_identity.ps1   （写 app 图标/身份文件）
        -> ui\geo-client\tool\build_if_changed.ps1    （按内容指纹决定是否 flutter build）
```

`pack.ps1`（813 行）关键行为：

- 参数：`-Flavour Debug|Release`（默认 Release）、`-Edition Creator|Admin|Both`（默认 Creator）、`-NoBuild`、`-Out DIR`、`-ExpectVersion VER`。
- 版本唯一来源：`ui/geo-client/pubspec.yaml` 的 `version:`；`sync_app_identity.ps1` 会拒绝 app 包版本漂移。
- 输出：`<out>/<flavour>/<edition>/`，默认 `<repo>\dist`；每个叶子只保留最新一个包：
  - zip：`geo_client-<edition>[-debug]-<version>-<yyyyMMdd-HHmm>[-<gitshort>].zip`
  - 同目录解压出的同名文件夹（给人手动启动）
- 锁：`<leaf>/.pack.lock`，已存在且 <30 分钟则失败；否则视为陈旧锁删除。`-NoBuild` 时还要求 `<app>\build\.current_edition_<flavour>` 与请求的 edition 一致。
- 构建根：creator → `ui/geo_client_creator`，admin → `ui/geo_client_admin`（不是 `ui/geo-client`）。
- `-NoBuild` 与 `-Edition Both` 互斥。
- 构建前检查：不能有 `geo_client*.exe` 正在运行。
- admin：打包前校验 `ui/geo_client_admin\assets\seed_tree`（L1.json、L2/L3 非空、J1/M1/M2/M3、J2-*/J3-*、`J1.json` 的 `format == dostory-seed-junctions` 且 `version == 2`）。
- 产物准备：直接在 Flutter build 输出目录里
  - creator：删除 `data\flutter_assets\assets\seed_tree` 并断言已删除；
  - admin：断言 `data\flutter_assets\assets\seed_tree\L1.json` 存在；
  - 写入 `config\config.json`（来自 `<repo>\config\config.json`）与 `version.json`（name/edition/version/flavour/git/builtAtUtc，admin 额外 seedTree 统计）。
- Release 额外 D16 断言：
  - creator `data\app.so` 不得含 `SeedRasterizer` / `seed_rasterizer` / `client_cell_edit` / `CellEditCapabilities`；
  - creator 资产/manifest 不得出现 `seed_tree`；admin manifest 必须含 `assets/seed_tree/`；
  - 两个 edition 的 dll 集合必须一致，且都含 `sqlite3mc.dll`。
- zip：不落 staging；`ZipArchive` 直接写，entry 名 `<包名>/<相对路径>`，保留空目录 entry；写完后按「文件数 + 空目录数」校验 entry 数。
- 解压：优先 `tar.exe -xf`，失败回退 `Expand-Archive`；校验文件数与 build 输出一致。
- 清理：删除该叶子下除新包（zip + 文件夹）和锁以外的所有旧条目；删不掉 → exit 7。
- 机器可读结果：stdout 打印一行 `[pack-result] {json}`，同时写 `<leaf>\pack-result.json`；字段含 `status/exitCode/reason/flavour/edition/version/git/startedAtUtc/durationMs/stages/package/zipPath/folderPath/zipBytes/fileCount`。
- 退出码：`0` OK；`2` 输入/版本/环境错误；`5` build_if_changed 失败；`6` 拷贝/组装/压缩失败；`7` 旧包删不掉；`8` D16 断言失败。
- `-Edition Both` 结束（finally）会用 `sync_app_identity.ps1 -Edition Creator` 把受版本控制的身份文件恢复成 creator，避免 worktree 变脏。

`build_if_changed.ps1`（关键点）：

- 默认 `-Edition Admin`；`pack.ps1` 总是显式传 edition。
- 先跑 `sync_app_identity.ps1`。
- 内容哈希输入：每个含 `pubspec.yaml` 的 `ui\*` 包的 `lib\` 与 pubspec、app 包 `windows\`（排除 `windows\flutter\ephemeral`）、`geo-client\hook`、`geo-client\pubspec.lock`、`.metadata`、`.dart_tool\version`。
- 路径+大小+mtime 列表：`geo-client\flutter_scene_generated` 与 app 包同名目录。
- 指纹戳：`<app>\build\.build_stamp_<flavour>.json`；freshness 以 `data\flutter_assets\AssetManifest.bin` 判断；构建后重新计算指纹。
- 退出码：`0` 就绪（跳过或已构建）；`1` 构建失败；`2` 缺目录；`10` 仅 `-Check` 且需要构建。

其他脚本：

- `stage_seed_tree.ps1`：把 `dist\seed-tree\seed-tree.zip` 展开到 admin 包的 `assets\seed_tree`。
- `sync_app_identity.ps1`：从 `config\config.json` 生成 app 图标与 `app_identity.generated.{h,rc}`，并校验 app 包版本与 geo-client 一致。

---

## 3. 决策与总体方案

已决定：**用 Dart**（不是 JS）。理由：

- Flutter/Dart 已是硬依赖，不新增运行时；Node 只为一个脚本引入不值得。
- 语言跨平台、可单测；关键步骤（哈希、zip、JSON）都有 Dart 包。
- 仍需承认：`flutter build windows`、可执行文件、dll 检查本质是 Windows 的，脚本迁移不会改变产物平台。

迁移策略：**绞杀者模式（strangler）**，先保证行为完全等价，再逐段把 PowerShell 换成 Dart，任何时候都能回退。

脚本位置：`ui/geo-client/tool/pack.dart`（和 `pack.ps1` 并排）。
依赖宿主：`ui/geo-client/pubspec.yaml` 的 `dev_dependencies`（该包已有 `test`、`flutter_lints`）。
新增依赖（按需）：

- `path`
- `archive`（zip 写入/读取；避免依赖 `tar`/`Compress-Archive`）
- `crypto`（`build_if_changed` 的内容哈希）
- 版本解析用正则即可，不必加 `yaml`

运行方式（待验证包解析行为，见 §7）：

```bat
dart run tool\pack.dart -Flavour Debug -Edition Creator
```

---

## 4. 分阶段任务

### Phase 0 — 准备与契约冻结（已完成 2026-11-30）

- 在 InputStoryClient 仓库确认 `git status`，记录当前 `pack.ps1` 的哈希/提交，作为对照基线。
- 在 `ui/geo-client/pubspec.yaml` 增加 `dev_dependencies`：`path`、`archive`、`crypto`，执行 `flutter pub get`。
- 新建 `ui/geo-client/tool/pack.dart` 空白骨架与 `ui/geo-client/test/tool/pack_version_test.dart`（先用纯函数测试）。
- 验收：`dart analyze` 通过；`pack.ps1` 无改动。

### Phase 1 — Dart 入口 + 委托（低风险、立即可用；已完成 2026-11-30）

- `pack.dart` 只做：解析参数（与 `pack.ps1` 同名/同默认值）→ 组装 `pack-result` 外壳 → 通过 `Process.start('powershell', [... '-File', pack.ps1, ...])` 调现有脚本 → 透传 stdout/stderr、退出码。
- 同时支持 DoBuilder 的位置参数风格（`debug admin` / `release creator`），以及 PowerShell 的 `-Flavour/-Edition/-NoBuild/-Out/-ExpectVersion`。
- 验收：
  - 同样的输入，`pack.dart` 与 `pack.ps1` 退出码一致；
  - 输出目录、包名、zip 结构一致；
  - `pack-result.json` 字段一致（Dart 层至少透传/补齐）。
- 此阶段 DoBuilder 仍可继续用 `pack-dobuilder.bat`，不强制切换。

### Phase 2 — 纯函数与前端校验（可单测，不接主流程；已完成 2026-11-30）

按 `pack.ps1` 逐段实现并单测：

- 参数解析与校验（含 `-NoBuild` + `Both` 互斥）。
- `version` 解析与 `-ExpectVersion` 比对；版本格式正则。
- 时间戳 `yyyyMMdd-HHmm`（本地时区）与 `git describe --always --dirty`。
- 输出路径与包名生成。
- 运行中客户端检查（Windows：`tasklist` 或 `Get-Process` 的 Dart 封装，集中到 `platform_windows.dart`）。
- 锁：`File.create(exclusive: true)` + 30 分钟陈旧锁判断。
- seed tree 校验与统计（文件数/字节/L2/L3/J/M）。
- D16 断言扫描（ISO-8859-1 读 `app.so`、manifest、资产路径、dll 集合比较）。
- `pack-result` 对象构造与写入。

验收：上述函数在 `test/tool/` 下有单测；用真实 build 输出跑只读断言，结果与 `pack.ps1` 的 Notes/Failures 一致。

### Phase 3 — 构建阶段迁移（已完成 2026-11-30）

- 把 `build_if_changed.ps1` 的指纹计算与 stamp 逻辑迁到 Dart：
  - 枚举 `ui/*/pubspec.yaml`，哈希 `lib/` 与 pubspec；
  - app 包 `windows/` 排除 `flutter/ephemeral`；
  - `geo-client/hook`、`pubspec.lock`、`.metadata`、`.dart_tool/version`；
  - `flutter_scene_generated` 的 path+size+mtime 列表；
  - stamp 读写与 freshness（`AssetManifest.bin`）；
  - 构建后重算指纹。
- `sync_app_identity.ps1` 与 `stage_seed_tree.ps1` 的迁移可分两步：先由 Dart 调用它们（`Process.run('powershell', ...)`），后续再纯 Dart 化。
- `flutter build windows` 由 Dart 直接调用，参数需与现有脚本一致（`--debug/--release`、`--dart-define` 的 edition、构建根目录）。
- 验收：`-Check` 退出码 0/10 与 ps1 一致；同输入下「跳过/构建」决策一致；`flutter clean` 后能重新建 stamp。

### Phase 4 — 组装、压缩、解压、清理（已完成 2026-11-30）

- creator 删除 seed_tree 并断言；admin 断言存在。
- 写 `config/config.json` 与 `version.json`（保持字段与顺序不敏感，但 JSON 内容一致）。
- `package:archive` 写 zip：
  - entry 前缀 `<包名>/`；
  - 保留空目录 entry；
  - 写完读回校验 entry 数 = 文件数 + 空目录数。
- 解压 zip 到 `<out>/<flavour>/<edition>/<包名>`，校验文件数。
- 清理旧包；删不掉 → exit 7，并保留新包。
- 输出 `pack-result.json` 与 `[pack-result]` 行。
- `-Edition Both` 结束后恢复 creator 身份文件。
- 验收：zip 条目数量/路径/大小与 ps1 产物一致；解压后 exe 可启动；`pack-result.json` 字段对齐。

### Phase 5 — 切换与清理（已完成 2026-11-30）

- DoBuilder 的 InputStoryClient 配置改为调用 `pack.dart`（见 §5）。
- 保留一个版本周期：`pack.ps1` 与 `.bat` 继续存在作为回退。
- 更新 `ui/geo-client/tool/` 与 `startup/` 的注释/README，说明 Dart 入口。
- 更新 CI `.github/workflows/package-windows.yml`：安装 Flutter/Dart 后 `dart run tool/pack.dart`（先确认 CI 的 Windows runner 与缓存）。
- 若确认不再需要，再删除 `pack.ps1` 相关文件（单独提交）。

### Phase 6 — 文档与验收（已完成 2026-11-30）

- InputStoryClient `doc/` 增加打包脚本文档：参数、退出码、产物布局、`pack-result.json`。
- DoBuilder `doc/engineering-module.md` 的「打包脚本契约」补充 `.dart` 运行方式与工作目录规则。
- `AGENTS.md` 若有构建相关说明，同步。
- 全量验收矩阵见 §8。

---

## 5. DoBuilder 侧需要的改动

### 5.1 `.dart` 可执行类型

`lib/services/script_runner.dart` 增加分支：

- 扩展名 `.dart` → `dart run "<script>" <args>`（或 `dart "<script>"`，取决于依赖解析，见 §7）。
- 其他类型保持现状。

`lib/widgets/project_build_dialogs.dart` 的允许扩展名加入 `.dart`，提示文案更新。

### 5.2 工作目录（关键）

现在 ScriptRunner 的 cwd 是「脚本所在目录」。`pack.dart` 在 `ui/geo-client/tool/`，而包解析需要 `ui/geo-client/pubspec.yaml` / `.dart_tool/package_config.json`。两条路：

- 方案 A（推荐）：给 `BuildProfile` / `QuickTool` 增加可选 `workingDirectory`；DoBuilder 配置里设为 `ui/geo-client`；ScriptRunner 用它作为 cwd。向后兼容（空 = 脚本目录）。
- 方案 B：ScriptRunner 对 `.dart` 自动向上找到最近的 `pubspec.yaml` 作为 cwd，再 `dart run tool/pack.dart`。

无论选哪个，先在 DoBuilder 补测试：
- `.dart` 命令拼接（类似现有 `.ps1` 测试）。
- 相对/绝对 workingDirectory 解析。
- 对话框保存校验。

### 5.3 配置与产物

切换时把 InputStoryClient 的 `scriptPath` 从 `startup\pack-dobuilder.bat` 改为 `ui\geo-client\tool\pack.dart`（或相对写法），参数保持 `debug admin` / `release creator`，产物通配符不变。

注意：DoBuilder 的 `ProjectBuildService._handleSuccess` 已实现「退出码 0 但无产物不写基线」，`pack.dart` 必须保持产物路径与通配符匹配。

---

## 6. 风险与对策

| 风险 | 对策 |
| --- | --- |
| PowerShell 细节遗漏（空目录 zip entry、锁、stale lock、Both 恢复身份） | Phase 1 先委托保持等价；逐项写对照测试 |
| `package:archive` 在 1.7 万文件 / 150MB seed tree 上性能或内存 | 先基准测试；必要时用流式 `ZipFileEncoder`；保留 ps1 回退 |
| Dart 脚本包解析/cwd 不对 | 先在真实环境验证 `dart run`；采用显式 workingDirectory |
| Flutter 构建参数/edition define 不一致导致产物差异 | 对照 `build_if_changed.ps1` 的 build 调用逐参数复制 |
| CI 环境无 Dart 包缓存 | 在 workflow 里 `flutter pub get`（或 `dart pub get`）并缓存 |
| Windows 进程检查/删除锁定文件仍需平台能力 | 封装 `platform_windows.dart`，集中 `tasklist`/`Remove-Item` 等价操作 |
| 迁移期间两种实现争抢同一 `.pack.lock` | 锁格式保持一致；切换前不并行运行两者 |
| DoBuilder 工作区已有大量未提交改动 | 新会话先 `git status`，只改目标文件，不 reset/clean |

---

## 7. 需要先验证的未知点

1. `dart run` 的包解析基准目录：从 `ui/geo-client/tool/` 执行 `dart run pack.dart` 是否能找到 `ui/geo-client/.dart_tool/package_config.json`。若不能，用方案 A（workingDirectory）。
2. `File.create(exclusive: true)` 在 Windows 上的行为是否满足锁语义（存在即抛错）。
3. `package:archive` 写空目录 entry 与读取 entry 数的行为；与 `System.IO.Compression` 的 entry 名大小写/分隔符是否一致。
4. `tasklist` 输出解析在中文 Windows 上是否稳定；必要时改用 `Get-CimInstance Win32_Process` 或 `Get-Process`。
5. CI `.github/workflows/package-windows.yml` 当前是否已有 `setup-flutter`/`dart` 与缓存；改动前先读该文件。

---

## 8. 验收矩阵（Definition of Done）

在 InputStoryClient 根目录执行：

```bat
REM 参数/退出码
dart run ui\geo-client\tool\pack.dart
dart run ui\geo-client\tool\pack.dart -Flavour Debug -Edition Admin
dart run ui\geo-client\tool\pack.dart -Edition Both
dart run ui\geo-client\tool\pack.dart -NoBuild -Edition Creator
dart run ui\geo-client\tool\pack.dart -NoBuild -Edition Both   REM 期望 exit 2
dart run ui\geo-client\tool\pack.dart -ExpectVersion 9.9.9    REM 期望 exit 2
```

每项与 `pack.ps1` 对照：

- [ ] 退出码一致
- [ ] 包名一致（时间戳与 git 短哈希一致）
- [ ] `dist\<flavour>\<edition>\` 下只保留最新包（zip + 文件夹）
- [ ] zip entry 数 = 文件数 + 空目录数；路径前缀 `<包名>/`
- [ ] 解压后 exe 可启动；`version.json` / `config\config.json` 内容一致
- [ ] Release 的 D16 断言结果一致（creator 无 seed_tree、admin 有、dll 集合一致）
- [ ] `pack-result.json` 字段与 `[pack-result]` 行一致
- [ ] 陈旧锁 / 运行中 exe / 缺 seed tree / 缺 exe 等错误路径退出码一致

DoBuilder 侧：

```bat
cd /d D:\DQQ\DoBuilder
flutter analyze
flutter test test\project_build_service_test.dart test\script_runner_test.dart test\build_migration_test.dart test\artifact_resolver_test.dart
```

- [ ] `.dart` 命令拼接/工作目录有测试
- [ ] DoBuilder 配置切到 `pack.dart` 后能 debug/admin 与 release/creator 各成功打包一次
- [ ] `doc/engineering-module.md` 契约更新

---

## 9. 新会话开场建议

```
读 D:\DQQ\DoBuilder\doc\pack-dart-migration-plan.md，然后从 Phase 0 开始。
先分别在 D:\DQQ\DoBuilder 和 D:\DQQ\DoStory\InputStoryClient 跑 git status，
不要回退未提交改动。按计划先做 Phase 1（pack.dart 委托 ps1），再逐段迁移。
```

完成 Phase 1 后，再决定是否继续 Phase 2–4；每完成一个 Phase 更新本文件的复选框/状态，避免新会话丢失进度。
