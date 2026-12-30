import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../core/secret_protector.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';

/// 账号接口失败；[message] 可直接展示给用户。
class AccountException implements Exception {
  const AccountException(this.message, {this.code = ''});

  final String message;
  final String code;

  @override
  String toString() => message;
}

class AccountUser {
  const AccountUser({
    required this.id,
    required this.email,
    required this.role,
    this.displayName = '',
    this.avatar = '',
    this.userCode = '',
  });

  final String id;
  final String email;
  final String role;

  /// 共享聊天室显示名；空串由服务端回落到邮箱前缀。
  final String displayName;

  /// 账号资料头像 id；空串表示名字首字。
  final String avatar;

  /// 用户公开标识（`L-12345678`），仅本人可见，用于外部应用定向发信。
  final String userCode;

  bool get isOwner => role == 'owner';

  AccountUser copyWith({
    String? displayName,
    String? avatar,
    String? userCode,
  }) {
    return AccountUser(
      id: id,
      email: email,
      role: role,
      displayName: displayName ?? this.displayName,
      avatar: avatar ?? this.avatar,
      userCode: userCode ?? this.userCode,
    );
  }

  static AccountUser? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final email = value['email'];
    if (id is! String || id.isEmpty || email is! String || email.isEmpty) {
      return null;
    }
    return AccountUser(
      id: id,
      email: email,
      role: value['role'] is String ? value['role'] as String : 'member',
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : '',
      avatar: value['avatar'] is String ? value['avatar'] as String : '',
      userCode: value['userCode'] is String ? value['userCode'] as String : '',
    );
  }
}

/// 一次登录后的会话；access 1 小时、refresh 30 天（服务端轮换）。
class AccountSession {
  const AccountSession({
    required this.serverUrl,
    required this.access,
    required this.refresh,
    required this.accessExpiresAt,
    required this.refreshExpiresAt,
    required this.user,
    this.displayName = '',
  });

  final String serverUrl;
  final String access;
  final String refresh;
  final DateTime accessExpiresAt;
  final DateTime refreshExpiresAt;
  final AccountUser user;

  /// 共享聊天室里显示的昵称；空串由服务端回落到邮箱前缀。
  final String displayName;

  bool get accessExpired => DateTime.now().isAfter(accessExpiresAt);

  bool get accessSoonExpired =>
      DateTime.now().add(const Duration(minutes: 5)).isAfter(accessExpiresAt);

  AccountSession copyWith({
    String? access,
    String? refresh,
    DateTime? accessExpiresAt,
    DateTime? refreshExpiresAt,
    String? displayName,
    AccountUser? user,
  }) {
    return AccountSession(
      serverUrl: serverUrl,
      access: access ?? this.access,
      refresh: refresh ?? this.refresh,
      accessExpiresAt: accessExpiresAt ?? this.accessExpiresAt,
      refreshExpiresAt: refreshExpiresAt ?? this.refreshExpiresAt,
      user: user ?? this.user,
      displayName: displayName ?? this.displayName,
    );
  }
}

/// 共享聊天室目录项（`GET /api/me/rooms`）。
class SharedRoomInfo {
  const SharedRoomInfo({
    required this.id,
    required this.name,
    this.members = 0,
    this.joined = false,
    this.canDelete = false,
    this.joinPolicy = 'open',
    this.createdAt = 0,
    this.lastMessage = '',
    this.lastMessageFrom = '',
    this.lastMessageAt = 0,
    this.unread = 0,
  });

  final String id;
  final String name;
  final int members;
  final bool joined;
  final bool canDelete;
  final String joinPolicy;
  final int createdAt;

  /// 最近一条消息正文（目录页预览，空串表示还没有消息）。
  final String lastMessage;
  final String lastMessageFrom;
  final int lastMessageAt;

  /// 未读消息数；进入房间并上报已读后归零。
  final int unread;

