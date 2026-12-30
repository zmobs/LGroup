# 桌面主终端自动化测试与报告

面向 `LGroup/desktop`（桌面主终端根包）。本地手动跑测试与 GitHub Actions 共用同一套报告工具：

- `tool/run_tests.ps1`：本地一键跑 `flutter test` + 生成报告，可附带实机截图冒烟。
- `tool/test_report.dart`：把 `flutter test --file-reporter json:...` 事件流转换为 JUnit XML、自包含 HTML、摘要 JSON/Markdown，并归档 golden / 实机截图。
- `tool/visual_smoke.ps1`：通过 `lgctl debug screenshot` 截取运行中应用（可选择由脚本启动 debug 应用）并与基线比对。
- `.github/workflows/ci.yaml`：`quality` job 发布 `test-report` artifact 与 Job Summary；`visual_smoke` job 发布实机截图与对比结果；两者都会调用 `tool/upload_test_report.ps1` 按版本归档到服务端。
- `tool/upload_test_report.ps1`：读取 `pubspec.yaml` 版本与 `GITHUB_SHA`/`GITHUB_RUN_ID`，把 `summary.json`（以及 `junit.xml`、`index.html`）上传到 `POST /api/test-reports/upload`；需配置仓库 Variables `DOBUILDER_SERVER_URL` 与 Secrets `ARTIFACT_TOKEN`，未配置或上传失败只告警不阻塞构建。管理客户端「测试」分区按版本查看报告（服务端 D1 `test_reports` + R2 `test-reports/...`，迁移 `0050_test_reports.sql`）。
- CI 测试失败自动报障：同一个上传脚本在 `summary.success=false` 或存在失败/错误用例时，会调用 `POST /api/bug-reports/ci`，把仓库、分支、commit、CI 运行链接、失败用例、告警与截断后的 JUnit XML 写入报障队列（服务端迁移 `0052_bug_report_ci_source.sql`）；服务端按「仓库 + 平台 + commit + 套件 + 失败用例」指纹幂等去重，管理台「报障」可查看 CI 上下文并交给已配置的 LLM worker 诊断。未配置服务端迁移或凭据时只告警，不影响测试报告上传与构建退出码。
- 兜底自动报障：`tool/report_ci_failure.mjs` 用于报告未生成（如 `dart format` / `flutter analyze` / 插件包 / `shellcheck` 失败）的 CI job，`ci.yaml` 在各 job 的 `if: failure()` 步骤调用它创建通用 CI 报障；若上传脚本已写入 `.bug_report_reported` 标记则跳过，避免同一失败重复建单。同样不阻塞构建。

报告不含覆盖率，也不做 PR 行内注解。

## 本地手动跑测试

在 `LGroup/desktop` 目录：

```powershell
# 全量测试 + HTML 报告（产物在 build/test_reports/）
powershell -NoProfile -File tool/run_tests.ps1

# 只跑指定文件 / 指定用例名，并自动打开 HTML 报告
powershell -NoProfile -File tool/run_tests.ps1 -TestPath test/ui_golden_test.dart -Open
powershell -NoProfile -File tool/run_tests.ps1 -Name "统一页头" -Open

# 追加实机截图冒烟（需先构建 debug 应用；Rect 为逻辑像素 x,y,w,h）
powershell -NoProfile -File tool/run_tests.ps1 -VisualSmoke -VisualRect '140,210,1124,510' -Open
```

可选参数：`-ReportDir`（默认 `build/test_reports`）、`-SkipClean`（不清理旧报告目录）、`-VisualRegion`、`-VisualRect`、`-VisualBaselineDir`、`-AppPath`（默认 `build/windows/x64/runner/Debug/lgroup.exe`）、`-Lgctl`（默认 `dist/lgctl/lgctl.exe`）。退出码优先透传 `flutter test`，其次实机冒烟，最后报告生成器。

报告目录结构（`build/` 已忽略，不入库）：

```
build/test_reports/
├─ index.html          # 自包含 HTML：统计、失败堆栈、截图画廊、用例列表
├─ junit.xml           # JUnit XML（可用任意 JUnit 消费方解析）
├─ summary.json        # 机器可读汇总
├─ summary.md          # GitHub Step Summary 用的 Markdown
├─ flutter_test.json   # 原始 Flutter JSON reporter 事件流
├─ visual_smoke.json   # 实机冒烟结果（使用 -VisualSmoke 时）
├─ visual_summary.md
└─ screenshots/
   ├─ golden/          # golden 失败时产生的 master/test/isolatedDiff 等图
   └─ visual/          # 实机截图 actual / diff
```

若某个 Flutter 版本没有 `--file-reporter`（当前锁定的 3.47.5 支持），可退回：

