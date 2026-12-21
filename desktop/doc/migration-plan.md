# DoBuilder → LBuilder 多仓迁移记录

> 迁移已完成。目录名在实施后又有调整：`main-app` → `LGroup`、`agent-worker` → `lg-agent-worker`、
> `admin` → `lg-admin`、`server` → `lg-server`；`weex-lite` 已删除（内容与 `LGroup` 内副本完全一致）。
> 本文是最初方案的归档，路径已按最终形态书写。
>
> 说明：本文原始版本在整理工作区根目录时被误删，此处为事后重建的精简版，保留了决策、路径改动与验证结论。

## 1. 背景与决策

源仓库 `D:\DQQ\DoBuilder`（Flutter 单仓 + 共享 Dart 包 + 独立 worker 子仓）拆成多仓，
统一放在工作区 `D:\DQQ\LBuilder` 下。源仓只读，不做改动。

| 事项 | 决定 |
| --- | --- |
| `LGroup`（原 main-app） | **公开**，托管 GitHub `zmobs/LGroup`；对外构建入口 |
| `lg-agent-worker` | **私有**（GitHub，远端仍叫 `dobuilder-agent-worker`） |
| `lg-admin` / `lg-server` | 私有，托管 Gitee |
| `weex-lite` | 曾独立成仓，后删除：协议与模板以 `LGroup` 为唯一源 |
| worker 源码位置 | 保留原结构整体搬（`agent/ packages/ tool/ doc/`），不按 core/platform 重排 |

## 2. 最终目录

```
LBuilder/
├─ LGroup/                # 公开仓：core/ + desktop/ + mobile/ + .github/
│  ├─ core/               # 18 个纯 Dart 包（原 packages/ 平铺）
│  ├─ desktop/            # Flutter 项目根（lib/ test/ windows/ macos/ tool/ doc/ plugins/）
│  ├─ mobile/             # 鸿蒙 ArkTS 工程（原 harmony_primary/）
│  └─ .github/workflows/  # ci.yaml / build-agents.yml / build-satellite.yml
├─ lg-agent-worker/       # 无头 worker（私有，独立 git 仓）
├─ lg-admin/              # 统一管理台（原 manage_console）
├─ lg-server/             # Cloudflare 服务端 + server_manager（Go）
├─ README.md              # 工作区说明（不在版本管理内）
└─ status.ps1             # 各仓状态一览（不在版本管理内）
```

## 3. 关键路径改动

| 文件 | 改动 |
| --- | --- |
| `desktop/pubspec.yaml` | 17 条 `path: packages/x` → `path: ../core/x` |
| `core/*/pubspec.yaml` | 不改（同级平铺后 `../xxx` 仍有效） |
| `desktop/tool/check.ps1` | `packages/xxx` → `../core/xxx`；移除 server / admin 门禁段 |
| `desktop/tool/architecture_guard.dart` | 扫描根与报告前缀改为 `../core/app_kit/lib` |
| `desktop/analysis_options.yaml` | 排除 `../core/**`，去掉 admin/manage/worker 项 |
| `desktop/scripts/build_windows.ps1` | worker 仓解析：`DOBUILDER_WORKER_DIR` → `../../lg-agent-worker` → 旧布局；无 worker 时可跳过打包 |
| `desktop/scripts/package_worker_windows.ps1` | 同上三级解析；`worker_release.json` 的 commit 校验保留 |
| `desktop/scripts/worker_release.json` | 锁定 commit 更新为当前 worker HEAD |
| `desktop/.github` | 上移到 `LGroup/.github`：`ci.yaml` 改 `desktop/` + `core/*` 路径并移除 server/admin job；`build-agents.yml` 加 `working-directory: desktop` |
| `lg-admin/pubspec.yaml` | `../packages/x` → `../LGroup/core/x` |
| `lg-agent-worker/agent/pubspec.yaml` | 10 条 `../../packages/x` → `../packages/x`（原来指向主仓，单独 clone 解析不到） |
| `lg-agent-worker/tool/sync_*` | 源目录支持 `LGroup/core` 与 `LGroup/desktop/assets`，默认取 `../LGroup` |
| 测试 | `platform_catalog_parity_test` / `data_query_domain_parity_test` 读 `../lg-server/src/*`，缺失时跳过；`app_core` fixture 增加 `../../desktop/assets/apps/snapshot.json` 候选；`chat_core` 的结构门禁扫描 `core/chat_core`、`desktop/lib`、`mobile`、`../lg-agent-worker/agent/lib` |

## 4. 迁移时排除/重建的内容

- 产物：`build/ dist/ .dart_tool/ node_modules/ oh_modules/ .wrangler*/ .hvigor/ .cache/`
- IDE 与本地状态：`.idea/ .trae/ .workbuddy/ .deveco/ .dobuilder/ *.iml`、Flutter 的 `.flutter-plugins-dependencies`
- 日志：根目录 `*.log`、`.dsh-tmp-*`
- 敏感：`mobile/.sign/`、`lg-server/.dev.vars`（本地另存，均已 gitignore）
- 运行时数据：`%APPDATA%\DoBuilder\data` 与本次迁移无关

## 5. 验证结果（迁移完成时）

| 项目 | 结果 |
| --- | --- |
| `desktop` `flutter pub get` / `analyze` / `format` | 通过（0 issue） |
| `desktop` `flutter test` | 2284 通过；仅 `settings_test.dart: shows the read-only terminal platform page` 失败，**源仓同样失败** |
| `desktop` `flutter build windows --release` | 成功 |
| core 18 包 `dart test` + `app_kit` `flutter test` | 全部通过 |
| `lg-admin` pub get / analyze / test | 通过 |
| `lg-server` `npm ci` / `typecheck` / `test` | 通过（36 个测试） |
| `lg-agent-worker` pub get / analyze / test | 通过；`device_probe_test` 的 `chmod` 用例在 Windows 失败，源位置同样失败 |
| `mobile` `devecocli build` | 成功（跳过签名） |

## 6. 后续约定

- worker 产物由 `LGroup/.github/workflows/build-satellite.yml` 用只读凭据构建，配置见
  `desktop/doc/satellite-ci.md`；产物按 SHA 对应，不提交进任何仓。
- 官方插件源码只在 `LGroup/desktop/plugins`；运行时插件在数据目录。
- `agent_protocol` 在 `LGroup/core` 与 `lg-agent-worker/packages` 各一份，改协议要两边同步。
- 历史分支与 stash 已确认全部合入 `main`，随旧仓删除不丢内容。