  static SharedRoomInfo? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final name = value['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final rawLast = value['lastMessage'];
    var lastMessage = '';
    var lastMessageFrom = '';
    var lastMessageAt = 0;
    if (rawLast is Map) {
      lastMessage = rawLast['text'] is String ? rawLast['text'] as String : '';
      lastMessageFrom = rawLast['fromName'] is String
          ? rawLast['fromName'] as String
          : '';
      lastMessageAt = rawLast['createdAt'] is num
          ? (rawLast['createdAt'] as num).toInt()
          : 0;
    } else if (rawLast is String) {
      lastMessage = rawLast;
      lastMessageFrom = value['lastMessageFrom'] is String
          ? value['lastMessageFrom'] as String
          : '';
      lastMessageAt = value['lastMessageAt'] is num
          ? (value['lastMessageAt'] as num).toInt()
          : 0;
    }
    return SharedRoomInfo(
      id: id,
      name: name,
      members: value['members'] is num ? (value['members'] as num).toInt() : 0,
      joined: value['joined'] == true,
      canDelete: value['canDelete'] == true,
      joinPolicy: value['joinPolicy'] is String
          ? value['joinPolicy'] as String
          : 'open',
      createdAt: value['createdAt'] is num
          ? (value['createdAt'] as num).toInt()
          : 0,
      lastMessage: lastMessage,
      lastMessageFrom: lastMessageFrom,
      lastMessageAt: lastMessageAt,
      unread: value['unread'] is num ? (value['unread'] as num).toInt() : 0,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'joinPolicy': joinPolicy,
    'members': members,
    'joined': joined,
    'canDelete': canDelete,
    'createdAt': createdAt,
    'lastMessage': lastMessage,
    'lastMessageFrom': lastMessageFrom,
    'lastMessageAt': lastMessageAt,
    'unread': unread,
  };
}

/// 积分概况（`GET /api/credits/me`）。
class CreditSummary {
  const CreditSummary({
    this.balance = 0,
    this.checkedInToday = false,
    this.today = '',
  });

  final int balance;
  final bool checkedInToday;
  final String today;

  static CreditSummary tryParse(Object? value) {
    if (value is! Map) {
      return const CreditSummary();
    }
    return CreditSummary(
      balance: value['balance'] is num ? (value['balance'] as num).toInt() : 0,
      checkedInToday: value['checkedInToday'] == true,
      today: value['today'] is String ? value['today'] as String : '',
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'balance': balance,
    'checkedInToday': checkedInToday,
    'today': today,
  };
}

/// 一条组团信息（`GET /api/groups`）。
///
/// 发布与报名都扣积分，失败不退——报名界面据此做二次确认提示。
class GroupPost {
  const GroupPost({
    required this.id,
    required this.title,
    this.description = '',
    this.authorId = '',
    this.targetCount = 2,
    this.durationDays = 1,
    this.status = 'open',
    this.roomId = '',
    this.createdAt = 0,
    this.expiresAt = 0,
    this.signups = 0,
    this.slotsLeft = 0,
    this.joined = false,
    this.isAuthor = false,
  });

  final String id;
  final String title;
  final String description;
  final String authorId;
  final int targetCount;
  final int durationDays;
  final String status;
  final String roomId;
  final int createdAt;
  final int expiresAt;
  final int signups;
  final int slotsLeft;
  final bool joined;
  final bool isAuthor;

  static GroupPost? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final title = value['title'];
    if (id is! String || id.isEmpty || title is! String || title.isEmpty) {
      return null;
    }
    return GroupPost(
      id: id,
      title: title,
      description: value['description'] is String
          ? value['description'] as String
          : '',
      authorId: value['authorId'] is String ? value['authorId'] as String : '',
      targetCount: value['targetCount'] is num
          ? (value['targetCount'] as num).toInt()
          : 2,
      durationDays: value['durationDays'] is num
          ? (value['durationDays'] as num).toInt()
          : 1,
      status: value['status'] is String ? value['status'] as String : 'open',
      roomId: value['roomId'] is String ? value['roomId'] as String : '',
      createdAt: value['createdAt'] is num
          ? (value['createdAt'] as num).toInt()
          : 0,
      expiresAt: value['expiresAt'] is num
          ? (value['expiresAt'] as num).toInt()
          : 0,
      signups: value['signups'] is num ? (value['signups'] as num).toInt() : 0,
      slotsLeft: value['slotsLeft'] is num
          ? (value['slotsLeft'] as num).toInt()
          : 0,
      joined: value['joined'] == true,
      isAuthor: value['isAuthor'] == true,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'description': description,
    'authorId': authorId,
    'targetCount': targetCount,
    'durationDays': durationDays,
    'status': status,
    'roomId': roomId,
    'createdAt': createdAt,
    'expiresAt': expiresAt,
    'signups': signups,
    'slotsLeft': slotsLeft,
    'joined': joined,
    'isAuthor': isAuthor,
  };
}

class SharedRoomMember {
  const SharedRoomMember({
    required this.id,
    required this.name,
    this.avatar = '',
    this.role = 'member',
    this.online = false,
  });

  final String id;
  final String name;
  final String avatar;
  final String role;
  final bool online;

  static SharedRoomMember? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final name = value['name'];
    if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    return SharedRoomMember(
      id: id,
      name: name,
      avatar: value['avatar'] is String ? value['avatar'] as String : '',
      role: value['role'] is String ? value['role'] as String : 'member',
      online: value['online'] == true,
    );
  }
}

/// 一条邀请记录（`GET /api/invites`）。
///
/// `status`：pending / accepted / revoked / expired；已兑换的邀请会带上被邀请
/// 人的展示名与头像（老服务端没有这两个字段时回落为空串）。
class AccountInvite {
  const AccountInvite({
    required this.id,
    required this.email,
    this.status = 'pending',
    this.displayName = '',
    this.avatar = '',
    this.createdAt = 0,
    this.usedAt,
  });

