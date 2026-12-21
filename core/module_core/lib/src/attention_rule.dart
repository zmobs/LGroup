import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart';

/// 条件提醒的比较方式。
enum AttentionComparator { gte, gt, lte, lt }

/// 提醒的投递方式。
enum AttentionDeliveryKind {
  /// 应用内轻提示，不阻塞操作。
  toast,

  /// 必须由用户手动确认的阻塞弹窗。
  confirm,

  /// 后台/最小化时用托盘提示文字，回到应用后在列表里查看。
  tray,

  /// 播放用户设置的提示音，不弹窗，事件留在提醒中心列表里。
  sound,

  /// 不弹窗不提示，只在提醒中心的列表里留一条记录。
  ///
  /// 作为全局默认方式时同时是提醒总静默：到点提醒也不写托盘、不发系统通知、
  /// 不播提示音，只在应用内横幅与列表里出现。
  silent,
}

extension AttentionDeliveryKindLabel on AttentionDeliveryKind {
  String get label => switch (this) {
    AttentionDeliveryKind.toast => '轻提示',
    AttentionDeliveryKind.confirm => '确认弹窗',
    AttentionDeliveryKind.tray => '托盘提醒',
    AttentionDeliveryKind.sound => '提示音',
    AttentionDeliveryKind.silent => '静默入列表',
  };
}

/// 规则当前所处的状态。
enum AttentionPhase {
  /// 已武装：条件成立时会触发。
  armed,

  /// 已触发，等待用户确认或复位。
  fired,

  /// 用户已确认/复位；在条件重新变为不成立前不再触发。
  acknowledged,
}

/// 一条基于数据大盘指标的条件提醒规则。
class AttentionRule {
  const AttentionRule({
    required this.id,
    required this.panelId,
    required this.metricId,
    required this.comparator,
    required this.threshold,
    this.delivery,
    this.enabled = true,
    this.runOn,
  });

  final String id;
  final String panelId;
  final String metricId;
  final AttentionComparator comparator;
  final num threshold;

  /// 为空表示跟随提醒中心的全局默认设置；旧配置里显式保存过的方式继续有效。
  final AttentionDeliveryKind? delivery;
  final bool enabled;

  /// 触发范围：只在指定设备评估触发，或账号下全部设备各自触发。
  /// null 表示旧数据 / 未指定（不限制，保持升级前行为）。
  final RunOn? runOn;

  /// 这台设备是否应该评估并触发这条规则。
  bool matchesDevice(String? localDeviceId) {
    final scope = runOn;
    return scope == null || scope.matches(localDeviceId);
  }

  bool matches(num? value) {
    if (value == null) {
      return false;
    }
    switch (comparator) {
      case AttentionComparator.gte:
        return value >= threshold;
      case AttentionComparator.gt:
        return value > threshold;
      case AttentionComparator.lte:
        return value <= threshold;
      case AttentionComparator.lt:
        return value < threshold;
    }
  }

  String get comparatorLabel {
    switch (comparator) {
      case AttentionComparator.gte:
        return '≥';
      case AttentionComparator.gt:
        return '>';
      case AttentionComparator.lte:
        return '≤';
      case AttentionComparator.lt:
        return '<';
    }
  }

  AttentionRule copyWith({
    String? id,
    String? panelId,
    String? metricId,
    AttentionComparator? comparator,
    num? threshold,
    AttentionDeliveryKind? delivery,
    bool? enabled,
    RunOn? runOn,
    bool clearDelivery = false,
  }) {
    return AttentionRule(
      id: id ?? this.id,
      panelId: panelId ?? this.panelId,
      metricId: metricId ?? this.metricId,
      comparator: comparator ?? this.comparator,
      threshold: threshold ?? this.threshold,
      delivery: clearDelivery ? null : delivery ?? this.delivery,
      enabled: enabled ?? this.enabled,
      runOn: runOn ?? this.runOn,
    );
  }

  /// 规则定义 → 提醒内核条目（`kind=condition`）。
  ///
  /// 定义存进 `reminders.json` 随账号同步；运行态仍由 AttentionRuleStore 持有。
  Reminder toReminder({
    required DateTime createdAt,
    String source = 'condition',
  }) {
    return Reminder(
      id: id,
      title: '条件提醒：$metricId',
      kind: ReminderKind.condition,
      source: source,
      severity: ReminderSeverity.info,
      scheduledAt: createdAt,
      createdAt: createdAt,
      runOn: runOn,
      delivery: _toReminderDelivery(delivery),
      condition: ReminderCondition(
        panelId: panelId,
        metricId: metricId,
        comparator: switch (comparator) {
          AttentionComparator.gte => ReminderComparator.gte,
          AttentionComparator.gt => ReminderComparator.gt,
          AttentionComparator.lte => ReminderComparator.lte,
          AttentionComparator.lt => ReminderComparator.lt,
        },
        threshold: threshold,
        enabled: enabled,
      ),
    );
  }

