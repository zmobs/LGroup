import 'package:dobuilder_chat_core/dobuilder_chat_core.dart' as core;

import 'chat_logger_adapter.dart';

/// 本机可对外展示的地址（IPv4 优先），随设备档案上报给云端。
///
/// 实现已下沉到 `packages/chat_core`（daemon 也要算本机地址），这里只把
/// 日志接到主工程的 `AppLogger`，调用点保持不变。
Future<List<String>> localAddressStrings({int limit = 3}) =>
    core.localAddressStrings(limit: limit, logger: appChatLogger);