  final String id;
  final String email;
  final String status;
  final String displayName;
  final String avatar;
  final int createdAt;
  final int? usedAt;

  bool get accepted => status == 'accepted';

  /// 槽位展示名：优先昵称，没有昵称时用邮箱前缀。
  String get label {
    if (displayName.isNotEmpty) {
      return displayName;
    }
    final at = email.indexOf('@');
    return at > 0 ? email.substring(0, at) : email;
  }

  static AccountInvite? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    final email = value['email'];
    if (id is! String || id.isEmpty || email is! String) {
      return null;
    }
    final created = value['createdAt'];
    final used = value['usedAt'];
    return AccountInvite(
      id: id,
      email: email,
      status: value['status'] is String ? value['status'] as String : 'pending',
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : '',
      avatar: value['avatar'] is String ? value['avatar'] as String : '',
      createdAt: created is num ? created.toInt() : 0,
      usedAt: used is num ? used.toInt() : null,
    );
  }
}

/// 邀请概况：名额、已用数量与邀请记录。
class InviteOverview {
  const InviteOverview({
    this.quota,
    this.used = 0,
    this.canInvite = false,
    this.invites = const <AccountInvite>[],
  });

  /// member 的邀请名额（当前为 3）；owner 为 null，表示不限。
  final int? quota;
  final int used;
  final bool canInvite;
  final List<AccountInvite> invites;

  /// 已成功加入的成员，按兑换时间从早到晚排。
  List<AccountInvite> get acceptedMembers {
    final accepted = invites.where((invite) => invite.accepted).toList();
    accepted.sort((a, b) => (a.usedAt ?? 0).compareTo(b.usedAt ?? 0));
    return accepted;
  }
}

/// 账号下的一台设备（终端）：`GET /api/me/terminals`。
///
/// 登录即终端之后，「我的设备」= 账号下的终端列表：一台主终端（主力端登录
/// 申领）+ 最多三台分身（配对产出）。
class AccountDevice {
  const AccountDevice({
    required this.id,
    required this.name,
    this.deviceId = '',
    this.displayName = '',
    this.platform = '',
    this.artifact = '',
    this.slotId = '',
    this.room = '',
    this.isPrimary = false,
    this.active = false,
    this.online = false,
    this.revoked = false,
    this.hostname = '',
    this.version = '',
    this.createdAt = 0,
    this.lastSeenAt,
  });

  final String id;
  final String name;
  final String deviceId;
  final String displayName;
  final String platform;

  /// primary / satellite / ''（旧版终端）。
  final String artifact;
  final String slotId;
  final String room;
  final bool isPrimary;

  /// 是否是当前持有控制权的主终端（服务端 control_lease）。
  final bool active;
  final bool online;
  final bool revoked;
  final String hostname;
  final String version;
  final int createdAt;
  final int? lastSeenAt;

  bool get isSatellite => artifact == 'satellite';

  static AccountDevice? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    return AccountDevice(
      id: id,
      name: value['name'] is String ? value['name'] as String : id,
      deviceId: value['deviceId'] is String ? value['deviceId'] as String : '',
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : '',
      platform: value['platform'] is String ? value['platform'] as String : '',
      artifact: value['artifact'] is String ? value['artifact'] as String : '',
      slotId: value['slotId'] is String ? value['slotId'] as String : '',
      room: value['room'] is String ? value['room'] as String : '',
      isPrimary: value['isPrimary'] == true,
      active: value['active'] == true,
      online: value['online'] == true,
      revoked: value['revoked'] == true,
      hostname: value['hostname'] is String ? value['hostname'] as String : '',
      version: value['version'] is String ? value['version'] as String : '',
      createdAt: value['createdAt'] is num
          ? (value['createdAt'] as num).toInt()
          : 0,
      lastSeenAt: value['lastSeenAt'] is num
          ? (value['lastSeenAt'] as num).toInt()
          : null,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'deviceId': deviceId,
    'displayName': displayName,
    'platform': platform,
    'artifact': artifact,
    'slotId': slotId,
    'room': room,
    'isPrimary': isPrimary,
    'active': active,
    'online': online,
    'revoked': revoked,
    'hostname': hostname,
    'version': version,
    'createdAt': createdAt,
    if (lastSeenAt != null) 'lastSeenAt': lastSeenAt,
  };
}

