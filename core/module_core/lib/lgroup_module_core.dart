/// 内置模块（提醒 / 任务中心 / 数据大盘）的纯 Dart 内核。
///
/// 提供：
/// - 与 `AppConfig` 一致的数据目录解析；
/// - `<data>/<module>/snapshot.json` 原子快照存储；
/// - 数据大盘纯 Dart 契约与条件提醒规则模型 / 存储；
/// - 提醒 / 条件规则 / 数据大盘面板配置的同步适配器（主终端与 worker 共用）；
/// - `ModuleBackends` 接口与 `builtin.*` 能力描述符。
///
/// agent 与 Flutter 各自注入 backends，能力 spec 与参数校验只写一次。
library;

export 'src/attention_event.dart';
export 'src/attention_rule.dart';
export 'src/attention_rule_store.dart';
export 'src/config_sync.dart';
export 'src/dashboard_panel_store.dart';
export 'src/dashboard_snapshot.dart';
export 'src/file_module_backends.dart';
export 'src/local_device_id.dart';
export 'src/module_backends.dart';
export 'src/module_capabilities.dart';
export 'src/module_sync_adapters.dart';
export 'src/module_sync_client.dart';
export 'src/module_sync_engine.dart';
export 'src/module_sync_ledger_store.dart';
export 'src/paths.dart';
export 'src/reminder_rule_repository.dart';
export 'src/snapshot_store.dart';
