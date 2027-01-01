/// LGroup 任务内核（纯 Dart）。
///
/// 包含两层：
/// 1. 任务契约：「任务状态怎么叫、一条任务长什么样、一次快照的 JSON 字段」；
/// 2. 任务定义与存储：自动化任务定义（脚本、触发、能力、启停）与
///    `automation_tasks.json` 的读写。定义只属于本机，不随账号同步、不进备份；
/// 3. 运行实例登记表：进程内可取消运行的登记与中断入口（按宿主进程隔离）；
/// 4. 通用周期任务调度器：宿主内系统级周期任务的统一注册、定时与分发。
///
/// 为什么是一个独立包：主终端（`lib/`）、无头 agent（`agent/`）与 Flutter 分身
/// 控制台都要读同一份任务数据，而 `agent/` 不 import 主仓 `lib/`、`modules/task`
/// 也不允许依赖 Flutter。契约放任意一侧另一边都用不到，只能放这里。
library;

export 'src/automation_task.dart';
export 'src/automation_task_store.dart';
export 'src/automation_trigger.dart';
export 'src/periodic_task_scheduler.dart';
export 'src/run_registry.dart';
export 'src/task_definition.dart';
export 'src/task_entry.dart';
export 'src/task_outcome.dart';
export 'src/task_priority.dart';
export 'src/task_runtime_view.dart';
export 'src/task_scope.dart';
export 'src/task_snapshot.dart';
export 'src/task_spec.dart';
export 'src/task_state.dart';
