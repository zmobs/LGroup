# 应用中心（App Center）实施方案

状态：**P0、P1、P2、P3、P4、P5 已实施（2026-12-18）**

依据：2026-12-18 与用户逐条确认的目标与边界。本文是对 `doc/apps-capability-plan.md` 的扩展：原方案的“目录由代码维护、不开放用户注册”约束在本方案中废除，改为“内置 + 管理员公共定义 + 用户个人定义”三层来源；原有受控调用（app.invoke）规则继续有效。

## 实施进度

- **P0 已完成（2026-12-18）**：`packages/app_core` 新增定义/清单/安装状态/计划模型、动态注册表、精确依赖解析器与 19 条单测；`jdk21@21.0.13.1` 与 `jadx@1.5.7` 作为内置公共定义落地，外链与 sha256 已核对。
- **P1 已完成（2026-12-18）**：新增便携包安装器（多镜像下载、流式 sha256、zip/tar.gz 解包、zip slip 防护、原子落盘、缓存去重、反向依赖卸载保护）、依赖环境注入器、便携执行器；62 条单测全绿。旧 `app.invoke` 链路保持不动，P5 再收敛。
- **P2 已完成（2026-12-18）**：新增 D1 迁移 `0028_app_center.sql`（定义 / 版本签名 / artifact / 撤销 / 分片上传会话 / 审计）、`server/src/apps.ts` 管理 API 与只读 API、`APPS` R2 桶绑定、Ed25519 签名与公钥接口、R2 分片上传（默认 16MB/片）、版本撤销；客户端新增 `app_catalog_client.dart` 做拉取、验签、产物元数据解析。服务端 13 条 / 客户端 66 条单测通过。
- **P3 已完成（2026-12-18）**：新增 D1 迁移 `0029_app_manifests.sql` 与 `server/src/app_manifests.ts`（GET/PUT `/api/apps/manifest`，revision 乐观并发、409 冲突回传、终端只读、本机字段拒绝）；客户端新增 `app_manifest_service.dart`（拉取/写入/本地缓存/离线回退）与 `app_manifest_sync.dart`（按 appId 的 diff、选择合并、本机字段剥离、lock 合并）。`UserManifest.lock` 统一为 `Map<String, List<String>>`。服务端 17 条 / 客户端 74 条单测通过。
- **P4 已完成（2026-12-18）**：`packages/app_core` 新增纯 Dart 编排器 `app_center_controller.dart`（目录+清单拉取、动态注册表、安装计划、订阅/取消、fork、个人定义增删改、逐项安装与失败隔离、进度留痕）；UI 新增 `lib/screens/app_center_page.dart`（公共应用库/我的清单/个人定义三块 + 重建环境计划预览 + 逐项/批量确认 + 冲突 diff 选择），`apps_page.dart` 增加入口。修复 `AppManifestService.save` 回包只保留 revision 丢失清单内容的隐患。`app_core` 82 条单测全绿。本机 `flutter test` 受 MSVC 缺 SDK 头文件阻断，UI 改动以全项目 `dart analyze` + 架构门禁 + UI 规范门禁兜底。
- **P5 已完成（2026-12-18）**：`packages/app_core` 新增纯 Dart 的 `BotAppCatalog`，
  用动态注册表过滤旧应用目录的机器人可见性——个人定义遮蔽的 app id 整条排除，
  builtin / adminPublic 不缩小白名单。`BotCapabilities` 的 `app.status` /
  `app.invoke` / `app.open` 参数枚举、工具说明、子动作清单与执行前校验统一走这份白名单；
  没有注入注册表时默认按内置定义处理，保守可用。新增 3 条 `app_core` 单测与
  2 条 `bot_capabilities` 守护用例；`app_invoke_specs_test.dart` 去掉硬编码应用数量与
  动作计数，改守护动态注册表不变量。
- 原方案里的 `jdk17` 暂不建；用户提供的四份包都是 Temurin 21，且用户确认“只建 jdk21”。“jdex”确认为 `jadx`（包名 `jadx-1.5.7.zip`）。

## 0. 目标

把「应用」模块从“本机软件安装管理器”升级为“可跟随账号的软件环境供应器”：

- 用户换一台新电脑，安装 LGroup 并登录账号后，可以按账号里的应用清单快速重建常用软件环境。
- 管理员可以在服务端维护一批公共应用定义（如 `jdk17` / `jdex`），用户订阅或 fork 后复用。
- 用户可以添加自己的应用定义，但默认仅自己可见、仅本机可用。
- 应用之间可以声明精确依赖：`jdex@1.4` 依赖 `jdk17@17.0.9`。
- 安装包优先使用 zip 等解压即用的便携包，不做系统级安装。

明确的非目标：

- 不做“能力依赖”（`java-runtime>=17`）；依赖只能是应用 → 应用。
- 用户不能发布公共应用；公共应用只有管理员能维护。
- 账号不同步二进制文件，只同步应用清单与个人定义。
- 不允许模型传 URL、路径或任意命令。

## 1. 已确认决策

