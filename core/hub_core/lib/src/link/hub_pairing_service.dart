import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'hub_peer_store.dart';

/// 配对会合服务请求或响应异常。
class HubPairingException implements Exception {
  const HubPairingException(
    this.code,
    this.message, {
    this.statusCode,
    this.terminal = false,
  });

  final String code;
  final String message;
  final int? statusCode;

  /// 是否为终态错误（4xx 拒绝、非法响应等）；轮询遇到终态错误后停止。
  final bool terminal;

  @override
  String toString() => 'HubPairingException($code): $message';
}

/// Hub 侧当前一次性配对码会话快照。
class HubPairingSession {
  HubPairingSession({
    required this.code,
    required this.hubId,
    required this.expiresAt,
    this.status = 'pending',
    this.peer,
    this.error,
  });

  final String code;
  final String hubId;
  final DateTime expiresAt;
  String status;
  Map<String, dynamic>? peer;
  String? error;

  bool get joined => status == 'joined' || status == 'consumed';

  bool get terminal =>
      status == 'consumed' || status == 'expired' || status == 'error';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'code': code,
    'hubId': hubId,
    'expiresAt': expiresAt.toUtc().toIso8601String(),
    'expiresAtMs': expiresAt.millisecondsSinceEpoch,
    'status': status,
    'joined': joined,
    if (peer != null) 'peer': peer,
    if (error != null) 'error': error,
  };
}

/// Hub 侧一次性配对码会合客户端。
///
/// 对接 lg-server 契约：
/// - `POST /api/hub/pair/create`（Hub Bearer 鉴权）生成配对码；
/// - `GET /api/hub/pair/status?code=...` 查询状态；
/// - `POST /api/hub/pair/claim` 认领已加入的设备公钥（一次性 consumed）；
/// - 认领成功后自动写入 [HubPeerStore]（等价 `hub.peers.pair`）。
///
/// endpoint 与 headers 均可注入，便于与 lg-server 实际实现对齐及单测假服务；
/// [pollInterval] 为 [Duration.zero] 时不自动轮询，由调用方显式调用 [pollNow]。
class HubPairingService {
  HubPairingService({
    required this.endpoint,
    Map<String, dynamic> headers = const <String, dynamic>{},
    required HubPeerStore peerStore,
    required String hubId,
    required String hubKey,
    String hubKeyId = '',
    String hubName = '',
    DateTime Function()? clock,
    this.pollInterval = const Duration(seconds: 2),
    http.Client? client,
  }) : headers = Map<String, dynamic>.unmodifiable(headers),
       _peerStore = peerStore,
       _hubId = hubId,
       _hubKey = hubKey,
       _hubKeyId = hubKeyId,
       _hubName = hubName,
       _clock = clock ?? DateTime.now,
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  final Uri endpoint;
  final Map<String, dynamic> headers;
  final HubPeerStore _peerStore;
  final String _hubId;
  final String _hubKey;
  final String _hubKeyId;
  final String _hubName;
  final DateTime Function() _clock;
  final Duration pollInterval;
  final http.Client _client;
  final bool _ownsClient;

  Timer? _timer;
  bool _polling = false;
  HubPairingSession? _session;

  HubPairingSession? get activeSession => _session;

  Map<String, dynamic>? get snapshot => _session?.toJson();

  /// 生成新的配对码并替换当前会话；生成失败抛出 [HubPairingException]。
  Future<HubPairingSession> createCode({String? hubName}) async {
    _stopTimer();
    final name = (hubName ?? _hubName).trim();
    final response = await _send(
      'POST',
      '/api/hub/pair/create',
      body: <String, dynamic>{
        'hubId': _hubId,
        'hubKey': _hubKey,
        if (_hubKeyId.trim().isNotEmpty) 'hubKeyId': _hubKeyId.trim(),
        if (name.isNotEmpty) 'hubName': name,
      },
    );
    final code = _text(response['code']);
    if (code == null) {
      throw const HubPairingException(
        'invalid_response',
        '配对会合服务未返回配对码',
        terminal: true,
      );
    }
    final expiresAt =
        _parseExpires(response['expiresAt']) ??
        _clock().add(const Duration(minutes: 10));
    final returnedHubId = _text(response['hubId']);
    final session = HubPairingSession(
      code: code,
      hubId: returnedHubId ?? _hubId,
      expiresAt: expiresAt,
    );
    _session = session;
    _startTimer();
    return session;
  }

