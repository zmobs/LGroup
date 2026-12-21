import 'package:flutter/foundation.dart';

/// 云端（Worker）配置变更信号。
///
/// 设置页保存 Worker 地址后自增，云端页监听后重新读取配置。
/// 云端页挂在 IndexedStack 里会被缓存，仅靠 initState 读一次配置，
/// 设置页（Navigator.push 的覆盖层）保存的地址不会自动反映过来。
final ValueNotifier<int> chatConfigRevision = ValueNotifier<int>(0);

/// 通知云端配置已变更。
void notifyChatConfigChanged() => chatConfigRevision.value++;