| 编号 | 决策 | 结论 | 对实现的影响 |
| --- | --- | --- | --- |
| D1 | 依赖模型 | 应用依赖应用，写应用 id + 精确版本 | `AppDependency { appId, version }`；不需要能力抽象 |
| D2 | JDK 版本标识 | 大版本进 id；当前只落地 `jdk21`，`jdk17` 待需要时再建 | `jdk21@21.0.13.1` 与 `jadx@1.5.7` 为两条独立应用 |
| D3 | 公共应用 | 仅管理员维护，服务端签名；用户不可发布 | 管理端 API 用 `ADMIN_TOKEN`，客户端只读 + 验签 |
| D4 | 个人应用 | 可新建或 fork 公共定义，默认私有 | `source=personal`；不进机器人能力面 |
| D5 | 账号跟随 | 应用清单跟账号走，二进制不跟 | D1 存 manifest；新机按 manifest 生成安装计划 |
| D6 | 安装形态 | 优先 zip 解压即用 | 新增 archive 安装器；保留旧系统安装器兼容 |
| D7 | 依赖注入 | 依赖目录注入 `JAVA_HOME` / PATH 等 | 环境变量来自定义，不来自模型；按精确版本解析 |
| D8 | 存储 | R2 单独 `dobuilder-apps` 桶；外部链接与托管包并存 | `external` / `managed` 两种 artifact；sha256 必填 |
| D9 | 设置边界 | 账号级设置同步，本机级设置不同步 | `workingDirectory` / sessionId 留在本机 |
| D10 | 机器人 | 只认内置 + 管理员公共定义 | 个人定义不进入 `app.invoke` 子动作清单 |

## 2. 核心对象

### 2.1 AppDefinition（应用定义）

一份应用定义描述“某个应用某个版本是什么、怎么装、怎么跑、依赖谁”。来源分三种：

- `builtin`：代码内置，随客户端发版；
- `adminPublic`：管理员在服务端维护，签名后下发；
- `personal`：用户自己创建或从公共定义 fork，私有。

建议模型（纯 Dart，放 `packages/app_core`）：

```dart
enum AppSource { builtin, adminPublic, personal }
enum ArtifactSource { external, managed }
enum UpdatePolicy { pinned, trackStable }

class AppDefinition {
  final String id;              // jdk17 / jdex
  final String version;         // 17.0.9
  final AppSource source;
  final String icon;            // 上游官方图标 https 地址；公共应用必填
  final String? upstream;       // fork 来源，形如 jdk17@17.0.9
  final List<AppDependency> dependencies;
  final List<AppArtifact> artifacts;
  final AppLaunch launch;
  final Map<String, dynamic> runtimeDefaults;
}

class AppDependency {
  final String appId;           // jdk17
  final String version;         // 17.0.9，精确版本
  final String? artifactRole;   // runtime / full；默认 full
}

class AppArtifact {
  final ArtifactSource source;  // external 或 managed
  final String platform;        // windows / macos / linux
  final String arch;            // x64 / arm64
  final String? url;            // external
  final String? r2Key;          // managed
  final String sha256;          // 必填
  final int size;
  final String unpackRoot;      // zip 内需要解压的相对根目录
  final String executable;      // 相对安装目录的入口
}

class AppLaunch {
  final String executable;
  final List<String> argvTemplate;
  final Map<String, String> environment;
}
```

兼容策略：现有 `ManagedApp` / `AppInvokeSpec` 不直接删除。P0 阶段新增 `AppDefinition` 作为超集，旧 catalog 作为 `builtin` 来源转成新模型；`AppManagerService.catalog` 暂时通过适配器返回旧视图，保证机器人与现有测试不一次性崩掉。

2026-12-19 收敛后：目录**只有一份数据源**（离线快照 / 服务端签名定义 / 账号清单），
`ManagedApp` 退化为 `managedAppView()` 合成的运行时视图；代码侧只保留
`AppRuntimeContract`（受控调用 argv / 参数 Schema / 官方脚本渠道）。
详见文末「收敛现状」。

### 2.2 UserManifest（账号应用清单）

```dart
class UserAppEntry {
  final String appId;
  final String version;
  final UpdatePolicy policy;        // pinned 默认
  final Map<String, dynamic> overrides; // 账号级设置
}

class UserManifest {
  final int revision;               // 乐观并发
  final List<UserAppEntry> entries;
  final List<AppDefinition> personalDefinitions;
  final Map<String, List<String>> lock; // appId -> 锁定的精确版本列表，允许同 id 多版本并存
}
```

只同步定义与选择，不同步二进制。多设备冲突时按 `appId` 做 diff，让用户选择，不做静默合并。

### 2.3 InstallState（本机安装状态）

```dart
class InstallState {
  final String appId;
  final String version;
  final String installDir;          // apps/store/<appId>/<version>/
  final String sha256;
  final DateTime installedAt;
}
```

本机状态包含工作目录、会话 id 等本机级配置，这些字段不进入账号同步。

### 2.4 InstallPlan（安装计划）

依赖解析的产物，供 UI 预览与批量确认：

```dart
class InstallPlan {
  final List<AppDefinition> ordered;      // 拓扑顺序
  final List<String> reasons;             // 每个应用为什么被安装
  final List<AppDefinition> toInstall;
  final List<AppDefinition> toUpgrade;
  final List<AppDefinition> toKeep;
  final List<AppDefinition> blocked;      // 缺依赖 / 循环 / 平台不支持
}
```

