/// DoBuilder 分身执行内核：纯 Dart 的能力契约、任务帧、连接、配对与凭据。
///
/// daemon（`dobuilder-agent`）与桌面主终端的分身模式共用同一份实现；
/// QuickJS、文件系统、工程执行器仍留在各自宿主，不跨进程共享单例。
/// 见 doc/satellite-runtime-architecture.md。
library;

export 'src/bot_registry.dart';
export 'src/capabilities.dart';
export 'src/connection_config.dart';
export 'src/credential_crypto.dart';
export 'src/endpoint_info.dart';
export 'src/host_info.dart';
export 'src/lan_direct_host.dart';
export 'src/metrics.dart';
export 'src/pairing_client.dart';
export 'src/protocol.dart';
export 'src/task_feed.dart';
export 'src/ws_client.dart';
