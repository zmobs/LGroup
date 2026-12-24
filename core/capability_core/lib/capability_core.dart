/// LGroup 能力模块：纯 Dart 的能力描述符、注册表、可用性策略与文档渲染。
///
/// daemon、CLI、QuickJS 与 Flutter 宿主都从这里取同一份能力描述；
/// 具体执行器（进程调用、UI 会话、原生库）留在各宿主，不跨进程共享单例。
/// 见 doc/capability-module-plan.md。
library;

export 'src/capability_catalog.dart';
export 'src/capability_docs.dart';
export 'src/capability_dynamic.dart';
export 'src/capability_registry.dart';
export 'src/capability_sessions.dart';
export 'src/canonical_capability_ids.dart';
export 'src/capability_spec.dart';
export 'src/capability_types.dart';
export 'src/module_capability_specs.dart';
export 'src/remote_projection.dart';
export 'src/shared_capability_specs.dart';
