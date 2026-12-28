import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../hub_version.dart';

/// 控制端点权限/协议错误。
class HubControlException implements Exception {
  const HubControlException(this.code, this.message, {this.statusCode = 400});

  final String code;
  final String message;
  final int statusCode;

  @override
  String toString() => 'HubControlException($code): $message';
}

/// 控制端点文件内容：`<数据目录>/hub/hub.endpoint.json`，权限 0600。
///
/// 只绑定回环地址 + 每进程随机 token；桌面 UI / CLI 通过它找到 Hub daemon。
class HubControlEndpoint {
  const HubControlEndpoint({
    required this.service,
    required this.version,
    required this.protocol,
    required this.pid,
    required this.host,
    required this.port,
    required this.token,
    required this.dataDirectory,
    required this.startedAt,
    this.hubId = '',
    this.schemaVersion = 0,
  });

  final String service;
  final String version;
  final int protocol;
  final int pid;
  final String host;
  final int port;
  final String token;
  final String dataDirectory;
  final DateTime startedAt;
  final String hubId;
  final int schemaVersion;

  bool get isLoopbackHost =>
      host == '127.0.0.1' || host == '::1' || host == 'localhost';

  Uri uri(String path) =>
      Uri(scheme: 'http', host: host, port: port, path: path);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'service': service,
    'version': version,
    'protocol': protocol,
    'pid': pid,
    'host': host,
    'port': port,
    'token': token,
    'dataDirectory': dataDirectory,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'hubId': hubId,
    'schemaVersion': schemaVersion,
  };

  factory HubControlEndpoint.fromJson(Map<String, dynamic> json) {
    T requireField<T>(String key) {
      final value = json[key];
      if (value is! T) {
        throw HubControlException(
          'bad_endpoint',
          '控制端点文件缺少字段或类型错误：$key',
          statusCode: 500,
        );
      }
      return value;
    }

    final startedAtRaw = requireField<String>('startedAt');
    final startedAt = DateTime.tryParse(startedAtRaw);
    if (startedAt == null) {
      throw const HubControlException(
        'bad_endpoint',
        '控制端点文件 startedAt 非法',
        statusCode: 500,
      );
    }
    final host = requireField<String>('host');
    final port = requireField<int>('port');
    if (!(host == '127.0.0.1' || host == '::1' || host == 'localhost') ||
        port <= 0 ||
        port > 65535) {
      throw const HubControlException(
        'bad_endpoint',
        '控制端点不是合法回环地址',
        statusCode: 500,
      );
    }
    return HubControlEndpoint(
      service: requireField<String>('service'),
      version: requireField<String>('version'),
      protocol: requireField<int>('protocol'),
      pid: requireField<int>('pid'),
      host: host,
      port: port,
      token: requireField<String>('token'),
      dataDirectory: requireField<String>('dataDirectory'),
      startedAt: startedAt,
      hubId: json['hubId'] is String ? json['hubId'] as String : '',
      schemaVersion: json['schemaVersion'] is int
          ? json['schemaVersion'] as int
          : 0,
    );
  }

  /// 读取端点文件；不存在/损坏时返回 null（由调用方区分「未运行」）。
  static Future<HubControlEndpoint?> read(File file) async {
    if (!await file.exists()) {
      return null;
    }
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      return HubControlEndpoint.fromJson(Map<String, dynamic>.from(decoded));
    } on Object {
      return null;
    }
  }

  /// 原子写入端点文件，并在 Unix 上收紧为 0600。
  static Future<void> write(File file, HubControlEndpoint endpoint) async {
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.endpoint.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    await tmp.writeAsString(jsonEncode(endpoint.toJson()), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', <String>['600', tmp.path]);
      } on Object {
        // 权限设置失败不应阻止 daemon 启动；端点只绑定回环。
      }
    }
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  /// 只有端点文件仍属于本进程（pid/port 匹配）时才删除，避免误删新实例的文件。
  static Future<void> deleteIfOwned(
    File file, {
    required int pid,
    required int port,
  }) async {
    final current = await read(file);
    if (current == null) {
      return;
    }
    if (current.pid != pid || current.port != port) {
      return;
    }
    try {
      await file.delete();
    } on Object {
      // 已被删除或无权删除时忽略。
    }
  }
}

/// 生成每会话 token（32 字节随机数的 base64url）。
String generateControlToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return base64UrlEncode(bytes).replaceAll('=', '');
}

/// 常量时间字符串比较，避免 token 校验泄露时序信息。
bool hubConstantTimeEquals(String a, String b) {
  final left = utf8.encode(a);
  final right = utf8.encode(b);
  var diff = left.length ^ right.length;
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    diff |= l ^ r;
  }
  return diff == 0;
}

/// Host 头是否为回环主机（防 DNS rebinding）；支持带端口与 IPv6 方括号。
bool isLoopbackHostHeader(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return false;
  }
  var host = raw.trim().toLowerCase();
  if (host.startsWith('[')) {
    final end = host.indexOf(']');
    if (end < 0) {
      return false;
    }
    host = host.substring(1, end);
  } else {
    final colon = host.lastIndexOf(':');
    if (colon >= 0 && host.indexOf(':') == colon) {
      host = host.substring(0, colon);
    }
  }
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// 控制端点的服务名（与 `hub_protocol.dart` 的 `kHubServiceName` 保持一致）。
const String kHubControlService = 'lgroup-hub';

/// 控制端点协议版本（仅用于诊断；业务协议版本走 HubLink）。
const String kHubControlVersion = kHubCoreVersion;
