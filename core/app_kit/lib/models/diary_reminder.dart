import 'package:lgroup_reminder_core/lgroup_reminder_core.dart';

import '../core/formatters.dart';

/// 一条日记定时提醒。
///
/// 提醒以数据库为唯一数据源，绑定到具体日期与时刻，到达时间后由
/// [DiaryReminderService] 弹出系统通知。`status` 为 [statusDone] 表示
/// 这条提醒已经完成，不会再次触发；`notifiedAt` 记录实际弹通知的时间。
///
/// 提醒是独立功能，不属于 Segment，也不提供 Segment 的状态。
///
/// [remindDaily] 打开后，在到达提醒日期之前，每天按设定时刻提前提醒一次。
/// 应用内提醒横幅的一条待展示通知。
///
/// 只在内存里排队，不写入数据库；用户关闭横幅或处理完提醒后即移除。
/// [daysAhead] 不为 null 表示这是「每天提前提醒」，值为距离提醒日期的天数；
/// 为 null 表示提醒已经到点。
class DiaryReminderNotice {
  const DiaryReminderNotice({
    required this.id,
    required this.reminder,
    this.daysAhead,
    this.summaryCount,
  });

  final String id;
  final DiaryReminder reminder;
  final int? daysAhead;

  /// 启动补偿时合并展示的条数；大于 1 表示这是一条「离开期间到点」汇总，
  /// 而不是单条提醒。为 null 表示普通横幅。
  final int? summaryCount;

  bool get isAdvance => daysAhead != null;

  bool get isSummary => (summaryCount ?? 0) > 1;
}

class DiaryReminder {
  const DiaryReminder({
    required this.id,
    required this.scheduledAt,
    required this.message,
    this.status = statusPending,
    this.remindDaily = false,
    this.createdAt,
    this.completedAt,
    this.notifiedAt,
    this.kind = ReminderKind.timer,
    this.source = 'diary',
    this.sender,
    this.body = '',
    this.url,
    this.pageId = '',
    this.severity = ReminderSeverity.info,
    this.runOn,
    this.delivery,
    this.condition,
  });

  /// 待提醒：只表示这条提醒还没处理，与 Segment 的状态无关。
  static const String statusPending = 'pending';
  static const String statusDone = 'done';

  final String id;
  final DateTime scheduledAt;
  final String message;
  final String status;
  final bool remindDaily;
  final DateTime? createdAt;
  final DateTime? completedAt;
  final DateTime? notifiedAt;

  /// 定时提醒或外部事件通知；通知不参与到点调度，待用户确认后才完成。
  final ReminderKind kind;

  /// 来源标识（diary / build-watch / 其它外部应用）。
  final String source;

  /// 结构化发信人；为空时界面按 [source] 回退推导。
  final ReminderSender? sender;

  /// 通知的详情与链接；定时提醒一般不用。
  final String body;
  final String? url;

  /// 关联的日记页编号（`pg_xxx`）；为空表示不绑定任何日记页。
  final String pageId;
  final ReminderSeverity severity;

  /// 触发范围（账号级定义随账号同步后，每台设备据此判断该不该触发）。
  final RunOn? runOn;

  /// 单条投递方式；为空表示跟随提醒中心的全局默认。
  final ReminderDelivery? delivery;

  /// 条件触发参数；只有条件提醒使用。
  final ReminderCondition? condition;

  bool get isNotice => kind == ReminderKind.notice;

  bool get isCondition => kind == ReminderKind.condition;

  bool get isDone => status == statusDone;

  bool get isNotified => isDone || notifiedAt != null;

  /// 已提醒但还没确认完成：到点后等用户处理，外部通知则一直等确认。
  ///
  /// 侧栏角标、托盘计数与提醒中心都用它判断「还有几条需要看一眼」，
  /// 不再把「已经弹过」当成「已经完成」。
  bool get isAwaitingAck => !isDone && (isNotice || notifiedAt != null);

  String get dateKey => formatDateKey(scheduledAt);

  /// 用于去重缓存的指纹：编号 + 计划时间。
  ///
  /// 修改时间会生成新的指纹，因此调整到未来后可以再次提醒；
  /// 只修改文字不会重复提醒已经触发过的同一时刻。
  String get fingerprint => '$id@${scheduledAt.toIso8601String()}';

  /// 提前提醒在某一天的指纹，保证同一天只提醒一次。
  ///
  /// 与 [fingerprint] 使用不同前缀，避免和到点通知互相影响。
  String dailyFingerprint(DateTime date) => 'daily:$id@${formatDateKey(date)}';

