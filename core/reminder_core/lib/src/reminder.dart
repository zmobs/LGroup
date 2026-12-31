/// 一条提醒/通知的内核模型。
///
/// [ReminderKind.timer] 是用户给自己设的到点提醒；[ReminderKind.notice] 是
/// 外部应用投递的事件通知（构建结果、任务失败……），它不需要"到点"，而是
/// 一直待处理直到被确认。两者共用同一份存储与 CLI，避免出现两套口径。
library;

import 'run_on.dart';
import 'sender.dart';

/// 提醒类型。
enum ReminderKind {
  /// 到点提醒：到 `scheduledAt` 才该展示，展示后即可视为完成。
  timer,

  /// 事件通知：投递即待处理，需要显式 ack（或取消）才结束。
  notice,

  /// 条件提醒：指标满足规则时触发，由千里眼观测层评估。
  condition,
}

/// 条件触发器的比较方式；与 `AttentionComparator` 同名同义。
enum ReminderComparator { gte, gt, lte, lt }

/// 条件触发器：引用一个指标，而不是自己访问数据源。
class ReminderCondition {
  const ReminderCondition({
    required this.panelId,
    required this.metricId,
    required this.comparator,
    required this.threshold,
    this.enabled = true,
  });

  final String panelId;
  final String metricId;
  final ReminderComparator comparator;
  final num threshold;
  final bool enabled;

  ReminderCondition copyWith({
    String? panelId,
    String? metricId,
    ReminderComparator? comparator,
    num? threshold,
    bool? enabled,
  }) {
    return ReminderCondition(
      panelId: panelId ?? this.panelId,
      metricId: metricId ?? this.metricId,
      comparator: comparator ?? this.comparator,
      threshold: threshold ?? this.threshold,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'panelId': panelId,
    'metricId': metricId,
    'comparator': comparator.name,
    'threshold': threshold,
    'enabled': enabled,
  };

  static ReminderCondition? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final panelId = '${raw['panelId'] ?? ''}'.trim();
    final metricId = '${raw['metricId'] ?? ''}'.trim();
    final threshold = raw['threshold'];
    if (panelId.isEmpty || metricId.isEmpty || threshold is! num) {
      return null;
    }
    return ReminderCondition(
      panelId: panelId,
      metricId: metricId,
      comparator: _comparatorFromName('${raw['comparator'] ?? ''}'),
      threshold: threshold,
      enabled: raw['enabled'] != false,
    );
  }

  static ReminderComparator _comparatorFromName(String name) {
    for (final comparator in ReminderComparator.values) {
      if (comparator.name == name) {
        return comparator;
      }
    }
    return ReminderComparator.gte;
  }
}

/// 严重级别，只影响展示，不改变生命周期。
enum ReminderSeverity { info, warn, error }

/// 单条提醒的投递方式；为空表示跟随全局默认。
///
/// 内核只存稳定 id，中文文案与具体投递动作由宿主（Flutter / daemon）映射：
/// - `toast` 应用内轻提示；`confirm` 需用户确认；
/// - `tray` 托盘提示；`sound` 只播提示音；`silent` 只留在列表。
enum ReminderDelivery { toast, confirm, tray, sound, silent }

/// 生命周期：待处理 / 已完成（定时提醒触发或用户确认后）。
enum ReminderStatus { pending, done }

/// 字段长度与数量上限；聊天能力、CLI、服务端信箱发信共用同一口径。
abstract final class ReminderLimits {
  static const int titleMaxLength = 64;
  static const int bodyMaxLength = 2048;
  static const int sourceMaxLength = 64;
  static const int senderNameMaxLength = 64;
  static const int senderIdMaxLength = 64;
  static const int idMaxLength = 120;
}

/// 一条提醒。
class Reminder {
  const Reminder({
    required this.id,
    required this.title,
    required this.kind,
    required this.source,
    required this.severity,
    required this.scheduledAt,
    required this.createdAt,
    this.body = '',
    this.url,
    this.pageId = '',
    this.sender,
    this.remindDaily = false,
    this.runOn,
    this.delivery,
    this.condition,
    this.announcedAt,
    this.completedAt,
    this.status = ReminderStatus.pending,
  });

  /// 稳定标识；外部应用可以用自己的业务键（例如 `build:repo:57`）当 id 实现幂等。
  final String id;
  final String title;
  final String body;
  final String? url;

  /// 关联的日记页编号（`pg_xxx`）；为空表示不绑定任何日记页。
  ///
  /// 提醒定义随账号同步，但日记正文只在本机，别的终端上找不到这一页时按未绑定处理。
  final String pageId;
  final ReminderKind kind;

  /// 投递来源/通道（自由字符串，旧字段）。
  final String source;

  /// 结构化发信人；为空表示旧数据，由客户端按 [source] 回退推导。
  final ReminderSender? sender;
  final ReminderSeverity severity;
  final DateTime scheduledAt;
  final DateTime createdAt;

  /// 定时提醒的「每天提前提醒」开关（日记提醒沿用这个语义）。
  final bool remindDaily;

  /// 触发范围：只在指定设备触发，还是账号下全部设备各自触发。
  ///
  /// 为 null 表示旧数据 / 未指定（不限制，保持升级前行为）；新建提醒默认绑定
  /// 创建它的设备（`RunOn.one(deviceId)`）。
  final RunOn? runOn;

  /// 单条投递方式；为空表示跟随全局默认设置。
  final ReminderDelivery? delivery;

