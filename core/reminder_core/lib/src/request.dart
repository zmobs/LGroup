import 'relative_time.dart';
import 'reminder.dart';
import 'run_on.dart';

/// 一条待落库的提醒请求：把能力入参解析成规范结构，不负责持久化。
///
/// agent 的聊天能力、`remind` CLI 与 module_core 的 `builtin.reminder.create`
/// 共用这份解析，避免各处各写一套字数 / 相对时间 / 二选一的口径。
class ReminderRequest {
  const ReminderRequest({
    required this.message,
    required this.scheduledAt,
    this.remindDaily = false,
    this.runOn,
    this.delivery,
  });

  final String message;
  final DateTime scheduledAt;
  final bool remindDaily;

  /// 触发范围；未指定时为 null（由存储层按旧语义不限制触发，或调用方已按
  /// 本机 deviceId 默认绑定）。
  final RunOn? runOn;

  /// 单条投递方式；为 null 时跟随全局默认设置。
  final ReminderDelivery? delivery;

  Map<String, Object?> toJson() => <String, Object?>{
    'message': message,
    'scheduledAt': scheduledAt.toIso8601String(),
    'remindDaily': remindDaily,
    'runOn': runOn?.toJson(),
    'delivery': delivery?.name,
  };
}

/// 解析/校验失败；文案可直接回给用户或模型。
class ReminderArgumentException implements Exception {
  const ReminderArgumentException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 把 `reminder.create` 的 args 解析成规范请求。
///
/// 规则：message 必填且 ≤[ReminderLimits.titleMaxLength]（64）字；`in`
/// （兼容别名 `delay`）与 `scheduledAt` 二选一；计划时间必须晚于 [now]；
/// `delivery` 可选，取值见 [ReminderDelivery]；提醒不再支持标签，传入 `tags`
/// 会被明确拒绝而不是静默忽略。
ReminderRequest parseReminderRequest(
  Map<String, dynamic> args, {
  required DateTime now,
  String? defaultDeviceId,
}) {
  final rawMessage = args['message'];
  final message = rawMessage is String ? rawMessage.trim() : '';
  if (message.isEmpty) {
    throw const ReminderArgumentException('提醒内容不能为空');
  }
  if (message.length > ReminderLimits.titleMaxLength) {
    throw ReminderArgumentException(
      '提醒内容最多 ${ReminderLimits.titleMaxLength} 个字',
    );
  }

  final incoming = args['in'];
  final rawRelative = incoming is String && incoming.trim().isNotEmpty
      ? incoming
      : args['delay'];
  final relativeText = rawRelative is String ? rawRelative.trim() : '';
  final rawScheduledAt = args['scheduledAt'];
  final absoluteText = rawScheduledAt is String ? rawScheduledAt.trim() : '';
  if (relativeText.isEmpty == absoluteText.isEmpty) {
    throw const ReminderArgumentException(
      '请提供 in（相对时间）或 scheduledAt（ISO 时间），且只能选一个',
    );
  }

  late final DateTime scheduledAt;
  if (relativeText.isNotEmpty) {
    try {
      scheduledAt = resolveReminderRelativeTime(relativeText, now);
    } on ReminderRelativeTimeException catch (error) {
      throw ReminderArgumentException(error.reason);
    }
  } else {
    final parsed = DateTime.tryParse(absoluteText);
    if (parsed == null) {
      throw const ReminderArgumentException('scheduledAt 不是有效的 ISO 8601 时间');
    }
    scheduledAt = parsed.toLocal();
  }
  if (!scheduledAt.isAfter(now)) {
    throw const ReminderArgumentException('提醒时间必须晚于当前时间');
  }

  final rawTags = args['tags'];
  if (rawTags is List && rawTags.isNotEmpty) {
    throw const ReminderArgumentException('提醒不再支持标签');
  }

  RunOn? runOn;
  final rawRunOn = args['runOn'];
  if (rawRunOn != null) {
    final parsed = RunOn.tryParse(rawRunOn);
    if (parsed == null) {
      throw const ReminderArgumentException(
        'runOn 格式不正确：应为 {"scope":"all"} 或 {"scope":"one","deviceId":"dev_..."}',
      );
    }
    runOn = parsed;
  } else {
    final deviceId = defaultDeviceId?.trim() ?? '';
    if (deviceId.isNotEmpty) {
      // 未显式指定时绑定创建它的终端，避免账号同步后多台设备同时触发。
      runOn = RunOn.one(deviceId);
    }
  }

  ReminderDelivery? delivery;
  final rawDelivery = args['delivery'];
  if (rawDelivery != null) {
    final text = rawDelivery is String ? rawDelivery.trim().toLowerCase() : '';
    ReminderDelivery? matched;
    for (final candidate in ReminderDelivery.values) {
      if (candidate.name == text) {
        matched = candidate;
        break;
      }
    }
    if (matched == null) {
      throw const ReminderArgumentException(
        'delivery 只能是 toast / confirm / tray / sound / silent',
      );
    }
    delivery = matched;
  }

  return ReminderRequest(
    message: message,
    scheduledAt: scheduledAt,
    remindDaily: args['remindDaily'] == true,
    runOn: runOn,
    delivery: delivery,
  );
}