  /// 轮询当前活动配对码：joined 后调用 claim，approved 后写入 trusted_peers。
  Future<HubPairingSession?> pollNow() async {
    final session = _session;
    if (session == null) {
      return null;
    }
    if (session.terminal) {
      return session;
    }
    if (!_clock().isBefore(session.expiresAt)) {
      session.status = 'expired';
      session.error = '配对码已过期';
      _stopTimer();
      return session;
    }
    final statusRes = await _send(
      'GET',
      '/api/hub/pair/status',
      query: <String, String>{'code': session.code},
    );
    final status = (_text(statusRes['status']) ?? 'pending').toLowerCase();
    final joined = statusRes['joined'] == true || status == 'joined';
    if (status == 'expired' || statusRes['expired'] == true) {
      session.status = 'expired';
      session.error = '配对码已过期';
      _stopTimer();
      return session;
    }
    if (status == 'consumed' || status == 'approved') {
      final peer = _map(statusRes['peer']);
      if (peer != null) {
        _writePeer(peer);
        session.peer = Map<String, dynamic>.from(peer);
        session.error = null;
      } else {
        session.error = '配对码已被使用';
      }
      session.status = 'consumed';
      _stopTimer();
      return session;
    }
    if (joined) {
      final claimRes = await _send(
        'POST',
        '/api/hub/pair/claim',
        body: <String, dynamic>{'code': session.code},
      );
      final claimStatus = (_text(claimRes['status']) ?? '').toLowerCase();
      final peer = _map(claimRes['peer']);
      if (peer != null) {
        _writePeer(peer);
        session.peer = Map<String, dynamic>.from(peer);
        session.status = 'consumed';
        session.error = null;
        _stopTimer();
        return session;
      }
      if (claimStatus == 'expired') {
        session.status = 'expired';
        session.error = '配对码已过期';
        _stopTimer();
        return session;
      }
      if (claimStatus == 'consumed' || claimStatus == 'approved') {
        throw const HubPairingException(
          'invalid_response',
          '认领响应状态为已配对但缺少 peer',
          terminal: true,
        );
      }
      session.status = 'joined';
      return session;
    }
    session.status = 'pending';
    return session;
  }

