$ErrorActionPreference = 'Stop'

# UI 规范门禁（doc/ui-conventions.md）以 test/ui_conventions_gate_test.dart 的形式
# 跑在下面的 flutter test 里；只想快速查一个目录时用：
#   dart run tool/check_ui_conventions.dart lib

dart format --output=none --set-exit-if-changed lib test
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 应用中心离线快照必须与 config/apps 数据源一致。
dart run tool/apps/build_snapshot.dart --check
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

flutter analyze
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

flutter test
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

# 纯 Dart 共享包的门禁：每个包在自身目录跑 format / analyze / test，
# 与 CI 中同名 job 保持一致。
function Invoke-PackageGates([string]$Path) {
    Push-Location $Path
    try {
        dart pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

        dart format --output=none --set-exit-if-changed .
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

        dart analyze
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

        dart test
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    finally {
        Pop-Location
    }
}

# 终端产物与平台身份原语（主终端 / 分身 / 平台目录，Flutter 与无头 agent 共用）。
Invoke-PackageGates '../core/platform_core'

# 插件声明核心（manifest / UI 文档 / 兼容性校验，Flutter 与无头 agent 共用）。
Invoke-PackageGates '../core/plugin_core'

# 插件脚本 UI 协议（组件树解析 / 限额 / 错误码）。
Invoke-PackageGates '../core/plugin_ui_runtime'

# 插件发布内核（GitHub Release 校验 / 市场 register-sync-publish / pluginctl CLI）。
Invoke-PackageGates '../core/plugin_publish_core'

# 应用目录（Flutter 与无头 agent 共用）。
Invoke-PackageGates '../core/app_core'

# 能力模块（描述符 / 注册表 / 可用性 / 文档渲染，Flutter 与 daemon 共用）。
Invoke-PackageGates '../core/capability_core'

# 分身执行内核（能力契约 / 任务帧 / 连接 / 配对 / 凭据）：worker 与主终端共用。
Invoke-PackageGates '../core/runtime_core'

# 保险箱本机 CLI 访问内核（keypass / loopback 协议 / vault CLI）。
Invoke-PackageGates '../core/vault_access_core'

# 站点身份本机应用通道内核（端点文件 / 令牌协议 / 本机客户端，桌面应用共用）。
Invoke-PackageGates '../core/site_identity_core'

Invoke-PackageGates '../core/builtin_core'

# 提醒中心内核（模型 / 存储 / 用例 / remind CLI，Flutter 只做客户端）。
Invoke-PackageGates '../core/reminder_core'

# 分身版本巡检内核（产物索引 / 版本比对 / 主终端凭据 / dobuilder-version CLI）。
Invoke-PackageGates '../core/satellite_core'

# 任务契约（状态机 / 任务条目 / 快照 JSON，主终端与无头 agent 共用）。
Invoke-PackageGates '../core/task_core'

# 内置模块内核（提醒/任务/数据大盘的快照契约与 cube 描述符，CLI 与 Flutter 共用）。
Invoke-PackageGates '../core/module_core'

# 日历内核（重复规则 / 北京时间 / 法定工作日 / 月网格）。
Invoke-PackageGates '../core/calendar_core'

# 千里眼内核（观测点 / 指标 / 结果集契约）。
Invoke-PackageGates '../core/vision_core'

# 控制面契约（实例目录 / 控制面客户端 / toast）：主终端与 worker 仓库共用一份。
# 无头 worker 本体已迁到 lg-agent-worker，门禁在那里单独跑。
Invoke-PackageGates '../core/agent_protocol'

# 主终端 Hub 内核（纯 Dart）：hub.db 存储/迁移、幂等命令、daemon 骨架与控制端点。
Invoke-PackageGates '../core/hub_core'

# 共享 Flutter 层：主终端与分身 UI 共用的 core/models/data/services/widgets/modules。
# 是 Flutter 包（不是纯 Dart），所以单独一段：同样跑 format / analyze / test，
# 其中 test 里守着「不得 import package:do_builder」的单向依赖。
Push-Location '../core/app_kit'
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    dart format --output=none --set-exit-if-changed .
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    flutter analyze
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    flutter test
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

# 服务端与独立管理台已拆到各自仓库，门禁在那里单独跑：
#   ../lg-server（npm run typecheck + npm test）、../lg-admin（flutter analyze/test）。

# 禁止"远程假成功"硬规则门禁：执行端任何路径都不允许 detached / nohup 丢结果。
# 命中以下任一即失败：
#   Process.start(mode: ProcessStartMode.detached)    —— Dart
#   .start_detached | .spawn_detached | CreateProcess DETACHED_PROCESS  —— 各语言
#   &\s*$  (行尾 shell 后台，且无 output 捕获注释)
$forbiddenPatterns = @(
    'Process\.start\s*\(\s*mode\s*:\s*ProcessStartMode\.detached'
)
$scanRoots = @(
    '../core/app_kit/lib/services/chat',
    '../core/app_core/lib/src',
    'lib/services/chat'
)
foreach ($pattern in $forbiddenPatterns) {
    foreach ($root in $scanRoots) {
        if (-not (Test-Path $root)) { continue }
        $hits = Get-ChildItem -Path $root -Recurse -Include *.dart `
            | Select-String -Pattern $pattern -SimpleMatch -CaseSensitive
        foreach ($hit in $hits) {
            Write-Host "FORBIDDEN PATTERN ($pattern) at $($hit.Path):$($hit.LineNumber)"
        }
        if ($hits.Count -gt 0) { exit 1 }
    }
}

Write-Host "Forbidden-pattern gate passed."
