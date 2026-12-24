import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'errors.dart';

/// 本机市场登录态的落盘部分：owner 账号 + 可轮换的 refresh token。
///
/// access token 只在进程内存里（1 小时），不落盘；refresh 每次刷新都会轮换，
/// 服务端对旧 refresh 的复用会直接吊销整条会话。这比把部署级 `ADMIN_TOKEN`
/// 放进 `~/.config/dobuilder/admin_token` 安全得多：凭据可撤销、会过期、作用
/// 范围只到「这个人」，审计也能追到 `owner:<id>`。
final class MarketSession {
  const MarketSession({
    required this.serverUrl,
    required this.email,
    required this.refresh,
    required this.refreshExpiresAt,
  });

  final String serverUrl;
  final String email;
  final String refresh;
  final DateTime refreshExpiresAt;

  bool get expired => refreshExpiresAt.isBefore(DateTime.now());

  Map<String, Object?> toJson() => <String, Object?>{
    'serverUrl': serverUrl,
    'email': email,
    'refresh': refresh,
    'refreshExpiresAt': refreshExpiresAt.toIso8601String(),
  };

  static MarketSession? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final serverUrl = raw['serverUrl'];
    final email = raw['email'];
    final refresh = raw['refresh'];
    final expiresAt = raw['refreshExpiresAt'];
    if (serverUrl is! String ||
        email is! String ||
        refresh is! String ||
        expiresAt is! String) {
      return null;
    }
    final parsed = DateTime.tryParse(expiresAt);
    if (parsed == null ||
        serverUrl.trim().isEmpty ||
        email.trim().isEmpty ||
        refresh.trim().isEmpty) {
      return null;
    }
    return MarketSession(
      serverUrl: serverUrl.trim(),
      email: email.trim(),
      refresh: refresh.trim(),
      refreshExpiresAt: parsed,
    );
  }

  MarketSession copyWith({String? refresh, DateTime? refreshExpiresAt}) {
    return MarketSession(
      serverUrl: serverUrl,
      email: email,
      refresh: refresh ?? this.refresh,
      refreshExpiresAt: refreshExpiresAt ?? this.refreshExpiresAt,
    );
  }
}

/// `~/.config/dobuilder/market_session.json` 的原子读写。
///
/// 文件里只有 refresh token（不含 access）与账号邮箱；损坏时按未登录处理，
/// 不静默覆盖成空会话之外的东西。
final class MarketSessionStore {
  MarketSessionStore({required this.homeDirectory});

  final Directory homeDirectory;

  File get file => File(
    p.join(homeDirectory.path, '.config', 'dobuilder', 'market_session.json'),
  );

  Future<MarketSession?> load() async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      final session = MarketSession.fromJson(decoded);
      if (session == null || session.expired) {
        return null;
      }
      return session;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> save(MarketSession session) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(session.toJson()), flush: true);
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      await file.delete();
      await temp.rename(file.path);
    }
    await _restrictPermissions();
  }

  Future<void> clear() async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // 删不掉也不该阻止退出登录；下次登录会覆盖。
    }
  }

  /// POSIX 下收紧到 600；Windows 由用户目录 ACL 兜底（不做 icacls）。
  Future<void> _restrictPermissions() async {
    if (Platform.isWindows) {
      return;
    }
    try {
      await Process.run('chmod', <String>['600', file.path]);
    } on Object {
      // 没有 chmod 也不影响功能。
    }
  }
}