## 3. 目录与文件布局

### 3.1 数据目录（客户端）

```text
<dataDirectory>/apps/
  store/
    jdk17/17.0.9/                 # 解压后的便携包，内容寻址
    jdex/1.4.0/
  cache/
    downloads/<sha256-prefix>/    # 下载中的临时文件与校验缓存
  manifests/
    user.json                     # 账号清单本地副本 + revision
    personal/                     # 个人定义本地副本
  state/
    installed.json                # 本机安装状态 + 本机级配置
  logs/
    app-center.log                # 可选；也可复用 AppLogger 主日志
```

按 `(appId, version)` 分目录存储，不同应用依赖不同版本时互不冲突；相同 sha256 的对象只保留一份下载缓存。

### 3.2 R2（服务端）

新增独立桶：

```toml
[[r2_buckets]]
binding = "APPS"
bucket_name = "dobuilder-apps"
```

对象 key：

```text
apps/<appId>/<version>/manifest.json
apps/<appId>/<version>/manifest.json.sig
apps/<appId>/<version>/<platform>-<arch>.zip
apps/<appId>/<version>/<platform>-<arch>.zip.sha256
```

与 `dobuilder-plugins` 分开，方便单独配置生命周期与权限。公开应用目录（小 JSON）也可直接放 D1，R2 只放大包。

## 4. 服务端接口草案

全部挂在现有 Cloudflare Worker 上，公共读取使用终端 Token，管理接口使用 `ADMIN_TOKEN`。

| 方法 | 路径 | 权限 | 用途 |
| --- | --- | --- | --- |
| GET | `/api/apps/catalog` | 登录用户 | 拉取公共应用目录（仅定义摘要 + 版本索引） |
| GET | `/api/apps/:id/:version` | 登录用户 | 拉取单个签名定义 |
| GET | `/api/apps/:id/:version/artifact?platform=&arch=` | 登录用户 | 返回下载 URL / 镜像列表 / sha256 |
| GET | `/api/apps/me/manifest` | 登录用户 | 读取账号应用清单 |
| PUT | `/api/apps/me/manifest` | 登录用户 | 写入账号应用清单，带 revision |
| POST | `/api/apps/admin/definitions` | 管理员 | 创建/更新公共定义，自动签名 |
| POST | `/api/apps/admin/artifacts/init` | 管理员 | 初始化 multipart 上传 |
| POST | `/api/apps/admin/artifacts/complete` | 管理员 | 完成上传并登记 sha256 / size |
| POST | `/api/apps/admin/versions/:version/revoke` | 管理员 | 下架版本，保留已有锁定用户的可读性 |

约束：

- Worker 不接收大文件正文。现有 `artifacts.ts` / `market.ts` 的 100 MB 请求体上限不适用于大 JDK 包；上传走 R2 multipart / presigned PUT。
- `.sha256` 由上传端计算并旁路登记，客户端下载后复核；Worker 不在内存里算摘要。
- 每个 artifact 允许配置多个镜像 URL，客户端按序尝试，统一按 sha256 验收。

## 5. 分阶段实施

### P0：模型与依赖解析（纯 Dart，无 IO / UI）

范围：

- 新增 `app_core` 的 `AppDefinition` / `AppDependency` / `AppArtifact` / `AppLaunch` / `UserManifest` / `InstallState` / `InstallPlan`。
- 新增动态注册表 `AppRegistry`：按 `builtin` + 注入的 `adminPublic` / `personal` 合并，id 唯一性与来源优先级固定。
- 实现依赖解析器：精确版本、拓扑排序、循环检测、缺依赖检测、平台过滤、lock 快照生成、dry-run 计划。
- 登记 `jdk21@21.0.13.1` 与 `jadx@1.5.7` 两条内置公共定义，外链与 sha256 见 §6.1。
- 文档：`doc/README.md` 登记本文（已完成）；`doc/apps-capability-plan.md` 的扩展标注推迟到 P5 收敛时一并处理。

验收（2026-12-18 已通过）：

- `packages/app_core/test/app_center_test.dart` 覆盖：重复 id 拒绝、跨来源覆盖、机器人能力面过滤、循环依赖、缺依赖传播、重复依赖去重、同 id 多版本并存、拓扑顺序、平台不匹配、已装/升级判定、trackStable、JSON 往返、版本排序、内置应用完整性，共 19 条。
- `dart format` / `dart analyze` / `dart test` 通过；`dart tool/check_architecture.dart` 通过。

暂缓项：旧 `ManagedApp` 适配层本轮未做——`AppDefinition` 目前与旧 catalog 并存而非互为视图，旧 `app.invoke` 不受影响；P5 再做收敛。（2026-12-19 已收敛，见文末「收敛现状」。）

### P1：便携包安装器与执行环境

范围：

