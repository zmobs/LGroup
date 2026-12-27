import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 写操作的免确认策略。
///
/// 这是 owner 设备上的本地策略：只有这台设备的界面能改，服务端与触发者都
/// 无法下发。高风险动作（执行自动化任务、推送工程）永远需要确认。
enum BotWriteApprovalMode {
  /// 每次都发确认卡片（默认）。
  alwaysConfirm,

  /// 首次确认后，同一请求者 + 动作在有效期内免确认。
  firstConfirmThenGrant,

  /// 受信任请求者 + 勾选的动作直接免确认。
  alwaysAllow,
}

/// 无人应答时的确认策略：显式告诉执行端「没拿到确认时怎么办」，而不是
/// 隐式地卡着或默默放行。
///
/// | 值 | 语义 | 对应 OpenBitFun 策略 |
/// |---|---|---|
/// | [failClosed] | **无人应答 → 直接拒绝**，回 `ok:false + code:confirm_timeout` | `reject-and-report` |
/// | [requestRemote] | **发远程确认卡**（走聊天室），默认；超时按 failClosed 回退 | `remote` |
/// | [autoApprove] | **完全免确认**（仅限 alwaysAllow 且受信任请求者，高风险动作仍拒绝） | `auto` |
///
/// 无头分身默认 [failClosed]：没人点卡就不执行，宁可丢任务也不冒险。
enum BotConfirmStrategy {
  /// 默认：发远程确认卡，没人点卡超时后回 `code:confirm_timeout`。
  requestRemote,

  /// 无人应答直接拒绝，不发确认卡，也不自动放行。
  failClosed,

  /// 完全免确认（仅限 alwaysAllow 模式下的低风险动作）。
  autoApprove,
}

BotWriteApprovalMode _parseMode(String? raw) {
  return switch (raw) {
    'firstConfirmThenGrant' => BotWriteApprovalMode.firstConfirmThenGrant,
    'alwaysAllow' => BotWriteApprovalMode.alwaysAllow,
    _ => BotWriteApprovalMode.alwaysConfirm,
  };
}

String _modeName(BotWriteApprovalMode mode) => switch (mode) {
  BotWriteApprovalMode.alwaysConfirm => 'alwaysConfirm',
  BotWriteApprovalMode.firstConfirmThenGrant => 'firstConfirmThenGrant',
  BotWriteApprovalMode.alwaysAllow => 'alwaysAllow',
};

/// 写操作信任策略的存储与判定。
///
/// 配置落在 `<数据目录>/chat/bot_write_policy.json`，只保存用户改过的项。
/// [RemoteBotAgent] 在发确认卡片前先问这个策略，命中则记审计后直接放行。
class BotWritePolicy extends ChangeNotifier {
  BotWritePolicy();

  static final BotWritePolicy instance = BotWritePolicy();

  static const String _fileName = 'bot_write_policy.json';
  static const int _version = 1;
  static const int defaultGrantMinutes = 30;

  /// 远程应用会话的免确认时长：首次确认后，同一任务 + 同一动作在这段时间内免确认。
  ///
  /// 与 [defaultGrantMinutes] 分开：那条是「受信任请求者 + 可勾选动作」的通用
  /// 授权，远程应用会话只对「这一条会话的这一个动作」生效，且不碰 app.invoke 的全局红线。
  static const int complexGrantMinutes = 10;

  /// 信任所有已认证终端的哨兵值。
  static const String allRequestersId = '*';

  /// 这些动作风险高，不提供任何免确认路径。
  ///
  /// `app.invoke` 会启动外部程序，等同在机器上执行任意第三方能力，
  /// 因此也不允许信任成员勾选免确认。
  static const Set<String> alwaysConfirmActionIds = <String>{
    'automation.run',
    'project.push',
    'app.invoke',
    'app.open',
    'app.launch',
    'system.power',
    'system.open_url',
    'vault.entry.create',
    'library.import',
  };

  /// 不可撤销或涉及主终端私有数据的动作：连远程应用会话的「本任务 10 分钟
  /// 免确认」窗口也不放行。
  ///
  /// 关机/重启一旦执行，聊天室、应用和网络会一起断开，事后没有补救手段；
  /// 分身写保险箱/资料库则会在主终端落库，每次都必须重新确认一次。
  static const Set<String> everyTimeConfirmActionIds = <String>{
    'system.power',
    'vault.entry.create',
    'library.import',
  };

  /// 界面上允许勾选免确认的写动作。
  static const Set<String> supportedApprovableActionIds = <String>{
    'reminder.create',
    'builtin.reminder.create',
    'builtin.reminder.ack',
    'builtin.reminder.cancel',
  };