  /// 提醒内核条目 → 规则定义；不是条件提醒时返回 null。
  static AttentionRule? fromReminder(Reminder reminder) {
    final condition = reminder.condition;
    if (reminder.kind != ReminderKind.condition || condition == null) {
      return null;
    }
    return AttentionRule(
      id: reminder.id,
      panelId: condition.panelId,
      metricId: condition.metricId,
      comparator: switch (condition.comparator) {
        ReminderComparator.gte => AttentionComparator.gte,
        ReminderComparator.gt => AttentionComparator.gt,
        ReminderComparator.lte => AttentionComparator.lte,
        ReminderComparator.lt => AttentionComparator.lt,
      },
      threshold: condition.threshold,
      delivery: _fromReminderDelivery(reminder.delivery),
      enabled: condition.enabled,
      runOn: reminder.runOn,
    );
  }

  static ReminderDelivery? _toReminderDelivery(AttentionDeliveryKind? kind) {
    return switch (kind) {
      null => null,
      AttentionDeliveryKind.toast => ReminderDelivery.toast,
      AttentionDeliveryKind.confirm => ReminderDelivery.confirm,
      AttentionDeliveryKind.tray => ReminderDelivery.tray,
      AttentionDeliveryKind.sound => ReminderDelivery.sound,
      AttentionDeliveryKind.silent => ReminderDelivery.silent,
    };
  }

  static AttentionDeliveryKind? _fromReminderDelivery(
    ReminderDelivery? delivery,
  ) {
    return switch (delivery) {
      null => null,
      ReminderDelivery.toast => AttentionDeliveryKind.toast,
      ReminderDelivery.confirm => AttentionDeliveryKind.confirm,
      ReminderDelivery.tray => AttentionDeliveryKind.tray,
      ReminderDelivery.sound => AttentionDeliveryKind.sound,
      ReminderDelivery.silent => AttentionDeliveryKind.silent,
    };
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'panelId': panelId,
      'metricId': metricId,
      'comparator': comparator.name,
      'threshold': threshold,
      'delivery': delivery?.name,
      'enabled': enabled,
      'runOn': runOn?.toJson(),
    };
  }

  static AttentionRule? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final panelId = raw['panelId'];
    final metricId = raw['metricId'];
    final threshold = raw['threshold'];
    if (id is! String ||
        id.trim().isEmpty ||
        panelId is! String ||
        metricId is! String ||
        threshold is! num) {
      return null;
    }
    return AttentionRule(
      id: id,
      panelId: panelId,
      metricId: metricId,
      comparator: AttentionComparator.values.firstWhere(
        (item) => item.name == raw['comparator'],
        orElse: () => AttentionComparator.gte,
      ),
      threshold: threshold,
      delivery: raw['delivery'] is String
          ? AttentionDeliveryKind.values.firstWhere(
              (item) => item.name == raw['delivery'],
              orElse: () => AttentionDeliveryKind.toast,
            )
          : null,
      enabled: raw['enabled'] != false,
      runOn: RunOn.tryParse(raw['runOn']),
    );
  }
}

/// 规则的运行状态；与规则定义分开持久化，便于单独复位。
class AttentionRuleState {
  const AttentionRuleState({
    this.phase = AttentionPhase.armed,
    this.lastFiredAt,
    this.deliveredAt,
    this.acknowledgedAt,
  });

  final AttentionPhase phase;
  final DateTime? lastFiredAt;
  final DateTime? deliveredAt;
  final DateTime? acknowledgedAt;

  AttentionRuleState copyWith({
    AttentionPhase? phase,
    DateTime? lastFiredAt,
    DateTime? deliveredAt,
    DateTime? acknowledgedAt,
    bool clearLastFiredAt = false,
    bool clearDeliveredAt = false,
    bool clearAcknowledgedAt = false,
  }) {
    return AttentionRuleState(
      phase: phase ?? this.phase,
      lastFiredAt: clearLastFiredAt ? null : lastFiredAt ?? this.lastFiredAt,
      deliveredAt: clearDeliveredAt ? null : deliveredAt ?? this.deliveredAt,
      acknowledgedAt: clearAcknowledgedAt
          ? null
          : acknowledgedAt ?? this.acknowledgedAt,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'phase': phase.name,
      'lastFiredAt': lastFiredAt?.toIso8601String(),
      'deliveredAt': deliveredAt?.toIso8601String(),
      'acknowledgedAt': acknowledgedAt?.toIso8601String(),
    };
  }

  static AttentionRuleState fromJson(Object? raw) {
    if (raw is! Map) {
      return const AttentionRuleState();
    }
    return AttentionRuleState(
      phase: AttentionPhase.values.firstWhere(
        (item) => item.name == raw['phase'],
        orElse: () => AttentionPhase.armed,
      ),
      lastFiredAt: DateTime.tryParse('${raw['lastFiredAt'] ?? ''}'),
      deliveredAt: DateTime.tryParse('${raw['deliveredAt'] ?? ''}'),
      acknowledgedAt: DateTime.tryParse('${raw['acknowledgedAt'] ?? ''}'),
    );
  }
}