/// 账号设备列表 + 服务端席位配额。
class AccountDevices {
  const AccountDevices({required this.devices, this.limits});

  final List<AccountDevice> devices;
  final TerminalSlotLimits? limits;
}

/// 一次登录的结果：会话 + 可选的「一次性 TOTP 配置」。
///
/// 只有 bootstrap / 邀请兑换会带回 TOTP；普通登录没有。
class AccountSignIn {
  const AccountSignIn({required this.session, this.totp});

  final AccountSession session;
  final AccountTotpSetup? totp;
}

/// 认证器的绑定信息：secret、otpauth 链接与恢复码。
///
/// 服务端**只在这一次响应里返回**，不落库明文、不再提供查询：客户端展示后
/// 不持久化，由用户自己存进认证器 / 密码管理器。丢了就得用恢复码重新换一套。
class AccountTotpSetup {
  const AccountTotpSetup({
    required this.secret,
    this.otpauth = '',
    this.recoveryCodes = const <String>[],
  });

  /// Base32 秘密：认证器 App 里「手动输入设置密钥」填的就是它。
  final String secret;

  /// `otpauth://totp/LGroup:<email>?secret=...`：支持扫码或粘贴。
  final String otpauth;

  /// 10 个一次性恢复码（`XXXXX-XXXXX`）。
  ///
  /// R2 起服务端不再下发；保留字段只为兼容旧版本 bootstrap 响应与本机
  /// `owner-bootstrap.json` 的历史记录，新账号始终为空。
  final List<String> recoveryCodes;

  bool get isEmpty => secret.isEmpty;

  /// 从 auth 响应里解析；没有 `totp` 字段（普通登录）时返回 null。
  static AccountTotpSetup? tryParse(Object? totp, Object? recoveryCodes) {
    if (totp is! Map) {
      return null;
    }
    final secret = totp['secret'];
    if (secret is! String || secret.trim().isEmpty) {
      return null;
    }
    final codes = <String>[];
    if (recoveryCodes is List) {
      for (final code in recoveryCodes) {
        if (code is String && code.trim().isNotEmpty) {
          codes.add(code.trim());
        }
      }
    }
    final otpauth = totp['otpauth'];
    return AccountTotpSetup(
      secret: secret.trim(),
      otpauth: otpauth is String ? otpauth : '',
      recoveryCodes: codes,
    );
  }
}

/// 账号（邮箱 + TOTP）与共享聊天室目录的客户端。
///
/// 会话 token 落盘前经 [SecretProtector] 保护（DPAPI / 钥匙串），文件在
/// `<数据目录>/account/session.json`。设备凭据（终端 token）与账号会话是两套
/// 身份：分身继续用终端 token，人用账号会话。
class AccountService extends ChangeNotifier {
  AccountService({
    required this.dataDirectory,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  final Directory dataDirectory;
  final http.Client _client;
  final Duration timeout;

  AccountSession? _session;

  /// 正在进行的 refresh；并发调用共用同一个 Future，避免同一个 refresh token
  /// 被发送两次触发服务端复用检测而吊销整条会话。
  Future<String?>? _refreshInFlight;

  AccountSession? get session => _session;
  AccountUser? get user => _session?.user;
  String get serverUrl => _session?.serverUrl ?? '';
  bool get signedIn => _session != null;

  File get _file => File(p.join(dataDirectory.path, 'account', 'session.json'));

  /// 读取本机会话；损坏时按未登录处理。
  Future<AccountSession?> load() async {
    try {
      if (!await _file.exists()) {
        _session = null;
        return null;
      }
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) {
        _session = null;
        return null;
      }
      final map = Map<String, dynamic>.from(decoded);
      final access = map['access'];
      final refresh = map['refresh'];
      final user = AccountUser.tryParse(map['user']);
      final serverUrl = map['serverUrl'];
      if (access is! String ||
          refresh is! String ||
          user == null ||
          serverUrl is! String) {
        _session = null;
        return null;
      }
      _session = AccountSession(
        serverUrl: serverUrl,
        access: SecretProtector.isProtected(access)
            ? SecretProtector.unprotect(access)
            : access,
        refresh: SecretProtector.isProtected(refresh)
            ? SecretProtector.unprotect(refresh)
            : refresh,
        accessExpiresAt: DateTime.fromMillisecondsSinceEpoch(
          map['accessExpiresAt'] is num
              ? (map['accessExpiresAt'] as num).toInt()
              : 0,
        ),
        refreshExpiresAt: DateTime.fromMillisecondsSinceEpoch(
          map['refreshExpiresAt'] is num
              ? (map['refreshExpiresAt'] as num).toInt()
              : 0,
        ),
        user: user,
        displayName: map['displayName'] is String
            ? map['displayName'] as String
            : '',
      );
      notifyListeners();
      return _session;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '读取账号会话失败，按未登录处理',
        error: error,
        stackTrace: stackTrace,
      );
      _session = null;
      return null;
    }
  }

