import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import 'url_policy.dart';

/// 一个任务被授予的能力集合。
class TaskPermissions {
  const TaskPermissions({
    this.capabilities = const <TaskCapability>{},
    this.httpHosts = const <String>{},
  });

  final Set<TaskCapability> capabilities;

  /// 允许访问的主机；`app.http.get` 会同时检查这里与 [UrlPolicy]。
  final Set<String> httpHosts;

  bool allows(TaskCapability capability) => capabilities.contains(capability);
}

/// 宿主能力拒绝执行时抛出的稳定错误。
///
/// 通过 `sendMessage` 桥跨到 JS 时会变成 rejected Promise，脚本可以 try/catch。
class TaskApiException implements Exception {
  const TaskApiException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

/// 能力宿主内部共享的上下文：权限、资源限制与参数校验。
///
/// 抽出来是为了让各能力实现（http / storage / diary / tasks）不依赖宿主的
/// 外壳，既能拆文件，也能单独测试。
class TaskApiContext {
  TaskApiContext({
    required this.permissions,
    required this.urlPolicy,
    required this.client,
    required this.resolver,
    required this.maxResponseBytes,
    required this.requestTimeout,
    required this.maxHeaderCount,
    required this.maxHeaderValueLength,
    required this.storage,
    this.notifier,
    this.onStorageChanged,
    this.diaryContentReader,
    this.taskRecordsReader,
  });

  final TaskPermissions permissions;
  final UrlPolicy urlPolicy;
  final http.Client client;
  final Future<List<InternetAddress>> Function(String host) resolver;
  final int maxResponseBytes;
  final Duration requestTimeout;
  final int maxHeaderCount;
  final int maxHeaderValueLength;
  final Map<String, String> storage;
  final void Function(String title, String body)? notifier;

  /// `app.storage.set` 成功写入内存后调用，用于把值落盘。
  final Future<void> Function(Map<String, String> values)? onStorageChanged;

  /// `app.diary.read` 的数据源：按 `YYYY-MM-DD` 返回当天日记内容。
  final Future<String> Function(String dateKey)? diaryContentReader;

  /// `app.tasks.list` 的数据源：返回最近的执行记录快照（新→旧）。
  final Future<List<Map<String, Object?>>> Function(int limit)?
  taskRecordsReader;

  void requireCapability(TaskCapability capability) {
    if (!permissions.allows(capability)) {
      throw TaskApiException(
        'permission_denied',
        '任务未授权 ${capability.name} 能力',
      );
    }
  }

  static Map<String, Object?> asMap(Object? value, {required String field}) {
    if (value is Map) {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is! String) {
          throw TaskApiException('invalid_argument', '$field 的键必须是字符串');
        }
        result[key] = entry.value;
      }
      return result;
    }
    throw TaskApiException('invalid_argument', '$field 必须是对象');
  }

  static String requireString(
    Object? value, {
    required String field,
    int maxLength = 4096,
    bool trim = true,
  }) {
    if (value is! String) {
      throw TaskApiException('invalid_argument', '$field 必须是字符串');
    }
    final text = trim ? value.trim() : value;
    if (trim && text.isEmpty) {
      throw TaskApiException('invalid_argument', '$field 不能为空');
    }
    if (text.length > maxLength) {
      throw TaskApiException('invalid_argument', '$field 超过 $maxLength 个字符');
    }
    return text;
  }

  static String? optionalString(
    Object? value, {
    required String field,
    int maxLength = 4096,
  }) {
    if (value == null) {
      return null;
    }
    return requireString(value, field: field, maxLength: maxLength);
  }
}