/// 登录 / 刷新 / 退出，以及给 MarketClient 用的 access token 提供者。
final class MarketSessionManager {
  MarketSessionManager({
    required this.store,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
    this.deviceName = 'pluginctl',
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final MarketSessionStore store;
  final Duration timeout;
  final String deviceName;
  final http.Client _client;
  final bool _ownsClient;

  MarketSession? _session;
  String _access = '';
  DateTime _accessExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);

  MarketSession? get session => _session;
  String? get email => _session?.email;
  bool get signedIn => _session != null;

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  /// 读取本机登录态；过期或被吊销时返回 false。
  Future<bool> load() async {
    final stored = await store.load();
    _session = stored;
    return stored != null;
  }

  /// owner 账号 + 认证器验证码换会话。
  Future<MarketSession> login({
    required String serverUrl,
    required String email,
    required String code,
  }) async {
    final response = await _post('$serverUrl/api/auth/login', <String, Object?>{
      'email': email.trim(),
      'code': code.trim(),
      // 只申请受限发布权限：泄露也接不了账号重置 / 终端认领。
      'scope': 'plugin_publish',
      'device': <String, Object?>{
        'id': 'pluginctl-${Platform.localHostname}',
        'name': deviceName,
        'platform': 'cli',
      },
    });
    _ensureOk(response, action: '登录');
    final map = _decodeMap(response);
    final user = map['user'];
    if (user is! Map || user['role'] != 'owner') {
      throw const PluginPublishException(
        '该账号不是主账号（owner），不能发布插件',
        code: 'auth',
        exitCode: 3,
      );
    }
    final session = MarketSession(
      serverUrl: serverUrl,
      email: email.trim(),
      refresh: _requireString(map, 'refresh'),
      refreshExpiresAt: _expiry(map, 'refreshExpiresAt'),
    );
    _session = session;
    _access = _requireString(map, 'access');
    _accessExpiresAt = _expiry(map, 'accessExpiresAt');
    await store.save(session);
    return session;
  }

  /// 给 MarketClient 用：返回可用 access；快过期或 [force] 时先刷新。
  Future<String> accessToken({bool force = false}) async {
    final session = _session;
    if (session == null) {
      throw const PluginPublishException(
        '未登录插件市场：先运行 pluginctl login（owner 账号 + 验证器）',
        code: 'auth',
        exitCode: 3,
      );
    }
    if (session.expired) {
      await store.clear();
      _session = null;
      throw const PluginPublishException(
        '登录已过期：重新运行 pluginctl login',
        code: 'auth',
        exitCode: 3,
      );
    }
    final soon = DateTime.now().add(const Duration(minutes: 2));
    if (!force && _access.isNotEmpty && soon.isBefore(_accessExpiresAt)) {
      return _access;
    }
    final response = await _post('${session.serverUrl}/api/auth/refresh', {
      'refresh': session.refresh,
    });
    if (response.statusCode == 401 || response.statusCode == 403) {
      await store.clear();
      _session = null;
      throw const PluginPublishException(
        '登录已失效：重新运行 pluginctl login',
        code: 'auth',
        exitCode: 3,
      );
    }
    _ensureOk(response, action: '刷新登录态');
    final map = _decodeMap(response);
    final next = session.copyWith(
      refresh: _requireString(map, 'refresh'),
      refreshExpiresAt: _expiry(map, 'refreshExpiresAt'),
    );
    _session = next;
    _access = _requireString(map, 'access');
    _accessExpiresAt = _expiry(map, 'accessExpiresAt');
    await store.save(next);
    return _access;
  }

  /// 退出：先尽力吊销服务端会话，再清本机文件。
  Future<void> logout() async {
    final session = _session;
    if (session != null) {
      try {
        final access = await accessToken();
        await _post(
          '${session.serverUrl}/api/auth/logout',
          const <String, Object?>{},
          bearer: access,
        );
      } on Object {
        // 服务端临时不可达时仍清本机，避免卡在“退不出去”。
      }
    }
    await store.clear();
    _session = null;
    _access = '';
    _accessExpiresAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<http.Response> _post(
    String url,
    Map<String, Object?> body, {
    String bearer = '',
  }) async {
    final request = http.Request('POST', Uri.parse(url))
      ..headers.addAll(<String, String>{
        'accept': 'application/json',
        'content-type': 'application/json',
        if (bearer.isNotEmpty) 'authorization': 'Bearer $bearer',
      })
      ..body = jsonEncode(body);
    try {
      final streamed = await _client.send(request).timeout(timeout);
      return await http.Response.fromStream(streamed);
    } on TimeoutException {
      throw const PluginPublishException(
        '连接服务器超时，请检查网络',
        code: 'network',
        exitCode: 4,
      );
    } on SocketException catch (error) {
      throw PluginPublishException(
        '无法连接服务器：$error',
        code: 'network',
        exitCode: 4,
      );
    } on http.ClientException catch (error) {
      throw PluginPublishException(
        '无法连接服务器：$error',
        code: 'network',
        exitCode: 4,
      );
    }
  }

  void _ensureOk(http.Response response, {required String action}) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return;
    }
    final detail = _errorMessage(response);
    final message = switch (response.statusCode) {
      401 => '账号或验证码不正确',
      429 => '尝试过于频繁，请 15 分钟后再试',
      503 => '服务端未启用账号体系（AUTH_SECRET 未配置）',
      _ => 'HTTP ${response.statusCode}',
    };
    throw PluginPublishException(
      '$action失败：$message${detail.isEmpty ? '' : '（$detail）'}',
      code: response.statusCode == 401 ? 'auth' : 'network',
      exitCode: response.statusCode == 401 ? 3 : 4,
    );
  }

  Map<String, Object?> _decodeMap(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        final result = <String, Object?>{};
        for (final entry in decoded.entries) {
          if (entry.key is String) {
            result[entry.key as String] = entry.value;
          }
        }
        return result;
      }
    } on FormatException {
      // 统一报格式错误。
    }
    throw const PluginPublishException(
      '服务器返回的不是 JSON 对象',
      code: 'network',
      exitCode: 4,
    );
  }

  String _requireString(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value is String && value.trim().isNotEmpty) {
      return value.trim();
    }
    throw const PluginPublishException(
      '服务器返回的会话缺少字段',
      code: 'network',
      exitCode: 4,
    );
  }

  DateTime _expiry(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    throw const PluginPublishException(
      '服务器返回的会话缺少过期时间',
      code: 'network',
      exitCode: 4,
    );
  }

  String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error'] is String) {
        return (decoded['error']! as String).trim();
      }
    } on FormatException {
      return '';
    }
    return '';
  }
}