  Future<AccountSession> login({
    required String serverUrl,
    required String email,
    required String code,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const AccountException('请先配置 Worker 地址');
    }
    final json = await _post(
      base,
      '/api/auth/login',
      body: <String, Object?>{
        'email': email.trim(),
        'code': code.trim(),
        'device': _device(),
      },
    );
    final result = await _applyAuth(base, json);
    return result.session;
  }

  /// 兑换邀请并登录；响应里的 TOTP 配置要一次性展示给用户。
  Future<AccountSignIn> redeem({
    required String serverUrl,
    required String code,
    required String email,
  }) async {
    final base = normalizeChatServerUrl(serverUrl);
    if (base.isEmpty) {
      throw const AccountException('请先配置 Worker 地址');
    }
    final json = await _post(
      base,
      '/api/auth/redeem',
      body: <String, Object?>{
        'code': code.trim(),
        'email': email.trim(),
        'device': _device(),
      },
    );
    return _applyAuth(base, json);
  }

  /// 保证 access 可用：快过期时用 refresh 换新；失败则抛 [AccountException]。
  ///
  /// 同一时刻只允许一个 refresh 请求在飞：refresh 每次轮换，服务端会把旧 token
  /// 的复用当作会话泄露直接吊销整条会话。只有 refresh 过期或被服务端判定为
  /// 认证失败（401/403）时才清本地会话；网络抖动/超时保留会话，下次再续。
  Future<String?> ensureAccess() async {
    final current = _session;
    if (current == null) {
      return null;
    }
    if (current.refreshExpiresAt.isBefore(DateTime.now())) {
      await clear();
      throw const AccountException('登录已过期，请重新登录', code: 'auth');
    }
    if (!current.accessSoonExpired) {
      return current.access;
    }
    final inFlight = _refreshInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _refresh(current);
    _refreshInFlight = future;
    try {
      return await future;
    } finally {
      if (identical(_refreshInFlight, future)) {
        _refreshInFlight = null;
      }
    }
  }

  Future<String?> _refresh(AccountSession current) async {
    try {
      final json = await _post(
        current.serverUrl,
        '/api/auth/refresh',
        body: <String, Object?>{'refresh': current.refresh},
      );
      final access = json['access'];
      final refresh = json['refresh'];
      if (access is! String || refresh is! String) {
        throw const AccountException('刷新会话失败');
      }
      final next = current.copyWith(
        access: access,
        refresh: refresh,
        accessExpiresAt: _time(json['accessExpiresAt']),
        refreshExpiresAt: _time(json['refreshExpiresAt']),
        user: AccountUser.tryParse(json['user']),
      );
      await _save(next);
      return next.access;
    } on AccountException catch (error) {
      if (error.code == 'auth') {
        await clear();
      }
      rethrow;
    }
  }

  Future<void> logout({bool all = false}) async {
    final current = _session;
    if (current != null) {
      try {
        await _post(
          current.serverUrl,
          all ? '/api/auth/logout-all' : '/api/auth/logout',
          auth: current.access,
        );
      } catch (error) {
        AppLogger.instance.warn('Account', '登出请求失败，仍然清除本地会话：$error');
      }
    }
    await clear();
  }

  /// 删除账号：服务端要求一次有效验证码二次确认。
  ///
  /// 成功后服务端会吊销全部会话与终端并清掉账号级数据；本地会话由 [clear]
  /// 一并删除，调用方不需要再手动登出。
  Future<void> deleteAccount({required String code}) async {
    final current = await _requireAccess();
    await _post(
      current.serverUrl,
      '/api/auth/delete-account',
      auth: current.access,
      body: <String, Object?>{'code': code.trim()},
    );
    await clear();
  }