  /// 条件触发器的参数；只有 [ReminderKind.condition] 使用。
  final ReminderCondition? condition;

  /// 客户端（提醒中心 UI）展示过的时刻；只用于去重，不改变待处理状态。
  final DateTime? announcedAt;

  /// 完成时刻：定时提醒到点触发，或用户确认。
  final DateTime? completedAt;
  final ReminderStatus status;

  bool get isDone => status == ReminderStatus.done;

  /// 定时提醒是否已到点；通知类永远不"到点"。
  bool isDue(DateTime now) =>
      kind == ReminderKind.timer &&
      status == ReminderStatus.pending &&
      !scheduledAt.isAfter(now);

  Reminder copyWith({
    String? title,
    String? body,
    String? url,
    String? pageId,
    ReminderKind? kind,
    String? source,
    ReminderSender? sender,
    ReminderSeverity? severity,
    DateTime? scheduledAt,
    DateTime? createdAt,
    bool? remindDaily,
    RunOn? runOn,
    ReminderDelivery? delivery,
    ReminderCondition? condition,
    DateTime? announcedAt,
    DateTime? completedAt,
    ReminderStatus? status,
    bool clearUrl = false,
    bool clearSender = false,
    bool clearDelivery = false,
    bool clearCondition = false,
    bool clearCompletedAt = false,
  }) {
    return Reminder(
      id: id,
      title: title ?? this.title,
      body: body ?? this.body,
      url: clearUrl ? null : url ?? this.url,
      pageId: pageId ?? this.pageId,
      kind: kind ?? this.kind,
      source: source ?? this.source,
      sender: clearSender ? null : sender ?? this.sender,
      severity: severity ?? this.severity,
      scheduledAt: scheduledAt ?? this.scheduledAt,
      createdAt: createdAt ?? this.createdAt,
      remindDaily: remindDaily ?? this.remindDaily,
      runOn: runOn ?? this.runOn,
      delivery: clearDelivery ? null : delivery ?? this.delivery,
      condition: clearCondition ? null : condition ?? this.condition,
      announcedAt: announcedAt ?? this.announcedAt,
      completedAt: clearCompletedAt ? null : completedAt ?? this.completedAt,
      status: status ?? this.status,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'source': source,
    'sender': sender?.toJson(),
    'title': title,
    'body': body,
    'url': url,
    'pageId': pageId,
    'severity': severity.name,
    'remindDaily': remindDaily,
    'runOn': runOn?.toJson(),
    'delivery': delivery?.name,
    'condition': condition?.toJson(),
    // 统一存 UTC（带 Z），跨机器/跨时区读回来不会歧义；读入时转回本地时间。
    'scheduledAt': scheduledAt.toUtc().toIso8601String(),
    'createdAt': createdAt.toUtc().toIso8601String(),
    'announcedAt': announcedAt?.toUtc().toIso8601String(),
    'completedAt': completedAt?.toUtc().toIso8601String(),
    'status': status.name,
  };

  /// 宽松解析：结构不对返回 null，未知字段忽略。
  static Reminder? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = '${raw['id'] ?? ''}'.trim();
    final title = '${raw['title'] ?? ''}'.trim();
    final scheduledAt = DateTime.tryParse('${raw['scheduledAt'] ?? ''}');
    if (id.isEmpty || title.isEmpty || scheduledAt == null) {
      return null;
    }
    final createdAt =
        DateTime.tryParse('${raw['createdAt'] ?? ''}') ?? scheduledAt;
    final url = '${raw['url'] ?? ''}'.trim();
    return Reminder(
      id: id,
      title: title,
      body: '${raw['body'] ?? ''}',
      url: url.isEmpty ? null : url,
      pageId: '${raw['pageId'] ?? ''}'.trim(),
      kind: _kindFromName('${raw['kind'] ?? ''}'),
      source: '${raw['source'] ?? ''}'.trim().isEmpty
          ? 'manual'
          : '${raw['source']}'.trim(),
      sender: ReminderSender.fromJson(raw['sender']),
      severity: _severityFromName('${raw['severity'] ?? ''}'),
      remindDaily: raw['remindDaily'] == true,
      runOn: RunOn.tryParse(raw['runOn']),
      delivery: _deliveryFromName('${raw['delivery'] ?? ''}'),
      condition: ReminderCondition.fromJson(raw['condition']),
      scheduledAt: scheduledAt.toLocal(),
      createdAt: createdAt.toLocal(),
      announcedAt: _dateOrNull(raw['announcedAt']),
      completedAt: _dateOrNull(raw['completedAt']),
      status: '${raw['status'] ?? ''}' == ReminderStatus.done.name
          ? ReminderStatus.done
          : ReminderStatus.pending,
    );
  }

  static DateTime? _dateOrNull(Object? value) {
    final parsed = DateTime.tryParse('${value ?? ''}');
    return parsed?.toLocal();
  }

  static ReminderKind _kindFromName(String name) {
    for (final kind in ReminderKind.values) {
      if (kind.name == name) {
        return kind;
      }
    }
    // 旧数据没有 kind 字段：默认按定时提醒处理，保持既有语义。
    return ReminderKind.timer;
  }

  static ReminderDelivery? _deliveryFromName(String name) {
    for (final delivery in ReminderDelivery.values) {
      if (delivery.name == name) {
        return delivery;
      }
    }
    return null;
  }

  static ReminderSeverity _severityFromName(String name) {
    for (final severity in ReminderSeverity.values) {
      if (severity.name == name) {
        return severity;
      }
    }
    return ReminderSeverity.info;
  }
}