- 新增 `PortableAppInstaller`：支持 `external` URL 与 `managed` R2 下载、断点临时文件、sha256 校验、zip 解压、幂等安装、安装目录原子替换。
- 安装到 `apps/store/<appId>/<version>/`；下载缓存按 sha256 去重。
- 卸载检查反向依赖：仍有应用依赖时拒绝卸载并给出原因。
- 扩展 `AppInvoker`：解析依赖后把依赖目录注入 `JAVA_HOME` / PATH 等；注入值只能来自定义，不能来自模型参数。
- 保留旧 `AppManagerService` 的系统安装流程，仅对声明 `archive` 形态的应用走新安装器。

实际实现（2026-12-18 完成）：

- 没有直接改 `AppInvoker`——它只服务旧 `ManagedApp` catalog，改动会波及 30+ 条既有测试。
  改为新增并行的 `PortableAppExecutor`（面向新 `AppDefinition`），P5 再把机器人能力收敛到统一入口。
- 新增 `app_center_exception.dart`：安装器与环境注入器共用的可读失败原因。
- 新增 `portable_app_installer.dart`：多镜像下载（主源 + 兜底）、流式 sha256、zip/tar.gz 解压、
  zip slip 防护（拒绝符号链接与任何 `..` 段）、`unpackRoot` 剥离、临时目录 + 原子换名落盘、
  下载缓存按 sha256 去重、同 sha256 幂等、卸载前反向依赖检查（force 才放行）。
- 新增 `app_environment.dart`：解析 `{self.home}` / `{deps.<id>.home}` / `{PATH}` / `{PATH_SEP}`；
  只能引用定义里声明过的依赖，未声明即拒绝；`base` 非空时完全替代进程环境（便于隔离与单测）。
- 新增 `portable_app_executor.dart`：定位安装后入口、替换 argv 占位符、带注入环境启动进程。
- `app_core/pubspec.yaml` 新增纯 Dart 依赖 `archive` / `crypto` / `http`，无 Flutter 依赖，不触发构建钩子。

验收（已通过）：

- `packages/app_core/test/portable_app_test.dart` 新增 12 条：下载校验与落盘、sha 不符不解压、
  下载失败不留盘、zip slip 拒绝、unpackRoot 剥离、幂等安装、缓存命中不重下、
  反向依赖阻止卸载与 force 放行、managed 产物明确报错、环境注入与越权拒绝、
  可执行入口解析/未安装分类、InstallState JSON 往返。
- 全部 62 条单测通过，现有应用能力测试无回归；架构门禁与格式检查通过。

暂缓项：`managed`（R2 托管）产物在 P1 安装器里明确报错；P2 已提供下载接口，P4 已把「目录 → 安装计划 → 安装器」串通，但有意未接托管下载——当前内置应用均为 external，托管下载留待后续按需接入（安装器需接受服务端票据再走流式校验，而不是把整包读进 Worker 请求体）。

### P2：服务端管理员公共应用中心（已实施）

实际实现（2026-12-18）：

- `server/migrations/0028_app_center.sql`：`app_definitions` / `app_versions`（规范化 JSON + 签名）/ `app_artifacts` / `app_revocations` / `app_upload_sessions` / `app_upload_parts` / `app_audit_log`。
- `wrangler.toml` 新增 `APPS` → `dobuilder-apps` 桶；`shared.ts` 的 `Env` 增加 `APPS`、签名密钥与分片大小变量；`server/README.md` 补建桶、密钥生成、迁移与接口表。
- `server/src/apps.ts`：公共 key / 目录 / 签名定义 / 产物元数据 / 托管流式下载；管理端定义登记与签名、初始化分片、上传单片、合并、放弃、版本撤销。管理接口先做 `requireAppsAdmin`，非管理员一律 403；读接口接受账号 Bearer 或终端凭据。
- 签名：Ed25519，私钥 `APPS_SIGNING_KEY`（base64 PKCS#8，用 `node server/scripts/gen_app_key.mjs` 生成）；公钥可 `GET /api/apps/public-key` 拉取，也可配 `APPS_PUBLIC_KEY`。签名正文是递归排序 key 的规范化 JSON，与 Dart 客户端 `canonicalAppJson` 同一规则。
- 大包上传：R2 multipart，单片默认 16MB（`APPS_PART_SIZE`，上限 64MB），总上限 2GB；sha256 与 size 由上传端旁路登记，Worker 不读包体算摘要；`.sha256` 旁路对象随合并写入。managed 产物的 `r2Key` 与 `url` 由服务端按 `(id, version, platform, arch, format)` 派生，忽略客户端传入值。
- 撤销：目录过滤 revoked 版本，但 `GET /api/apps/:id/:version` 与下载接口仍返回内容并带 `revoked` 标记，保证已锁定版本可复现。
- 客户端 `packages/app_core/lib/src/app_catalog_client.dart`：拉公钥（缓存）、目录、签名定义、产物元数据、托管下载；验签失败抛 `AppCatalogException`，不把定义交给注册表。可注入 `http.Client`，便于测试。
- 为让 Node 原生测试能直接 import 源码，鉴权依赖链的 6 处相对 import 补了 `.ts` 扩展名，并把 `AuthError` / `AppsError` 的参数属性改成显式字段；行为不变。

验收（已通过）：