  Future<void> clear() async {
    _session = null;
    try {
      if (await _file.exists()) {
        await _file.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '清除账号会话失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    notifyListeners();
  }

  Future<List<SharedRoomInfo>> rooms() async {
    final current = await _requireAccess();
    final json = await _get(current.serverUrl, '/api/me/rooms', current.access);
    final raw = json['rooms'];
    if (raw is! List) {
      return const <SharedRoomInfo>[];
    }
    final rooms = <SharedRoomInfo>[];
    for (final item in raw) {
      final room = SharedRoomInfo.tryParse(item);
      if (room != null) {
        rooms.add(room);
      }
    }
    return rooms;
  }

  Future<void> joinRoom(String roomId) async {
    final current = await _requireAccess();
    await _post(
      current.serverUrl,
      '/api/rooms/${Uri.encodeComponent(roomId)}/join',
      auth: current.access,
    );
  }

  Future<void> leaveRoom(String roomId) async {
    final current = await _requireAccess();
    await _post(
      current.serverUrl,
      '/api/rooms/${Uri.encodeComponent(roomId)}/leave',
      auth: current.access,
    );
  }

  Future<void> kickRoomMember({
    required String roomId,
    required String userId,
  }) async {
    final current = await _requireAccess();
    await _post(
      current.serverUrl,
      '/api/rooms/${Uri.encodeComponent(roomId)}/kick',
      auth: current.access,
      body: <String, Object?>{'userId': userId},
    );
  }

  Future<SharedRoomInfo> createRoom(String name) async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/rooms',
      auth: current.access,
      body: <String, Object?>{'name': name.trim()},
    );
    final room = SharedRoomInfo.tryParse(json['room']);
    if (room == null) {
      throw const AccountException('创建聊天室失败');
    }
    return room;
  }

  // ---- 积分与组团信息（见 doc/credits-and-group-posts-adr.md） ----

  Future<CreditSummary> creditSummary() async {
    final current = await _requireAccess();
    final json = await _get(
      current.serverUrl,
      '/api/credits/me',
      current.access,
    );
    return CreditSummary.tryParse(json);
  }