  BotWriteApprovalMode _mode = BotWriteApprovalMode.alwaysConfirm;
  final Set<String> _trustedRequesterIds = <String>{};
  final Set<String> _approvableActionIds = <String>{};
  int _grantMinutes = defaultGrantMinutes;
  final Map<String, DateTime> _grants = <String, DateTime>{};

  /// 远程应用会话免确认授权：key = `complex|<taskId>|<actionId>`。
  final Map<String, DateTime> _complexGrants = <String, DateTime>{};
  File? _file;

  BotWriteApprovalMode get mode => _mode;
  Set<String> get trustedRequesterIds =>
      Set<String>.unmodifiable(_trustedRequesterIds);
  Set<String> get approvableActionIds =>
      Set<String>.unmodifiable(_approvableActionIds);
  int get grantMinutes => _grantMinutes;
  Map<String, DateTime> get grants =>
      Map<String, DateTime>.unmodifiable(_grants);

  bool get isReady => _file != null;

  bool get trustAllRequesters => _trustedRequesterIds.contains(allRequestersId);

  bool isTrusted(String requesterId) =>
      requesterId.isNotEmpty &&
      (_trustedRequesterIds.contains(allRequestersId) ||
          _trustedRequesterIds.contains(requesterId));

  /// 服务端已经批准时，是否允许跳过本机确认卡片。
  ///
  /// [alwaysConfirmActionIds] 里的高风险动作永远返回 false：无论 approval
  /// 来自人、主端 LLM 还是“完全信任”模式，都必须在执行端本机再确认一次。
  bool canSkipLocalConfirm({
    required String actionId,
    required String approval,
  }) {
    if (alwaysConfirmActionIds.contains(actionId)) {
      return false;
    }
    return approval.trim().isNotEmpty;
  }

  bool isApprovable(String actionId) =>
      supportedApprovableActionIds.contains(actionId) &&
      !alwaysConfirmActionIds.contains(actionId);

  String _grantKey(String requesterId, String actionId) =>
      '$requesterId|$actionId';

  /// 某个授权还剩多久；没有授权或已过期返回 null。
  Duration? remainingGrant({
    required String requesterId,
    required String actionId,
    DateTime? now,
  }) {
    final expiry = _grants[_grantKey(requesterId, actionId)];
    if (expiry == null) {
      return null;
    }
    final diff = expiry.difference(now ?? DateTime.now());
    return diff.isNegative ? null : diff;
  }

  /// 本次写操作是否可以跳过确认卡片。
  bool shouldAutoApprove({
    required String requesterId,
    required String actionId,
    DateTime? now,
  }) {
    if (_mode == BotWriteApprovalMode.alwaysConfirm) {
      return false;
    }
    if (alwaysConfirmActionIds.contains(actionId) ||
        !isTrusted(requesterId) ||
        !_approvableActionIds.contains(actionId)) {
      return false;
    }
    if (_mode == BotWriteApprovalMode.alwaysAllow) {
      return true;
    }
    return remainingGrant(
          requesterId: requesterId,
          actionId: actionId,
          now: now,
        ) !=
        null;
  }

  String _complexGrantKey(String topicId, String actionId) =>
      'complex|$topicId|$actionId';

  /// 远程应用会话里同一个动作是否还在免确认窗口内。
  ///
  /// 窗口只由「用户点过一次确认」产生（见 [recordComplexGrant]），且按任务隔离：
  /// 换任务、换动作、过期都重新确认。
  bool hasComplexGrant({
    required String topicId,
    required String actionId,
    DateTime? now,
  }) {
    if (topicId.isEmpty || actionId.isEmpty) {
      return false;
    }
    final expiry = _complexGrants[_complexGrantKey(topicId, actionId)];
    return expiry != null && expiry.isAfter(now ?? DateTime.now());
  }