```powershell
flutter test --reporter json test/foo_test.dart > build/test_reports/flutter_test.json
dart run tool/test_report.dart --input build/test_reports/flutter_test.json --output build/test_reports
```

生成器默认在测试失败时仍返回 0（退出码由 `flutter test` 保留）；需要工具自身因失败返回 1 时加 `--fail-on-failures`。

## 实机截图冒烟

`tool/visual_smoke.ps1` 默认要求目标界面已在运行中的主程序里显示：

```powershell
powershell -NoProfile -File tool/visual_smoke.ps1 -Region all -Rect '140,210,1124,510'
```

`-Rect` 只允许与 `Region=all` 一起用，基线/实际/差异图文件名会记为 `rect*.png`。

使用 `-Launch` 时脚本自行启动 debug 应用：

1. 用临时目录隔离 `APPDATA`，应用数据落在 `<DataDir>/appdata/DoBuilder/data`；
2. 等待 `<数据目录>/ctl/endpoint.json` 出现并用 `lgctl status --json` 确认就绪，再等待首帧稳定；
3. 执行截图/比对，退出时只停止本次启动的进程（`-KeepRunning` 可保留）。

```powershell
# 构建 debug 应用与 lgctl
powershell -NoProfile -File scripts/generate_build_info.ps1
flutter build windows --debug
powershell -NoProfile -File scripts/build_ctl_cli.ps1

# 采集/更新基线（应用会冷启动到干净数据目录）
powershell -NoProfile -File tool/visual_smoke.ps1 -Launch -Region all -Rect '140,210,1124,510' -UpdateBaseline

# 与基线比对；不一致时退出码 1 并输出差异图
powershell -NoProfile -File tool/visual_smoke.ps1 -Launch -Region all -Rect '140,210,1124,510'
```

结果 JSON（`-JsonPath`）为数组，字段含 `region`、`matched`、`skipped`、`reason`、`diffPixels`、`diffRatio`、`actual`、`baseline`、`diffPath`、`capturedAt`。

### 基线策略

- 基线目录 `test/visual_baselines/`，文件名 `<region>.png`（`-Rect` 时为 `rect.png`）；CI 只断言 `rect` 裁剪区域 `rect=140,210,1124,510`（干净冷启动的锁定面板，避开顶部会随日期/配额变化的卡片与右栏日记）。
- 基线应与运行环境一致：CI 先用 `workflow_dispatch` 勾选 `capture_visual_baseline`（或基线缺失时自动）采集候选基线，从 `visual-smoke` artifact 的 `baseline_candidate/rect.png` 下载并提交为 `test/visual_baselines/rect.png`；之后 CI 变为严格像素对比。
- 基线缺失且未传 `-AllowMissingBaseline` 时脚本以退出码 3 结束；`-AllowMissingBaseline` 只采集实际图并记录 `skipped=true, reason=baseline-missing`。
- 本地开发者请用 `-UpdateBaseline` 维护本地基线，不要把本地基线覆盖提交到 CI 基线（DPI/字体可能不同）。

## GitHub Actions 报告

- `quality` job（Windows）：`flutter test --file-reporter json:...` 后运行 `tool/test_report.dart`，把 `summary.md` 追加到 Job Summary，并上传 `test-report` artifact（报告目录 + golden 失败图），保留 14 天。测试失败时报告仍会生成并上传（`if: always()`）。
- `visual_smoke` job（Windows）：构建 debug 应用与 `lgctl`，冷启动截图；上传 `visual-smoke` artifact（`visual_smoke.json`、`visual_summary.md`、`screenshots/visual/**`、候选基线 `baseline_candidate/**`）并追加 Job Summary。基线已提交时对比不一致会令 job 失败。
- 手动触发采集基线：Actions → CI → Run workflow，勾选 `capture_visual_baseline`；下载 `visual-smoke` artifact，将 `baseline_candidate/rect.png` 提交到 `test/visual_baselines/rect.png`，再跑一次普通 CI 确认对比通过。

## 排查

- **golden 差异**：golden 仅在 Windows 维护（字体渲染差异大）；失败图会被复制到报告的 `screenshots/golden/` 并在 HTML 中展示。
- **实机冒烟平台**：依赖 Windows 交互桌面会话；GitHub 托管 `windows-latest` runner 满足。若界面尚未绘制完成，可调大 `-SettleSeconds` 或 `-ReadyTimeoutSeconds`。
- **实机冒烟失败但报告缺失**：脚本在 `-Launch` 模式下若 60 秒内未等到控制端点会以退出码 4 结束，先看应用日志 `<DataDir>/appdata/DoBuilder/data/logs/dobuilder.log`。
- **报告生成器单测**：`flutter test test/test_report_tool_test.dart` 覆盖 JSON 事件解析、隐藏/跳过/错误用例、JUnit/HTML/摘要输出与截图归档。