  /// 签到 +1 分；当天已签返回 already=true，不重复加分。
  Future<({bool already, int balance})> checkIn() async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/credits/checkin',
      auth: current.access,
    );
    return (
      already: json['already'] == true,
      balance: json['balance'] is num ? (json['balance'] as num).toInt() : 0,
    );
  }

  Future<List<GroupPost>> groupPosts({bool mine = false}) async {
    final current = await _requireAccess();
    final path = mine ? '/api/groups?mine=1' : '/api/groups';
    final json = await _get(current.serverUrl, path, current.access);
    final raw = json['posts'];
    if (raw is! List) {
      return const <GroupPost>[];
    }
    return raw
        .map(GroupPost.tryParse)
        .whereType<GroupPost>()
        .toList(growable: false);
  }

  /// 发布组团信息：1 积分 = 1 天有效期，立即扣、不退。
  Future<GroupPost> publishGroupPost({
    required String title,
    required String description,
    required int targetCount,
    required int durationDays,
  }) async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/groups',
      auth: current.access,
      body: <String, Object?>{
        'title': title.trim(),
        'description': description.trim(),
        'targetCount': targetCount,
        'durationDays': durationDays,
      },
    );
    final post = GroupPost.tryParse(json['post']);
    if (post == null) {
      throw const AccountException('发布组团信息失败');
    }
    return post;
  }

  /// 报名组团：消耗 1 积分，且不退。full=true 表示已成团并建群。
  Future<({bool full, String roomId, int balance})> joinGroupPost(
    String postId,
  ) async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/groups/${Uri.encodeComponent(postId)}/join',
      auth: current.access,
    );
    return (
      full: json['full'] == true,
      roomId: json['roomId'] is String ? json['roomId'] as String : '',
      balance: json['balance'] is num ? (json['balance'] as num).toInt() : 0,
    );
  }

  /// 生成一条邀请（绑定邮箱、单次、7 天）；返回明文邀请码，只显示这一次。
  Future<String> createInvite(String email) async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/invites',
      auth: current.access,
      body: <String, Object?>{'email': email.trim()},
    );
    final invite = json['invite'];
    final code = invite is Map ? invite['code'] : null;
    if (code is! String || code.isEmpty) {
      throw const AccountException('生成邀请失败');
    }
    return code;
  }

  /// 读取邀请名额与邀请记录；已兑换条目带被邀请人的昵称与头像。
  Future<InviteOverview> fetchInvites() async {
    final current = await _requireAccess();
    final json = await _get(current.serverUrl, '/api/invites', current.access);
    final raw = json['invites'];
    final invites = <AccountInvite>[];
    if (raw is List) {
      for (final item in raw) {
        final invite = AccountInvite.tryParse(item);
        if (invite != null) {
          invites.add(invite);
        }
      }
    }
    final quota = json['quota'];
    final used = json['used'];
    return InviteOverview(
      quota: quota is num ? quota.toInt() : null,
      used: used is num ? used.toInt() : 0,
      canInvite: json['canInvite'] == true,
      invites: invites,
    );
  }

  Future<void> deleteRoom(String roomId) async {
    final current = await _requireAccess();
    try {
      final response = await _client
          .delete(
            Uri.parse(
              '${current.serverUrl}/api/rooms/${Uri.encodeComponent(roomId)}',
            ),
            headers: <String, String>{
              'authorization': 'Bearer ${current.access}',
              'accept': 'application/json',
            },
          )
          .timeout(timeout);
      _decode(response);
    } on TimeoutException {
      throw const AccountException('请求超时，请检查网络');
    } on SocketException catch (error) {
      throw AccountException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw AccountException('请求失败：${error.message}');
    }
  }

  Future<List<SharedRoomMember>> roomMembers(String roomId) async {
    final current = await _requireAccess();
    final json = await _get(
      current.serverUrl,
      '/api/rooms/${Uri.encodeComponent(roomId)}/members',
      current.access,
    );
    final raw = json['members'];
    if (raw is! List) {
      return const <SharedRoomMember>[];
    }
    final members = <SharedRoomMember>[];
    for (final item in raw) {
      final member = SharedRoomMember.tryParse(item);
      if (member != null) {
        members.add(member);
      }
    }
    return members;
  }

  /// 账号下的有效设备列表（主终端 + 分身），带在线状态与当前设备标记。
  Future<List<AccountDevice>> devices() async {
    final page = await devicesPage();
    return page.devices;
  }

  /// 有效设备列表 + 服务端席位配额。账号页和终端共用同一份 `limits`。
  Future<AccountDevices> devicesPage() async {
    final current = await _requireAccess();
    final json = await _get(
      current.serverUrl,
      '/api/me/terminals',
      current.access,
    );
    final raw = json['devices'];
    final devices = <AccountDevice>[];
    if (raw is List) {
      for (final item in raw) {
        final device = AccountDevice.tryParse(item);
        // 老服务端会把已吊销凭据一起返回；账号页只展示有效设备。
        if (device != null && !device.revoked) {
          devices.add(device);
        }
      }
    }
    return AccountDevices(
      devices: devices,
      limits: TerminalSlotLimits.tryParse(json['limits']),
    );
  }

  /// 更新账号资料（共享聊天室显示名 / 头像）。
  Future<AccountUser> updateProfile({
    required String displayName,
    required String avatar,
  }) async {
    final current = await _requireAccess();
    final json = await _send(
      'PATCH',
      current.serverUrl,
      '/api/me/profile',
      auth: current.access,
      body: <String, Object?>{
        'displayName': displayName.trim(),
        'avatar': avatar.trim(),
      },
    );
    final profile = json['profile'];
    if (profile is! Map) {
      throw const AccountException('保存账号资料失败');
    }
    final name = profile['displayName'];
    final icon = profile['avatar'];
    final nextUser = current.user.copyWith(
      displayName: name is String ? name : current.user.displayName,
      avatar: icon is String ? icon : current.user.avatar,
    );
    await _save(current.copyWith(user: nextUser));
    return nextUser;
  }

  /// 吊销一台设备（连带名额与 presence；该设备下一次帧就会被服务端拒绝）。
  Future<void> revokeDevice(String terminalId) async {
    final current = await _requireAccess();
    await _send(
      'DELETE',
      current.serverUrl,
      '/api/me/terminals/${Uri.encodeComponent(terminalId)}',
      auth: current.access,
    );
  }

  /// 手动轮换某台设备的 token（怀疑泄露时用），返回新 token。
  Future<String> rotateDevice(String terminalId) async {
    final current = await _requireAccess();
    final json = await _post(
      current.serverUrl,
      '/api/me/terminals/${Uri.encodeComponent(terminalId)}/rotate',
      auth: current.access,
    );
    final token = json['token'];
    if (token is! String || token.isEmpty) {
      throw const AccountException('轮换设备失败');
    }
    return token;
  }

  // ---- 内部 ---------------------------------------------------------------

  /// 用 `GET /api/auth/me` 同步当前用户资料（补齐旧会话缺失的 userCode 等字段）。
  Future<void> refreshUserFromServer() async {
    if (_session == null) {
      return;
    }
    try {
      final access = await ensureAccess();
      if (access == null) {
        return;
      }
      final current = _session;
      if (current == null) {
        return;
      }
      final json = await _get(current.serverUrl, '/api/auth/me', access);
      final user = AccountUser.tryParse(json['user']);
      if (user == null) {
        return;
      }
      final latest = _session;
      if (latest == null || latest.user.id != user.id) {
        return;
      }
      await _save(latest.copyWith(user: user));
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '同步账号资料失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<AccountSession> _requireAccess() async {
    final session = _session;
    if (session == null) {
      throw const AccountException('请先登录');
    }
    await ensureAccess();
    final current = _session;
    if (current == null) {
      throw const AccountException('请先登录');
    }
    return current;
  }

  Future<AccountSignIn> _applyAuth(
    String serverUrl,
    Map<String, dynamic> json,
  ) async {
    final access = json['access'];
    final refresh = json['refresh'];
    final user = AccountUser.tryParse(json['user']);
    if (access is! String || refresh is! String || user == null) {
      throw const AccountException('登录响应格式不正确');
    }
    final session = AccountSession(
      serverUrl: serverUrl,
      access: access,
      refresh: refresh,
      accessExpiresAt: _time(json['accessExpiresAt']),
      refreshExpiresAt: _time(json['refreshExpiresAt']),
      user: user,
    );
    await _save(session);
    // bootstrap / 兑换会带回一次性 TOTP 配置；普通登录为 null。
    return AccountSignIn(
      session: session,
      totp: AccountTotpSetup.tryParse(json['totp'], json['recoveryCodes']),
    );
  }

  Future<void> _save(AccountSession session) async {
    _session = session;
    try {
      await writeStringAtomically(
        _file,
        jsonEncode(<String, Object?>{
          'version': 1,
          'serverUrl': session.serverUrl,
          'access': SecretProtector.protect(session.access),
          'refresh': SecretProtector.protect(session.refresh),
          'accessExpiresAt': session.accessExpiresAt.millisecondsSinceEpoch,
          'refreshExpiresAt': session.refreshExpiresAt.millisecondsSinceEpoch,
          'displayName': session.displayName,
          'user': <String, Object?>{
            'id': session.user.id,
            'email': session.user.email,
            'role': session.user.role,
            'displayName': session.user.displayName,
            'avatar': session.user.avatar,
            'userCode': session.user.userCode,
          },
        }),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '保存账号会话失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    notifyListeners();
  }

  /// 任意方法（DELETE / PATCH）的通用请求；错误映射与 [_get] / [_post] 一致。
  Future<Map<String, dynamic>> _send(
    String method,
    String base,
    String path, {
    String? auth,
    Map<String, Object?>? body,
  }) async {
    try {
      final request = http.Request(method, Uri.parse('$base$path'));
      request.headers['accept'] = 'application/json';
      if (auth != null) {
        request.headers['authorization'] = 'Bearer $auth';
      }
      if (body != null) {
        request.headers['content-type'] = 'application/json';
        request.body = jsonEncode(body);
      }
      final streamed = await _client.send(request).timeout(timeout);
      final response = await http.Response.fromStream(streamed);
      return _decode(response);
    } on TimeoutException {
      throw const AccountException('请求超时，请检查网络');
    } on SocketException catch (error) {
      throw AccountException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw AccountException('请求失败：${error.message}');
    }
  }

  Future<Map<String, dynamic>> _get(
    String base,
    String path,
    String access,
  ) async {
    try {
      final response = await _client
          .get(
            Uri.parse('$base$path'),
            headers: <String, String>{
              'authorization': 'Bearer $access',
              'accept': 'application/json',
            },
          )
          .timeout(timeout);
      return _decode(response);
    } on TimeoutException {
      throw const AccountException('请求超时，请检查网络');
    } on SocketException catch (error) {
      throw AccountException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw AccountException('请求失败：${error.message}');
    }
  }

  Future<Map<String, dynamic>> _post(
    String base,
    String path, {
    Map<String, Object?>? body,
    String? auth,
  }) async {
    try {
      final response = await _client
          .post(
            Uri.parse('$base$path'),
            headers: <String, String>{
              'content-type': 'application/json',
              if (auth != null) 'authorization': 'Bearer $auth',
              'accept': 'application/json',
            },
            body: jsonEncode(body ?? const <String, Object?>{}),
          )
          .timeout(timeout);
      return _decode(response);
    } on TimeoutException {
      throw const AccountException('请求超时，请检查网络');
    } on SocketException catch (error) {
      throw AccountException('无法连接服务器：${error.message}');
    } on http.ClientException catch (error) {
      throw AccountException('请求失败：${error.message}');
    }
  }

  Map<String, dynamic> _decode(http.Response response) {
    Map<String, dynamic> json = <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        json = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // 非 JSON 响应按状态码处理。
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return json;
    }
    final message = json['error'];
    final unauthorized =
        response.statusCode == 401 || response.statusCode == 403;
    throw AccountException(
      message is String && message.isNotEmpty
          ? message
          : '服务器返回 HTTP ${response.statusCode}',
      code: unauthorized ? 'auth' : '',
    );
  }

  DateTime _time(Object? raw) {
    final millis = raw is num ? raw.toInt() : 0;
    return DateTime.fromMillisecondsSinceEpoch(
      millis > 0 ? millis : DateTime.now().millisecondsSinceEpoch,
    );
  }

  Map<String, Object?> _device() => <String, Object?>{
    'id': '${Platform.localHostname}-${Platform.operatingSystem}'
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-')
        .toLowerCase(),
    'name': Platform.localHostname,
    'platform': Platform.operatingSystem,
  };

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}