- `server/test/apps.test.ts` 6 条（含内存假 D1/R2 完整链路）：规范化 JSON、定义校验、800MB→50 片、非管理员 403、签名定义可验签、25 字节包按 4 片上传合并下载、撤销后目录过滤但直读保留。
- `packages/app_core/test/app_catalog_client_test.dart` 4 条：规范化一致、签名验证与篡改拒绝、目录/定义/产物元数据拉取与公钥缓存、验签失败拒绝。
- `npm run typecheck` + `npm test`（13 条）、`dart format` + `dart analyze` + `dart test`（66 条）、`dart tool/check_architecture.dart` 全通过。

已完成（2026-12-18）。`jdk21` / `jadx` 目前仍是代码内置公共定义，尚未通过管理 API 发布到公共库（可在 P4 联调时用同一接口录入）。

### P3：账号清单同步

已落地内容：

- `server/migrations/0029_app_manifests.sql`：`user_app_manifests(user_id PK, revision, document, updated_at)`；`revision=0` 且空 document 表示从未写入。
- `server/src/app_manifests.ts`：GET 接受账号 Bearer 或终端凭据，PUT 仅账号 Bearer（终端只读）；写入用带 `WHERE user_app_manifests.revision = baseRevision` 的 UPSERT 原子完成，不匹配返回 **409 + 服务端当前清单**，不静默覆盖；拒绝 `workingDirectory` / `sessionId` / `installDir` 等本机字段，拒绝个人定义伪装成 `adminPublic`；未知字段原样保留，老客户端不会因新字段崩。
- `packages/app_core/lib/src/app_manifest_sync.dart`：`diffManifests` 按 appId 归类 added / removed / changed / personalChanged，`mergeManifestConflict` 按用户点名的 appId 保留本地选择，`stripLocalSettings` 递归剥离本机字段，`mergeLocks` 合并同 id 多版本并按版本号排序。
- `packages/app_core/lib/src/app_manifest_service.dart`：拉取（新账号空清单按 `UserManifest()` 处理）、写入（必须先带 baseRevision）、本地缓存（原子写、损坏即当无缓存）、网络失败回退缓存并标记 `fromCache`。409 抛 `AppManifestConflictException`，带服务端清单与 diff，由 UI 决定合并。
- `UserManifest.lock` 由 `Map<String, String>` 改为 `Map<String, List<String>>`，与 §2.2 和 `InstallPlan.lock` 一致；`mergeLocks(manifest.lock, plan.lock)` 把依赖闭包写回账号 lock。fork 定义保留 `upstream`，不自动同步上游。

验收（2026-12-18 已通过）：

- 服务端 `npm test` 17 条：空清单、未登录 401、revision 递增、过期 baseRevision 409 且内容不变、本机字段与伪装定义 400、终端只读、未知字段保留。
- 客户端 `dart test` 74 条：新增 8 条覆盖 diff、冲突合并、本机字段剥离、lock 合并、空清单拉取、写入带 baseRevision、409 异常、缓存回退。

### P4：界面与安装计划预览

范围：

- 「应用」页增加三块：公共应用库、我的清单、个人定义。
- 公共应用可“订阅”或“fork”；个人定义可创建、编辑、删除，但不显示发布入口。
- 新设备登录后可点“重建环境”：生成 `InstallPlan`，按拓扑顺序展示“为什么装、装哪个版本、来自哪个源、多大、依赖谁”。
- 安装过程逐项确认或批量确认；失败项隔离，成功项保留；进度与日志可回看。

验收（2026-12-18 已通过）：

- 二次确认走 `showAppConfirm`，轻提示走 `context.showAppMessage/Error`，日志走 `AppLogger`，新页面零 UI 规范违规。
- 计划预览逐条展示「为什么装 / 装哪个版本 / 来源与镜像 / 体积 / 依赖谁」；依赖原因取自 `InstallPlan.reasons`，如 `jadx@1.5.7 需要 jdk21@21.0.13.1（full）`。
- `app_core` 82 条单测：新增 8 条覆盖目录与清单独立拉取、订阅去重、fork 覆盖同 key、个人定义校验、逐项安装失败隔离、动态注册表参与解析、save 回包完整性。
- 全项目 `dart analyze` 仅剩两条与本次无关的 `runtime_core` 既存提示；架构门禁通过。本机 `flutter test` 受 MSVC 缺 `crtdbg.h`/`dwmapi.h` 阻断，UI 运行时行为待 CI 复跑。

实现说明：

- 编排器 `AppCenterController` 为纯 Dart，UI 只渲染与交互；所有写操作显式触发 `save()`，冲突用 `mergeManifestConflict` 按 appId 让用户勾选。
- 「重建环境」先出 dry-run 计划再确认；安装成功的版本经 `commitPlanLock` 并入账号 lock，失败项隔离且不影响成功项。
- 边界：`managed`（R2 托管）产物仍由 P1 安装器明确报错，本阶段未接下载接口；当前内置 `jdk21`/`jadx` 均为 external，不受影响。个人定义可派生/删除，本阶段未提供从空白自定义 artifact 的表单（可后续补），但已有的 fork 副本可完整编辑其 JSON 结构。
- **后续调整（2026-12-19）**：派生得到的副本与原件完全相同，个人定义页又只有删除、没有编辑入口，用户确认该功能没有实际收益。已移除「派生」按钮、个人定义 tab 与 `AppCenterController.fork/upsertPersonalDefinition/removePersonalDefinition`；应用中心只保留「订阅 / 取消订阅 / 重建环境」。`AppSource.personal` 仍保留在模型与机器人白名单里，用于兼容历史清单和遮蔽规则。

