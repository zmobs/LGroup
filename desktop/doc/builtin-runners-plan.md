# 工程模块「内置运行器」方案（serve/run 的 runner 化）

> 状态：P0 / P1 已实施并提交（LGroup `e4708eaa`）；P2 已接入 InputStoryAdmin
> （该工程 `.dobuilder/capabilities.json` 本地提交 `4adf3f6`，未推送）。
> P3 已定形实现（部署器契约 + 清单接入 + 测试），**无任何执行实现**。

## 1. 背景与目标

### 1.1 要解决的问题

- **每个项目手写启动脚本**：`serve`（本地调试）目前要求工程自带 `.bat` /
  `.dart` 脚本，`flutter run -d web-server`、`go run .`、`java -jar` 这类
  常规启动每个项目抄一遍。
- **端口冲突报错模糊**：调试服务器随机选端口，撞上残留进程时报
  `SocketException ... errno = 10048`（实测案例：InputStoryAdmin 撞上上次
  调试会话残留的 dartvm），用户无从判断是谁占了端口、该怎么办。
- **启动方式分散**：web / java / go / flutter-windows 各项目各起各的，
  没有统一的「启动 / 看日志 / 停止」集中管理面。

### 1.2 目标

工程能力清单里声明「运行器类型 + 工作目录 + 端口」，LGroup 负责
**工具链检测 → 构造命令 → 启动 → 健康检查 → 停止**，覆盖：

| 运行器 | 对应能力 | 场景 |
| --- | --- | --- |
| `flutter-web` | serve | Flutter Web 开发服务器（如 InputStoryAdmin） |
| `go` | serve | `go run .` / `go build` 后常驻 |
| `java` | serve | `java -jar` / `mvn spring-boot:run` |
| `flutter-windows` | run | debug/release 产物 exe；无产物时先构建 |
| （自定义 `script`） | serve/run | 兜底，永远保留 |

后续**部署能力**（把 web / java / go 产物部署到服务器）沿用同一注册表
模式（§6），本文只留接缝不实现。

## 2. 现状盘点（已确认的代码事实）

| 已有 | 位置 | 说明 |
| --- | --- | --- |
| 能力四分类 build/run/open/publish + `RunMode` | `packages/app_kit/lib/models/project_capability.dart` | 原 `serve`（本地调试）已并入 run 的 `mode: server / static` |
| 能力清单 `.dobuilder/capabilities.json` | `packages/app_kit/lib/data/project_capabilities_manifest.dart:18` | 工程自带、可提交、LGroup 只读不代写 |
| `ProjectCapability.script / url / staticRoot` | `models/project_capability.dart:211-291` | `staticRoot` 配置后走内置静态服务器（`usesBuiltInServer`） |
| serve 编排：起脚本 → 等端口 → 开浏览器 | `packages/app_kit/lib/services/project_capability_service.dart:784`（`_serve`） | 端口就绪轮询已有 |
| 内置静态服务器 runner 先例 | 同文件 `:822`（`_serveStatic`）+ `services/static_file_server.dart` | **LGroup 已经内置过一种 runner**，本方案是把这一模式泛化 |
| 停止进程树 | `ScriptRun.onStop`；任务中心取消 = `taskkill /T /F` | 常驻能力卡片与工作区面板都有停止入口 |
| `build.runner`（local/github）字段先例 | `models/project_capability.dart` `BuildRunner` + `GitHubBuildConfig` | 清单里 runner 字段命名与「凭据不进清单」原则已有先例 |

### 缺口

1. serve 只认 `script` 或 `staticRoot` 两种形态，常规开发服务器要手写脚本；
2. 启动前无端口占用预检，失败时报错是底层 10048，不带占用者信息；
3. 端口只支持固定值，无自动分配；运行态不回显实际 URL；
4. 健康检查只有 TCP 端口通断，HTTP 服务「端口通但 500」时误判就绪。

## 3. 设计

