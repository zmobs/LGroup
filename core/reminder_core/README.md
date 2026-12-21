# dobuilder_reminder_core

DoBuilder 提醒中心的**内核**：模型、文件存储、用例与 `remind` CLI。纯 Dart，
不 import Flutter、不依赖 sqflite；Flutter 的提醒中心页面是它的一个客户端，
外部应用通过 CLI 使用同一套能力。

## 为什么是 CLI 优先

- 提醒的"事实来源"不应该只活在一个 GUI 进程里：应用没开时，外部应用也要能投递；
- 外部应用不需要知道数据目录、JSON 编码、去重规则——调一条命令拿回执即可；
- UI 只负责展示与交互，规则（幂等、去重、完成语义、校验）都在这一层。

## 模型

| 字段 | 说明 |
|---|---|
| `id` | 稳定标识；外部应用可用业务键（如 `build:repo:57`）实现幂等 |
| `kind` | `timer` 到点提醒 / `notice` 事件通知（投递即待处理，需 ack） |
| `title` | ≤80 字，列表第一行 |
| `body` | 详情，≤4000 字 |
| `url` | 可选 http(s) 链接 |
| `severity` | `info` / `warn` / `error` |
| `source` | 来源应用标识 |
| `scheduledAt` / `createdAt` / `announcedAt` / `completedAt` | UTC 存储，读回转本地 |
| `status` | `pending` / `done` |

## 存储

`<数据目录>/reminders/reminders.json`，格式：

```json
{"schemaVersion": 1, "reminders": [ ... ]}
```

- 读写都在 `<文件>.lock` 的跨进程排他锁里；进程内还有一条串行队列，避免
  同一进程并发读-改-写互相覆盖；
- 写入是「临时文件 + rename」，读者不会看到半截 JSON；
- 文件损坏时抛 `ReminderStoreException`，不静默清空。

## CLI

```bash
# 构建结果通知（幂等：同 --dedupe 只留一条）
remind add --title "构建失败 #57" --body "quality、agent" \
  --url https://github.com/zmobs/do-builder-copy/actions/runs/57 \
  --severity error --source build-watch --dedupe "build:o/r:57" --json

remind list --status pending --json
remind show <id> --json
remind ack <id> --json
remind cancel <id> --json
remind import [目录]        # 兼容旧的文件收件箱
remind dirs --json          # 排查数据目录/存储路径
```

- `--json` 输出信封：`{"ok":true,"data":…}` / `{"ok":false,"code":…,"error":…}`；
- 退出码：`0` 成功、`2` 参数错误、`3` 存储错误、`4` 找不到、`1` 其它；
- 相对时间：`--in 10m` / `2h` / `1d`（也接受 `1h30m`）。

## 编译

```powershell
powershell -NoProfile -File scripts/build_remind_cli.ps1
```

```bash
bash scripts/build_remind_cli.sh
```

产物默认在 `dist/remind/`，可直接分发给外部应用。

## 门禁

```bash
cd packages/reminder_core
dart pub get && dart format --output=none --set-exit-if-changed . && dart analyze && dart test
```

`test/no_flutter_import_test.dart` 守住反向依赖：出现 Flutter / 主力端 import 即失败。