### P5：机器人能力收敛（已实施）

实际实现（2026-12-18）：

- `packages/app_core/lib/src/bot_app_catalog.dart`：机器人可见应用白名单。调用规格
  （argv 模板 / 参数 Schema / 会话资格）仍只有代码维护的 `ManagedApp` /
  `AppInvokeSpec` 一份真源；动态注册表只决定可见性：只要某 app id 存在 `personal`
  定义就整条排除（包括同名 fork 与带新 id 的个人定义），`builtin` / `adminPublic`
  不缩小白名单；注册表里没有的旧应用按代码内置处理。这样用户 fork 后，机器人不会
  继续拿旧的内置调用规格去执行它。
- `BotCapabilities` 新增可选 `AppRegistry` 注入；构造时用 `AppCatalog.apps` +
  注册表建白名单。`app.status` / `app.invoke` / `app.open` 的参数 enum、说明、子动作
  清单、平台集合与执行前归属校验统一走白名单；个人定义遮蔽的应用返回
  `unknown_app` / `unknownAction`，不弹确认、不启动进程。没有注入时默认只按内置
  定义构建，个人定义（只存在于账号清单控制器里）永远不会进入机器人能力面。
- 没有新增固定能力 id：`app.invoke` 仍是一个元动作，子动作清单从白名单惰性生成。

验收（2026-12-18）：

- `packages/app_core/test/bot_app_catalog_test.dart` 3 条：默认保留全部内置调用规格；
  个人定义遮蔽的 app 及其动作整条排除而 `opencode` 等公共应用保留；新 id 的个人
  定义不会凭空获得调用动作。
- `test/bot_capabilities_test.dart` 2 条：个人定义不出现在工具说明 / 子动作清单 /
  `app` 与 `action` 枚举；遮蔽后 `app.status` / `app.open` 一并收窄，`app.invoke` 与
  `app.open` 直接拒绝且不弹确认。
- `test/app_invoke_specs_test.dart` 去掉硬编码的 6 个应用与动作计数，改为守护
  「注册表允许 → 规格 id 唯一 → 动作 id 以 app id 为前缀」。
- `app_core` 53 条相关单测通过；全项目 `dart analyze` 仅剩两条与本次无关的
  `runtime_core` 既存提示。本机根包 `dart test` / `flutter test` 仍受 MSVC 缺
  Windows SDK 头文件（`crtdbg.h` / `dwmapi.h`）阻断，Flutter 侧新增用例待 CI 复跑。

边界：动态注册表目前由「应用中心」页面按账号异步装配，`BotCapabilities` 在主终端
启动时构建；本次提供注入点但生产装配仍用保守的默认内置注册表。等有共享的控制器
提供者时，可把账号清单里的个人定义实时注入，无需再改能力生成逻辑。

## 6. 存储与成本口径

已核对（2026 年公开价）：Cloudflare R2 免费档为 **10 GB/月存储 + 100 万次 A 类操作 + 1000 万次 B 类操作，出口流量免费**；超出后标准存储 **$0.015/GB/月**，流量仍免费。

- 四个平台 JDK 约 800 MB，占免费存储 8%，免费额度足够。
- 100 GB 存储约 $1.35/月，成本不是瓶颈。
- 真正瓶颈是：Worker 100 MB 请求体上限、版本堆积、国内下载速度。
- 应对：multipart 上传、外部链接 + 可选 R2 镜像、按 sha256 去重、老版本转低频存储或在确认无锁定引用后下架。

### 6.1 已落地的外部链接（P0）

用户提供的包在 `E:\迅雷下载\1`。本地 sha256 与上游 GitHub Release API 的 `digest` 全部一致，因此 P0 直接采用外部链接，R2 零占用：

| 应用 | 平台 / 架构 | 主源 | 兜底 | sha256 |
| --- | --- | --- | --- | --- |
| jdk21@21.0.13.1 | windows/x64 | 清华 TUNA | Adoptium API → GitHub | `bbebea14…4ad4fbf2` |
| jdk21@21.0.13.1 | macos/x64 | 清华 TUNA | Adoptium API → GitHub | `1b5eff17…c9a26d` |
| jdk21@21.0.13.1 | macos/arm64 | 清华 TUNA | Adoptium API → GitHub | `48067f2b…16ad0b14` |
| jdk21@21.0.13.1 | linux/x64 | 清华 TUNA | Adoptium API → GitHub | `bb8a93f9…c7cf6222e` |
| jadx@1.5.7 | 三平台通用 | GitHub Release | — | `1755e424…2f98fef94ebcbf3` |

要点：