### 3.1 运行器描述符（新增，纯 Dart、无 Flutter import）

```dart
/// 内置运行器描述：怎么检测工具链、怎么构造启动命令、怎么判就绪。
class ServeRunnerSpec {
  final String id;                 // 'flutter-web' / 'go' / 'java' / ...
  final String label;              // 'Flutter Web 开发服务器'
  final List<String> detectCommand; // 如 ['flutter', '--version']；可多选一
  final String detectMissingHint;  // 检测失败时的安装指引
  /// 命令模板占位符：{port} {workingDirectory} {extraArgs}
  final String startCommandTemplate;
  final bool requiresPort;         // flutter-web/go/java 需要，java -jar 可能不需要
  final PortMode portMode;         // fixed / auto / both
}
```

注册表 `serveRunnerRegistry` 为静态 `Map<String, ServeRunnerSpec>`，
第一版内置 flutter-web / go / java 三个 serve runner；不注册新类型时
行为与现状完全一致。执行器落 `packages/app_kit/lib/services/`
（与 `ProjectCapabilityService` 同层），**接口文件保持纯 Dart**
（不 import Flutter），将来 agent 端要用时按 `chat_core` / `app_core`
先例抽成纯 Dart 包，不用重写。

### 3.2 清单 schema 增量（v3，向后兼容）

```jsonc
{
  "capabilities": [
    {
      "id": "dev_web",
      "kind": "run",
      "mode": "server",
      "runner": "flutter-web",
      "workingDirectory": "ui/admin",   // 相对工程根，缺省为工程根
      "port": 8123,                     // 缺省 auto；auto 时启动后回显实际端口
      "healthUrl": "/healthz"           // 可选；相对 url 解析；配了则 HTTP 判就绪
    }
  ]
}
```

规则：

- **`runner` 与 `script` 互斥**，两者都配视为清单错误（解析期报清楚）；
  都不配且是 serve → 维持现状（staticRoot 或报「没有配置脚本」）。
- `runner` 解析失败（未知类型）报「未知运行器 id」并列出可用值，不静默回退。
- 解析参考 `BuildRunner` 的容错方式，但**未知的 runner 不缺省**——运行器
  决定的是「起什么进程」，静默回退会把 go 项目当 java 起。
- 凭据继续不进清单（`GitHubBuildConfig` 先例）；运行器不需要任何秘密。
- 旧清单（无 runner 字段）解析结果逐字节不变。

### 3.3 端口管理（本次痛点的根治项）

1. **启动前预检**：`requiresPort` 且指定了固定端口时，先用
   `Socket.connect` 探测目标端口；被占用时用 `netstat -ano` 反查
   PID 与进程名，报错形如：
   `端口 52396 已被 PID 33276 (dartvm.exe) 占用——先停止对应会话或改用 port: "auto"`。
   不允许出现裸 10048。
2. **自动分配**：`port` 缺省或为 `"auto"` 时由 OS 分配临时端口
   （bind 0 拿到后释放再传给子进程，存在竞窗，可接受——预检信息会在
   启动失败时兜底呈现）。实际端口与最终 URL 在运行卡片与工作区面板回显。
3. **停止**：沿用 `ScriptRun.onStop` / `taskkill /T /F` 既有链路，不新造。

### 3.4 生命周期与 UI

- `ProjectCapabilityService.execute` 的 serve 分支：`runner` 有值时走
  `_serveWithRunner`（检测工具链 → 预检端口 → 构造命令 → `_quickTools.runScript`
  既有执行链 → 等就绪 → 开浏览器），script/staticRoot 分支不动。
- 运行态展示沿用能力面板 / 项目卡片现有常驻入口（`project_card.dart`
  的 runningServes 逻辑无需改形状，只需把回显 URL 换成运行器实际 URL）。