  /// 用户在远程应用会话里点过「确认执行」：给这条会话的这一个动作记 10 分钟免费。
  Future<void> recordComplexGrant({
    required String topicId,
    required String actionId,
  }) async {
    if (topicId.isEmpty || actionId.isEmpty) {
      return;
    }
    _complexGrants[_complexGrantKey(topicId, actionId)] = DateTime.now().add(
      const Duration(minutes: complexGrantMinutes),
    );
    notifyListeners();
    await _persist();
    AppLogger.instance.info(
      'RemoteBot',
      '远程应用会话免确认 $complexGrantMinutes 分钟：$topicId / $actionId',
    );
  }

  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'chat'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, _fileName));
      _file = file;
      _mode = BotWriteApprovalMode.alwaysConfirm;
      _trustedRequesterIds.clear();
      _approvableActionIds.clear();
      _grantMinutes = defaultGrantMinutes;
      _grants.clear();
      _complexGrants.clear();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _mode = _parseMode(decoded['mode'] as String?);
            final trusted = decoded['trustedRequesters'];
            if (trusted is List) {
              for (final id in trusted) {
                if (id is String && id.trim().isNotEmpty) {
                  _trustedRequesterIds.add(id.trim());
                }
              }
            }
            final actions = decoded['approvableActions'];
            if (actions is List) {
              for (final id in actions) {
                if (id is String && isApprovable(id)) {
                  _approvableActionIds.add(id);
                }
              }
            }
            final minutes = decoded['grantMinutes'];
            if (minutes is int) {
              _grantMinutes = _clampMinutes(minutes);
            }
            final grants = decoded['grants'];
            if (grants is Map) {
              for (final entry in grants.entries) {
                final expiry = entry.value;
                if (entry.key is String && expiry is int) {
                  final time = DateTime.fromMillisecondsSinceEpoch(expiry);
                  if (time.isAfter(DateTime.now())) {
                    _grants[entry.key as String] = time;
                  }
                }
              }
            }
            final complexGrants = decoded['complexGrants'];
            if (complexGrants is Map) {
              for (final entry in complexGrants.entries) {
                final expiry = entry.value;
                if (entry.key is String && expiry is int) {
                  final time = DateTime.fromMillisecondsSinceEpoch(expiry);
                  if (time.isAfter(DateTime.now())) {
                    _complexGrants[entry.key as String] = time;
                  }
                }
              }
            }
          }
        }
      }
      notifyListeners();
    } catch (error, stackTrace) {
      _file = null;
      AppLogger.instance.warn(
        'RemoteBot',
        '读取写操作策略失败，按每次确认处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static int _clampMinutes(int minutes) =>
      minutes < 1 ? 1 : (minutes > 1440 ? 1440 : minutes);

  Future<void> setMode(BotWriteApprovalMode mode) async {
    if (_mode == mode) {
      return;
    }
    _mode = mode;
    notifyListeners();
    await _persist();
    AppLogger.instance.info('RemoteBot', '写操作确认策略：${_modeName(mode)}');
  }

  Future<void> setTrustedRequester(String requesterId, bool trusted) async {
    if (requesterId.isEmpty) {
      return;
    }
    final changed = trusted
        ? _trustedRequesterIds.add(requesterId)
        : _trustedRequesterIds.remove(requesterId);
    if (!changed) {
      return;
    }
    notifyListeners();
    await _persist();
  }

  Future<void> setApprovableAction(String actionId, bool enabled) async {
    if (!isApprovable(actionId)) {
      return;
    }
    final changed = enabled
        ? _approvableActionIds.add(actionId)
        : _approvableActionIds.remove(actionId);
    if (!changed) {
      return;
    }
    notifyListeners();
    await _persist();
  }

  Future<void> setGrantMinutes(int minutes) async {
    final next = _clampMinutes(minutes);
    if (_grantMinutes == next) {
      return;
    }
    _grantMinutes = next;
    notifyListeners();
    await _persist();
  }

  /// 用户点过「确认执行」后记一笔临时授权。
  Future<void> recordApproval({
    required String requesterId,
    required String actionId,
  }) async {
    if (_mode != BotWriteApprovalMode.firstConfirmThenGrant ||
        !isTrusted(requesterId) ||
        !_approvableActionIds.contains(actionId)) {
      return;
    }
    _grants[_grantKey(requesterId, actionId)] = DateTime.now().add(
      Duration(minutes: _grantMinutes),
    );
    notifyListeners();
    await _persist();
    AppLogger.instance.info(
      'RemoteBot',
      '写操作临时授权 $_grantMinutes 分钟：$requesterId / $actionId',
    );
  }

  Future<void> clearGrants() async {
    if (_grants.isEmpty && _complexGrants.isEmpty) {
      return;
    }
    _grants.clear();
    _complexGrants.clear();
    notifyListeners();
    await _persist();
    AppLogger.instance.info('RemoteBot', '已撤销全部写操作临时授权');
  }

  Future<void> resetToDefaults() async {
    _mode = BotWriteApprovalMode.alwaysConfirm;
    _trustedRequesterIds.clear();
    _approvableActionIds.clear();
    _grantMinutes = defaultGrantMinutes;
    _grants.clear();
    _complexGrants.clear();
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final file = _file;
    if (file == null) {
      return;
    }
    try {
      await writeStringAtomically(
        file,
        jsonEncode(<String, dynamic>{
          'version': _version,
          'mode': _modeName(_mode),
          'trustedRequesters': _trustedRequesterIds.toList()..sort(),
          'approvableActions': _approvableActionIds.toList()..sort(),
          'grantMinutes': _grantMinutes,
          'grants': <String, int>{
            for (final entry in _grants.entries)
              entry.key: entry.value.millisecondsSinceEpoch,
          },
          'complexGrants': <String, int>{
            for (final entry in _complexGrants.entries)
              entry.key: entry.value.millisecondsSinceEpoch,
          },
        }),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '保存写操作策略失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
