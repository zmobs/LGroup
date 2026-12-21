/// 到点事项的触发范围：只在一台设备触发，或账号下所有在线设备各自触发。
///
/// 账号级定义（提醒、条件提醒规则）随账号同步后，每台设备都持有一份副本；
/// 触发前用 [matches] 判断这台设备该不该处理，避免「同一件事在多台设备同时弹」。
///
/// JSON 形状（同时用于账号同步与 `builtin.reminder.create` 的 `runOn` 入参）：
/// ```json
/// {"scope": "one", "deviceId": "dev_abc123"}
/// {"scope": "all"}
/// ```
class RunOn {
  /// 只在一台设备触发；[deviceId] 取创建它的设备（`device.json` 的 `dev_<hex>`）。
  const RunOn.one(String this.deviceId) : scope = RunOnScope.one;

  /// 每台在线设备各自触发（提醒靠状态同步去重，仍有并发窗口可能多弹一次）。
  const RunOn.all() : scope = RunOnScope.all, deviceId = null;

  final RunOnScope scope;

  /// [scope] 为 [RunOnScope.one] 时的目标设备；[RunOnScope.all] 时为 null。
  final String? deviceId;

  bool get isAll => scope == RunOnScope.all;

  /// 这台设备是否应该触发。旧的没有 `runOn` 字段的提醒按 null 处理（不限制），
  /// 由调用方决定；这里只判断已带范围的定义。
  bool matches(String? localDeviceId) {
    if (scope == RunOnScope.all) {
      return true;
    }
    final target = deviceId?.trim() ?? '';
    final local = localDeviceId?.trim() ?? '';
    if (target.isEmpty || local.isEmpty) {
      return false;
    }
    return target == local;
  }

  Map<String, Object?> toJson() => switch (scope) {
    RunOnScope.all => <String, Object?>{'scope': 'all'},
    RunOnScope.one => <String, Object?>{'scope': 'one', 'deviceId': deviceId},
  };

  /// 宽松解析（存储用）：格式不对返回 null，老数据没有字段也返回 null。
  static RunOn? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final scope = '${raw['scope'] ?? ''}'.trim().toLowerCase();
    if (scope == 'all') {
      return const RunOn.all();
    }
    if (scope == 'one') {
      final id = '${raw['deviceId'] ?? ''}'.trim();
      if (id.isEmpty) {
        return null;
      }
      return RunOn.one(id);
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is RunOn && other.scope == scope && other.deviceId == deviceId;

  @override
  int get hashCode => Object.hash(scope, deviceId);

  @override
  String toString() => switch (scope) {
    RunOnScope.all => 'RunOn.all',
    RunOnScope.one => 'RunOn.one($deviceId)',
  };
}

/// 触发范围类型。
enum RunOnScope { one, all }