  DiaryReminder copyWith({
    DateTime? scheduledAt,
    String? message,
    String? status,
    bool? remindDaily,
    DateTime? createdAt,
    DateTime? completedAt,
    DateTime? notifiedAt,
    ReminderKind? kind,
    String? source,
    ReminderSender? sender,
    String? body,
    String? url,
    String? pageId,
    ReminderSeverity? severity,
    RunOn? runOn,
    ReminderDelivery? delivery,
    ReminderCondition? condition,
    bool clearUrl = false,
    bool clearSender = false,
    bool clearDelivery = false,
    bool clearCondition = false,
    bool clearCompletedAt = false,
    bool clearNotifiedAt = false,
  }) {
    return DiaryReminder(
      id: id,
      scheduledAt: scheduledAt ?? this.scheduledAt,
      message: message ?? this.message,
      status: status ?? this.status,
      remindDaily: remindDaily ?? this.remindDaily,
      createdAt: createdAt ?? this.createdAt,
      completedAt: clearCompletedAt ? null : completedAt ?? this.completedAt,
      notifiedAt: clearNotifiedAt ? null : notifiedAt ?? this.notifiedAt,
      kind: kind ?? this.kind,
      source: source ?? this.source,
      sender: clearSender ? null : sender ?? this.sender,
      body: body ?? this.body,
      url: clearUrl ? null : url ?? this.url,
      pageId: pageId ?? this.pageId,
      severity: severity ?? this.severity,
      runOn: runOn ?? this.runOn,
      delivery: clearDelivery ? null : delivery ?? this.delivery,
      condition: clearCondition ? null : condition ?? this.condition,
    );
  }

  /// 数据库行。时间统一存毫秒时间戳，避免时区格式差异。
  Map<String, Object?> toRow() {
    return {
      'id': id,
      'scheduled_at': scheduledAt.millisecondsSinceEpoch,
      'message': message,
      'status': status,
      'remind_daily': remindDaily ? 1 : 0,
      'created_at': (createdAt ?? scheduledAt).millisecondsSinceEpoch,
      'completed_at': completedAt?.millisecondsSinceEpoch,
      'notified_at': notifiedAt?.millisecondsSinceEpoch,
      'page_id': pageId.trim(),
    };
  }

  static DiaryReminder? fromRow(Map<String, Object?> row) {
    final id = row['id'];
    final scheduledAtMs = row['scheduled_at'];
    if (id is! String || id.trim().isEmpty || scheduledAtMs is! int) {
      return null;
    }
    final message = row['message'];
    return DiaryReminder(
      id: id,
      scheduledAt: DateTime.fromMillisecondsSinceEpoch(scheduledAtMs),
      message: message is String && message.trim().isNotEmpty
          ? message.trim()
          : '该写日记了',
      status: row['status'] == statusDone ? statusDone : statusPending,
      remindDaily: row['remind_daily'] == 1 || row['remind_daily'] == true,
      createdAt: _dateFrom(row['created_at']),
      completedAt: _dateFrom(row['completed_at']),
      notifiedAt: _dateFrom(row['notified_at']),
      pageId: row['page_id'] is String ? (row['page_id'] as String).trim() : '',
    );
  }

  static DateTime? _dateFrom(Object? value) {
    if (value is! int) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(value);
  }

  /// 旧版 reminders.json 的格式，仅用于一次性迁移。
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'scheduledAt': scheduledAt.toIso8601String(),
      'message': message,
      'notifiedAt': notifiedAt?.toIso8601String(),
      'remindDaily': remindDaily,
    };
  }

  static DiaryReminder? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final scheduledAt = DateTime.tryParse('${raw['scheduledAt'] ?? ''}');
    if (id is! String || id.trim().isEmpty || scheduledAt == null) {
      return null;
    }
    final message = raw['message'];
    final notifiedAt = DateTime.tryParse('${raw['notifiedAt'] ?? ''}');
    return DiaryReminder(
      id: id,
      scheduledAt: scheduledAt.toLocal(),
      message: message is String && message.trim().isNotEmpty
          ? message.trim()
          : '该写日记了',
      status: notifiedAt != null ? statusDone : statusPending,
      completedAt: notifiedAt?.toLocal(),
      notifiedAt: notifiedAt?.toLocal(),
      remindDaily: raw['remindDaily'] == true,
    );
  }
}