  /// 按给定配对码查询状态（活动会话走 [pollNow]，否则直接查服务并可选认领）。
  Future<Map<String, dynamic>> statusForCode(
    String code, {
    bool autoClaim = true,
  }) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) {
      final updated = await pollNow();
      return updated?.toJson() ?? const <String, dynamic>{'status': 'idle'};
    }
    final active = _session;
    if (active != null && active.code == trimmed) {
      final updated = await pollNow();
      return updated?.toJson() ?? const <String, dynamic>{'status': 'idle'};
    }
    final statusRes = await _send(
      'GET',
      '/api/hub/pair/status',
      query: <String, String>{'code': trimmed},
    );
    var status = (_text(statusRes['status']) ?? 'pending').toLowerCase();
    final joined = statusRes['joined'] == true || status == 'joined';
    final expiresAt = _parseExpires(statusRes['expiresAt']);
    final peer = _map(statusRes['peer']);
    final base = <String, dynamic>{
      'code': trimmed,
      if (expiresAt != null) ...<String, dynamic>{
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'expiresAtMs': expiresAt.millisecondsSinceEpoch,
      },
    };
    if (status == 'expired' || statusRes['expired'] == true) {
      return <String, dynamic>{...base, 'status': 'expired', 'joined': false};
    }
    if (autoClaim && joined && peer == null) {
      final claimRes = await _send(
        'POST',
        '/api/hub/pair/claim',
        body: <String, dynamic>{'code': trimmed},
      );
      final claimStatus = (_text(claimRes['status']) ?? '').toLowerCase();
      final claimed = _map(claimRes['peer']);
      if (claimed != null) {
        _writePeer(claimed);
        return <String, dynamic>{
          ...base,
          'status': 'consumed',
          'joined': true,
          'peer': claimed,
        };
      }
      if (claimStatus == 'expired') {
        return <String, dynamic>{...base, 'status': 'expired', 'joined': false};
      }
      if (claimStatus == 'consumed' || claimStatus == 'approved') {
        throw const HubPairingException(
          'invalid_response',
          '认领响应状态为已配对但缺少 peer',
          terminal: true,
        );
      }
      status = 'joined';
    } else if (status == 'consumed' && peer != null) {
      _writePeer(peer);
    } else if (status == 'approved') {
      status = 'consumed';
    }
    return <String, dynamic>{
      ...base,
      'status': status,
      'joined': joined || status == 'consumed',
      if (peer != null) 'peer': peer,
    };
  }

  /// 本地取消并清理当前配对码会话（会合服务未提供 cancel 端点，服务端按过期清理）。
  bool cancel() {
    final had = _session != null;
    _stopTimer();
    _session = null;
    return had;
  }

  void dispose() {
    _stopTimer();
    if (_ownsClient) {
      _client.close();
    }
  }

  void _startTimer() {
    if (pollInterval <= Duration.zero) {
      return;
    }
    _timer = Timer.periodic(pollInterval, (_) {
      unawaited(_pollTick());
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _pollTick() async {
    if (_polling || _session == null) {
      return;
    }
    _polling = true;
    try {
      await pollNow();
    } on HubPairingException catch (error) {
      final session = _session;
      if (session != null) {
        session.error = error.message;
        if (error.terminal) {
          session.status = 'error';
          _stopTimer();
        }
      }
    } on Object catch (error) {
      final session = _session;
      if (session != null) {
        session.error = '$error';
      }
    } finally {
      _polling = false;
    }
  }

  HubTrustedPeer _writePeer(Map<String, dynamic> peer) {
    final peerId = _text(peer['peerId']) ?? _text(peer['deviceId']);
    final kind = _text(peer['kind']);
    final publicKey = _text(peer['publicKey']);
    if (peerId == null || kind == null || publicKey == null) {
      throw const HubPairingException(
        'invalid_peer',
        '配对 peer 缺少 peerId / kind / publicKey',
        terminal: true,
      );
    }
    try {
      return _peerStore.pair(
        peerId: peerId,
        kind: kind,
        publicKey: publicKey,
        keyId: _text(peer['keyId']) ?? '',
        name: _text(peer['name']) ?? '',
        platform: _text(peer['platform']) ?? '',
        profile: _map(peer['profile']) ?? const <String, dynamic>{},
      );
    } on ArgumentError catch (error) {
      throw HubPairingException('invalid_peer', '写入配对 pin 失败：$error');
    }
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final rawPath = endpoint.path;
    final basePath = rawPath.endsWith('/')
        ? rawPath.substring(0, rawPath.length - 1)
        : rawPath;
    var uri = endpoint.replace(path: '$basePath$path');
    if (query != null && query.isNotEmpty) {
      uri = uri.replace(queryParameters: query);
    }
    return uri;
  }

  Map<String, String> _headers({bool jsonBody = false}) {
    final result = <String, String>{'accept': 'application/json'};
    for (final entry in headers.entries) {
      result[entry.key] = '${entry.value}';
    }
    if (jsonBody) {
      result.putIfAbsent('content-type', () => 'application/json');
    }
    return result;
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    http.Response response;
    try {
      final uri = _uri(path, query);
      if (method == 'GET') {
        response = await _client.get(uri, headers: _headers());
      } else {
        response = await _client.post(
          uri,
          headers: _headers(jsonBody: true),
          body: jsonEncode(body ?? const <String, dynamic>{}),
        );
      }
    } on Object catch (error) {
      throw HubPairingException('network', '配对会合服务请求失败：$error');
    }
    var decoded = const <String, dynamic>{};
    if (response.body.trim().isNotEmpty) {
      try {
        final raw = jsonDecode(response.body);
        if (raw is Map) {
          decoded = Map<String, dynamic>.from(raw);
        }
      } on FormatException {
        // 非 JSON 响应在下方按状态码处理。
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final code =
          _text(decoded['code']) ??
          _text(decoded['error']) ??
          'http_${response.statusCode}';
      final message =
          _text(decoded['message']) ??
          _text(decoded['error']) ??
          '配对会合服务返回 ${response.statusCode}';
      throw HubPairingException(
        code,
        message,
        statusCode: response.statusCode,
        terminal: response.statusCode >= 400 && response.statusCode < 500,
      );
    }
    return decoded;
  }

  static String? _text(Object? raw) {
    if (raw == null) {
      return null;
    }
    final value = raw.toString().trim();
    return value.isEmpty ? null : value;
  }

  static Map<String, dynamic>? _map(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  static DateTime? _parseExpires(Object? raw) {
    if (raw is num) {
      final value = raw.toInt();
      if (value <= 0) {
        return null;
      }
      if (value >= 100000000000) {
        return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
      }
      return DateTime.fromMillisecondsSinceEpoch(value * 1000, isUtc: true);
    }
    if (raw is String) {
      final text = raw.trim();
      if (text.isEmpty) {
        return null;
      }
      final numeric = int.tryParse(text);
      if (numeric != null) {
        return _parseExpires(numeric);
      }
      return DateTime.tryParse(text)?.toUtc();
    }
    return null;
  }
}