- 华为云镜像返回 HTML、阿里云 404，均未采用；只有 TUNA 返回真实包且大小与官方一致。
- 本地 mac aarch64 副本只有 117 KB 且 `tar -tzf` 失败，是坏包；arm64 定义的 sha256 取自 Adoptium 官方 API，不依赖本地文件。
- jadx 的 zip 同时含 `bin/jadx.bat` 与 `bin/jadx`，三个平台共用同一包，`arch=any`；其 `JAVA_HOME` 由 `{deps.jdk21.home}` 注入。
- 许可证：Temurin 为 `GPL-2.0-with-classpath-exception`，jadx 为 Apache-2.0，均可收录。

## 7. 风险与缓解

| 风险 | 缓解 |
| --- | --- |
| 用户自定义应用等于任意命令执行 | 个人定义仅 owner 本机可用，不进机器人能力面，不跨设备暴露给分身 |
| 公共包许可证不合规 | 管理员白名单 + 许可证字段；只收录允许再分发的 OpenJDK 构建 |
| 大包上传失败 | multipart / presigned PUT；Worker 只处理元数据；sha 旁路 |
| 国内下载慢 | 一个 artifact 配多个镜像 URL，统一 sha256 校验 |
| 依赖版本冲突 | 精确版本 + 内容寻址目录，不同版本并存 |
| 工作目录等本机配置被同步到新机器后失效 | 账号级 / 本机级配置分离，本机级不同步 |
| 旧能力测试硬编码应用数量 | P0/P5 改成守护动态注册表不变量 |
| 解压路径越界（zip slip） | 解压前校验目标路径必须在 `apps/store/<id>/<version>/` 内 |

## 8. 完成定义

全部满足才算实施完成：

- 新电脑登录后能按账号清单生成安装计划并一键重建环境。
- `jdk17` / `jdex` 作为两个应用 id，`jdex@1.4` 精确依赖 `jdk17@17.0.9`，安装顺序正确，运行环境注入正确。
- 公共应用只能管理员维护，客户端验签；用户个人定义不能发布、不进机器人能力面。
- 安装包支持 zip 解压即用；大包不经 Worker 请求体；所有包下载后 sha256 校验。
- 账号只同步清单与定义，不同步二进制；多设备冲突不静默覆盖。
- 应用页以图标网格展示公共库全部应用：已订阅且已安装为彩色，已订阅未安装半灰，未订阅灰显；订阅、安装、打开与高级设置都在详情弹窗完成（2026-12-20 应用中心页面合并进应用页）。
- 所有应用定义都来自应用目录（服务端签名定义 + `assets/apps/snapshot.json` 离线快照），代码里不再维护应用目录。
- 公共应用必须带 Markdown 使用说明；应用页详情弹窗直接渲染这份 Markdown。
- 受控调用仍由代码里的 `capabilityPack` 约束，服务端定义只提供数据，不能下发任意 argv。

## 9. 统一应用目录（2026-12-19）

应用模块已完成从「代码内置目录」到「应用中心唯一来源」的收敛：

- 数据源：`config/apps/*.json` 是管理员维护的应用定义源；`tool/apps/build_snapshot.dart` 生成 `assets/apps/snapshot.json` 随客户端分发。`tool/apps/build_snapshot.dart --check` 在 CI / 本地门禁中校验快照漂移。
- 模型：`AppDefinition` 新增 `instructions`（必填）、`detect`、`installChannels`、`launchable`、`managedInstall`、`capabilityPack`；服务端签名与客户端验签自动覆盖新字段。
- 执行边界：`packages/app_core/lib/src/app_runtime_contract.dart` 只保留受控调用 argv、参数 Schema 与官方脚本安装渠道，类型为 `AppRuntimeContract`；服务端定义只能引用 `capabilityPack`，不能新造命令。
- 运行时视图：`ManagedApp` 不再作为数据源，只由 `managedAppView()` 从 `AppDefinition` + `AppRuntimeContract` 合成；`BotCapabilities` 没有注入目录时不再退回手写契约目录，页面也不再引用 `kAppRuntimeContracts` 当目录。
- 运行时：`packages/app_kit/lib/services/apps/app_catalog_store.dart` 合并「离线快照 + 服务端验签定义 + 账号清单」，页面、机器人和分身 UI 统一从这一份目录取应用；机器人能力面仍只认 `subscribedApps`。
- 界面（2026-12-20 调整）：「应用」页改为桌面式图标网格，展示 `libraryLatest`（公共库全部应用，按 appId 取最新版），`AppEntryState` 判定已安装 / 未安装 / 未订阅 / 本机不兼容；点击图标打开 `AppDetailDialog`，主弹窗负责订阅 / 安装 / 打开，「高级设置」二级弹窗承接安装包归档、静默参数、在线安装、运行选项与调用说明。「重建环境」在应用页页头，`AppCenterPage`（公共应用库 / 我的清单）已删除，清单冲突处理随订阅动作迁入弹窗。
- 发布：`server/scripts/publish_apps.mjs` 读取 `config/apps/*.json` 并调用 `/api/apps/admin/definitions`；`normalizeDefinition` 强制公共应用 `instructions` 非空、`icon` 为上游官方图标的 https 地址，并允许「无 artifacts 但有 installChannels 或 managedInstall=false」的系统安装定义。
- 分身：`lg-agent-worker` 仍使用其自带的 `packages/app_core` 副本；同步该包时需要把 `agent/lib/src/app_capability.dart` 一并迁移到「订阅 + 契约」模型。
- `tool/check.ps1` 或等价门禁通过；本机受 MSVC 缺 Windows SDK 阻断时，至少 `dart format` / `dart analyze` / `npm run typecheck` 通过，并在 CI 复跑完整门禁。

