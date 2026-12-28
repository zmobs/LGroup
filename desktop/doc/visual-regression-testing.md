# 视觉回归（golden）与截屏断言

## 分层约定

| 层 | 工具 | 运行位置 | 用途 |
| --- | --- | --- | --- |
| Widget golden | `flutter test` + `matchesGoldenFile` | 本地 + GitHub Actions（`quality` job，`windows-latest`） | 日常视觉门禁：布局档位、标题换行、窄栏溢出、双屏右栏宽度 |
| 真实窗口截屏 | `lgctl debug screenshot` | 本地 / 自托管 Windows Runner | 端到端冒烟：真实窗口、弹窗、主题与系统字体 |
| 行为测试 | `testWidgets` / 纯 Dart `dart test` | 本地 + CI | 交互、状态机、协议与数据层 |

golden 只在 Windows 生成与校验（字体与字形渲染跨平台差异大）；非 Windows 环境自动 skip。

## 写一个 golden 用例

1. 使用 `desktop/test/support/golden_harness.dart`：
   - `pumpGoldenSurface(tester, viewport: ..., child: ...)`：固定视口尺寸、`devicePixelRatio`、主题，关闭动画，泵两帧避开入场动画。
   - `expectGolden(tester, 'xxx.png')`：基线存放在 `desktop/test/goldens/ui/`。
2. 常用视口：`kGoldenMainWide`（1440×900）、`kGoldenMainMedium`（1000×800）、`kGoldenSideNarrow`（420×900，副屏窄栏）。
3. 用固定假数据与静态文案，避免时钟、随机数、在线状态、网络请求导致截图漂移。

## 更新与门禁

- 有意改动 UI：本地运行 `desktop\tool\update_goldens.ps1`（等价 `flutter test test/ui_golden_test.dart --update-goldens`），人工检查新图后与代码一起提交。
- CI：`quality` job 的 `flutter test` 直接比对基线；失败时上传 `golden-failure-artifacts`（基线图与失败产物，保留 7 天）。
- 新增页面/组件至少补一个窄栏（420）与一个主屏 golden；重点页面按两档视口各补一张。

## 真实窗口截屏

主终端运行时可用 `lgctl debug screenshot` 截取当前窗口并作为诊断/冒烟依据：

```powershell
lgctl debug screenshot --json                                   # 整窗，存 <数据目录>/screenshots/
lgctl debug screenshot --region left  --json                    # 左屏
lgctl debug screenshot --region right --json                    # 右屏（副屏）
lgctl debug screenshot --rect 0,0,800,600 --path D:\tmp\a.png   # 自定义区域
lgctl debug screenshot --scale 1.5 --json                       # 放大后更清晰
lgctl debug screenshot --region right --baseline D:\tmp\right.png --diffPath D:\tmp\right-diff.png --tolerance 0.002 --json
```

带 `--baseline` 时返回 `matched`、`diffPixels`、`diffRatio`、`reason`，未通过时写出差异图（变化像素标红、未变像素压灰）；脚本按 `matched` 字段判定通过与否。

冒烟脚本（主终端已运行且目标界面已打开）：

```powershell
desktop\tool\visual_smoke.ps1 -Region right -UpdateBaseline   # 首次/有意改版时更新基线
desktop\tool\visual_smoke.ps1 -Region right                   # 比对，失败退出码 1，差异图在 build/visual_smoke/
```

基线图位于 `desktop/test/visual_baselines/`，按需要提交进仓；差异图只落 `build/`，不入库。

真实窗口对比放本地或自托管 Runner（GitHub 托管 Runner 缺稳定桌面会话/GPU，容易抖动），适合发版前冒烟，不替代 golden 的 PR 门禁。
