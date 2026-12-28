import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderDelivery, ReminderSeverity;

/// 内部模块投递的一条事件通知（投递即「待确认」，用户确认后完成）。
///
/// 面向应用内其它模块：工程构建、备份、自动化等只需描述「发生了什么」，
/// 落盘、横幅、提示音与账号同步统一由提醒中心负责。
class InternalReminderNotice {
  const InternalReminderNotice({
    required this.title,
    required this.source,
    this.body = '',
    this.id,
    this.url,
    this.severity = ReminderSeverity.info,
    this.delivery,
  });

  /// 通知标题；超过提醒内核上限时会截断。
  final String title;

  /// 通知详情，可为空。
  final String body;

  /// 来源标识；需与提醒来源目录中的稳定 id 对齐（例如 `projects`）。
  final String source;

  /// 幂等键；相同 id 只保留第一条，用于避免重复投递。
  final String? id;

  /// 可选链接，必须是 http(s) 地址。
  final String? url;

  /// 严重级别，只影响展示。
  final ReminderSeverity severity;

  /// 单条投递方式；为空时跟随提醒中心的全局默认设置。
  final ReminderDelivery? delivery;
}

/// 内部模块调用提醒中心的统一 API。
///
/// 模块通过构造函数注入本接口，或调用 [InternalReminders.postNotice]；
/// 不直接读写提醒存储，也不依赖提醒界面。
abstract interface class InternalReminderApi {
  /// 投递一条通知，返回是否新写入（同 id 已存在时返回 false）。
  Future<bool> postNotice(InternalReminderNotice notice);

  /// 同步某一来源的「活跃待确认通知」集合：
  /// - [active] 里新增的条目静默写入（不弹横幅/提示音），出现在提醒中心待确认；
  /// - 该来源下已不在 [active] 里的未完成通知自动标记完成。
  ///
  /// 适合「随着外部状态变化而出现/消失」的待确认项（例如权限确认卡）。
  Future<void> syncNotices({
    required String source,
    required Map<String, InternalReminderNotice> active,
  });
}

/// 内部提醒 API 的进程级入口：组合根在启动时绑定实现，
/// 没有直接注入的模块（例如页面内按需创建的工程服务）也能投递提醒。
abstract final class InternalReminders {
  static InternalReminderApi? _current;

  static InternalReminderApi? get current => _current;

  /// 绑定当前提醒实现；通常在组合根创建提醒服务后调用。
  static void bind(InternalReminderApi api) {
    _current = api;
  }

  /// 解除绑定；仅当当前绑定的就是 [api] 时生效，避免误清掉新的实现。
  static void unbind(InternalReminderApi api) {
    if (identical(_current, api)) {
      _current = null;
    }
  }

  /// 通过当前绑定的实现投递一条通知；尚未绑定时返回 false。
  static Future<bool> postNotice(InternalReminderNotice notice) async {
    final api = _current;
    if (api == null) {
      return false;
    }
    return api.postNotice(notice);
  }
}