## 10. 可选系统组件（component，2026-12-26）

有些能力不属于任何插件，也不该编进主程序：ffmpeg / 7z 这类**命令行工具**体积大、更新频繁，
但必须被多个插件共享。它们按「可选系统组件」接入，复用应用中心已有的全部安装设施。

- 分类：`AppSurface` 增加 `component`。组件定义必须显式写 `surfaces: ["component"]`、
  `launchable: false`，因此不会出现在应用网格，也不进 `app.invoke` 的启动清单。
- 数据：仍是 `AppDefinition` + `AppArtifact`（`platform` / `arch` / `sha256` 必填 /
  `size` / `format` / `unpackRoot` / `executable` / `url` / `mirrors`），走同一份服务端签名
  目录与离线快照；`license` / `licenseUrl` 必填，供安装同意页展示。
- 安装：`HostComponentService`（`core/app_kit/lib/services/components/`）只做组件语义，
  下载 / sha256 复核 / 解包 / 按 sha256 去重 / 原子落盘全部交给 `PortableAppInstaller`。
  产物目前只支持 `source: external`（主源 + 镜像），托管 R2 票据留到后续阶段。
- 卸载：默认按 `dependencies` 做反向依赖检查，仍有定义依赖时拒绝；`force` 才放行。
- 界面：「应用」页在智能体区块下方列出「可选组件」，显示版本、磁盘占用与安装/卸载；
  组件没有启动入口。
- 契约：组件只声明「有哪些二进制、入口在哪」，**能力本身**（`media.*` 等宿主动作）在后续
  阶段接入；届时插件通过 `manifest.uses` + `permissions` 使用，不允许传 argv。
- 许可证口径：默认出 LGPL 构建，**不打包** `libx264` / `libx265`；软件编码走
  `libopenh264` / `libkvazaar`，其余走硬件编码器。
- 定义与登记：`config/apps/ffmpeg.json` 已是 `surfaces: ["component"]` 的定义（`artifacts`
  先为空，页面显示「本机无可用产物」）。制品出来后用
  `dart run tool/apps/register_component.dart --id ffmpeg --version <v> --platform windows
  --arch x64 --zip <zip> --url <下载地址>` 写入 `sha256` / `size`，再跑
  `dart run tool/apps/build_snapshot.dart` 并发布。

### 10.1 媒体动作（P1）

插件侧只认这些宿主动作（`media` 分组，权限 `component.media` + `files`，仅
`com.dobuilder.*` 且 `minTrust: market`，只对 `ui` / `script` 入口开放）：

| 动作 | 说明 |
| --- | --- |
| `media.ffmpeg.status` | 组件是否可用、版本、体积、入口文件名；未装时页面据此渲染安装引导 |
| `media.ffmpeg.install` | 下载并安装组件（超时 600s），进度通过 `context.report` 推 `installProgress` |
| `media.probe` | ffprobe 读取容器/流/时长，返回结构化 JSON（超时 60s） |
| `media.transcode.start` | 起一个页面级 job 并立即返回 `transcodeJobId`（超时 30s） |
| `media.transcode.status` | 按 job id 查进度（`progress` / `outTimeMs` / `speed` / `done`） |
| `media.transcode.cancel` | 结束子进程；`ui.cancel` 会按 job 名取消同一插件的任务 |

实现约束：

- 参数是**结构化白名单**（`input` / `output` / `copy` / `startSec` / `durationSec` /
  `videoCodec` / `audioCodec` / `crf` / `preset` / `scale`），argv 全部由宿主拼装；
  调用方自带的 `args` 一律忽略（`MediaTranscodeRequest.fromParams`）。
- 输入输出必须是绝对路径、输入必须存在、输出父目录必须存在、两者不能相同。
- 进度用 `-progress pipe:1` 的 `key=value` 流解析（`out_time_us` 按微秒处理）；
  总时长未知时 `progress` 返回 -1，页面显示不确定进度。
- 编码器先探测再选：`ffmpeg -encoders` 结果按「软件优先、硬件兜底」的固定链条挑第一个可用的
  （h264: `libopenh264` → videotoolbox/nvenc/qsv/amf；hevc: `libkvazaar` → 硬件；
  vp9: `libvpx-vp9`；av1: `libsvtav1` → `libaom-av1`），结果写入 `state.videoEncoder` /
  `state.audioEncoder`；构建里完全没有该编码器时返回 `encoder_unavailable`。质量参数按编码器
  能力下发（`libopenh264` 不传 `-crf`/`-preset`，硬件编码器不传软件专有参数）。
- 任务表是进程内单例（`MediaTranscodeJobsRegistry`），页面关闭时按插件取消；
  未安装组件时所有动作返回 `component_missing`，绝不静默失败。