- **定位口径**：serve runner 起的是 `flutter run`/`go run` 这类**运行**
  进程，第一版不提供热重载/断点交互（无 stdin 通道），面板文案按
  「运行预览（改码后需重启）」表述，不承诺「调试」；需要热重载仍走 IDE。
  后续若给 `ScriptRun` 加 stdin 写入口，可再开放 `r`/`R` 热重载按钮，
  作为独立小增量。

### 3.5 run 能力的 flutter-windows runner

`kind: run` + `runner: "flutter-windows"`：产物（`build/windows/.../*.exe`）
存在则直接启动；不存在则按同环境先跑构建（复用 `lifecycle.build` 指纹
缓存，避免重复构建）。停止沿用进程树终止。此项 P1 实施，P0 不做。

## 4. 分阶段落地

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| P0 | `ServeRunnerSpec` 注册表 + 清单 runner/port/healthUrl 解析 + 端口预检（含 PID 报错）+ flutter-web / go / java 三个 runner 接入 `execute` | InputStoryAdmin 声明 `runner: "flutter-web", port: 8123` 后从工程面板一键起停；故意占用 8123 时报「被 PID xxx 占用」；旧清单项目行为与测试全不变 |
| P1 | 端口 auto + HTTP 健康检查 + flutter-windows run runner + 运行卡片回显实际 URL | go/java 项目实测起停与就绪判定；无产物的 flutter windows 工程自动构建后启动 |
| P2 | InputStoryAdmin 实际接入联调（连同其 `.dobuilder/capabilities.json` 提交样例） | web + go 双能力工程在面板集中管理，残留进程可从卡片停止 |

P2 实测（2026-12-20）：清单经真实解析器校验为 3 项、`serve_debug` 走 `flutter-web`、
`port: "auto"`；以固定端口 8137 真实启动一次，2s 内监听就绪，`taskkill /T /F`
结束进程树后端口释放、无残留。成功判据中的「残留进程可从卡片停止」机理相同
（`ScriptRun.onStop` → `killProcessTree`）。
| P3 | 部署注册表定形：`DeployerSpec` / `DeployTarget` / `ProjectDeployer` 四阶段契约 + 清单 `lifecycle.deploy.deployer` 接入（凭据剥离） | 未知部署器丢弃并提示；凭据键剥离告警；`isDeployerImplemented` 一律拦下（未实现） |

P3 实测（2026-12-20）：契约与清单测试 14 项全过；`kDeployerImplementations` 为空，
不会发生任何真实传输。

## 5. 测试与门禁

- 清单解析：runner 互斥 / 未知 id 报错 / 旧清单逐字节兼容（仿
  `test/` 下 manifest 既有用例）。
- 命令构造：占位符展开、端口注入、workingDirectory 解析（不起真进程）。
- 端口预检：占用探测 + netstat 解析（可注入假 netstat 输出）。
- `tool/check.ps1`（format + analyze + test）与 `tool/check_architecture.dart`
  照常；app_kit 不得 import `package:lgroup/` 的既有门禁不变。
- 文档同步：`doc/engineering-module.md` 能力清单段落补 runner 字段说明；
  UI 文案遵循 `doc/ui-conventions.md`（术语「本地调试」label 暂不改，
  面板描述改为「运行 / 运行预览」时按按钮动词表复核）。

## 6. 后续接缝：部署能力（P3 已定形）

运行侧生命周形：`detect → start → health → stop`；
部署侧对应：`detect → transfer → activate → rollback`。
两边共用同一注册表模式（`DeployerSpec.id` + `ProjectDeployer` 四阶段接口），
`lifecycle.deploy` 现有只读验证（version.json 对比）作为部署后的验证步骤衔接；
`deployOnPush` 联动沿用已上线的配置位。
候选 deployer：scp/ssh 上传、docker 镜像推送、云平台 API——与 serve
runner 一样，`script` 兜底永远保留。

P3 仅定形：`kDeployerImplementations` 为空，任何执行入口必须先用
`isDeployerImplemented` 拦截；真实传输 / 远端写入属于后续独立授权项。
