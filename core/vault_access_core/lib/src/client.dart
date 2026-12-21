import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'protocol.dart';

class VaultAccessException implements Exception {
  const VaultAccessException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 本机 CLI 默认数据目录，与 AppConfig.defaultDataDirectory 保持一致。
Directory defaultVaultDataDirectory({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isMacOS) {
    final home = env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory(
        p.join(home, 'Library', 'Application Support', 'DoBuilder', 'data'),
      );
    }
  }
  final appData = env['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory(p.join(appData, 'DoBuilder', 'data'));
  }
  final home = env['USERPROFILE'] ?? env['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory(p.join(home, '.do_builder', 'data'));
  }
  return Directory(p.join(Directory.current.path, 'DoBuilder', 'data'));
}

File vaultCliEndpointFileForDataDirectory(Directory dataDirectory) {
  return File(p.join(dataDirectory.path, 'vault', 'cli_endpoint.json'));
}

Future<String> readVaultKeypassFile(File file) async {
  if (!await file.exists()) {
    throw VaultAccessException(
      'keypass_file_missing',
      'keypass 文件不存在：${file.path}',
    );
  }
  final value = (await file.readAsString()).trim();
  if (!isVaultKeypassFormat(value)) {
    throw const VaultAccessException(
      'keypass_file_invalid',
      'keypass 文件内容不是有效的 dbvk_ 口令',
    );
  }
  return value;
}

class VaultEndpoint {
  const VaultEndpoint({required this.port, required this.protocol});

  final int port;
  final int protocol;

  static Future<VaultEndpoint> read(File file) async {
    if (!await file.exists()) {
      throw const VaultAccessException(
        'app_unavailable',
        '没有找到本机访问端点；请先启动并解锁 DoBuilder',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object {
      throw const VaultAccessException('protocol_mismatch', '本机访问端点文件损坏');
    }
    if (decoded is! Map) {
      throw const VaultAccessException(
        'protocol_mismatch',
        '本机访问端点文件不是 JSON 对象',
      );
    }
    final map = decoded.cast<String, Object?>();
    final protocol = map['protocol'];
    final port = map['port'];
    if (protocol is! int || protocol != vaultAccessProtocolVersion) {
      throw const VaultAccessException(
        'protocol_mismatch',
        'App 与 vault CLI 协议版本不一致，请升级到同一版本',
      );
    }
    if (port is! int || port < 1 || port > 65535) {
      throw const VaultAccessException('protocol_mismatch', '本机访问端点端口无效');
    }
    return VaultEndpoint(port: port, protocol: protocol);
  }
}

/// 本机 CLI 客户端：只走 loopback，不读取保险箱数据库。
class VaultAccessClient {
  VaultAccessClient({
    required this.endpointFile,
    required this.keypass,
    this.timeout = const Duration(seconds: 5),
  });

  final File endpointFile;
  final String keypass;
  final Duration timeout;

  Future<VaultStatus> status() async {
    final data = await _send('GET', vaultStatusPath);
    return VaultStatus.fromJson(data);
  }

  Future<List<VaultPublicShare>> list() async {
    final data = await _send('GET', vaultOptionsPath);
    final raw = data['shares'];
    if (raw is! List) {
      throw const VaultAccessException('bad_response', 'App 返回的分享列表格式不正确');
    }
    return <VaultPublicShare>[
      for (final item in raw)
        if (item is Map)
          VaultPublicShare.fromJson(item.cast<String, Object?>()),
    ];
  }

  Future<VaultReadResult> read({required String shareId}) async {
    final data = await _send(
      'POST',
      vaultReadPath,
      body: <String, Object?>{'shareId': shareId},
    );
    return VaultReadResult.fromJson(data);
  }

  Future<Map<String, Object?>> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    final endpoint = await VaultEndpoint.read(endpointFile);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = ((_) => 'DIRECT');
    try {
      final request = await client
          .openUrl(method, Uri.parse('http://127.0.0.1:${endpoint.port}$path'))
          .timeout(timeout);
      request.headers.set(vaultAuthorizationHeader, 'Bearer $keypass');
      request.headers.set(vaultProtocolHeader, '$vaultAccessProtocolVersion');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(timeout);
      final text = await utf8.decoder.bind(response).join().timeout(timeout);
      final Object? decoded;
      try {
        decoded = text.trim().isEmpty ? null : jsonDecode(text);
      } on FormatException {
        throw const VaultAccessException('bad_response', 'App 返回的不是有效 JSON');
      }
      if (decoded is! Map) {
        throw VaultAccessException(
          'bad_response',
          'App 返回 HTTP ${response.statusCode}，但内容不是 JSON 对象',
        );
      }
      final map = decoded.cast<String, Object?>();
      if (map['ok'] != true) {
        final error = map['error'];
        if (error is Map) {
          final errorMap = error.cast<String, Object?>();
          final code = errorMap['code'];
          final message = errorMap['message'];
          throw VaultAccessException(
            code is String && code.trim().isNotEmpty ? code : 'bad_response',
            message is String && message.trim().isNotEmpty
                ? message
                : 'App 拒绝了请求（HTTP ${response.statusCode}）',
          );
        }
        throw VaultAccessException(
          'bad_response',
          'App 拒绝了请求（HTTP ${response.statusCode}）',
        );
      }
      final data = map['data'];
      if (data is Map) {
        return data.cast<String, Object?>();
      }
      throw const VaultAccessException('bad_response', 'App 返回的数据格式不正确');
    } on VaultAccessException {
      rethrow;
    } on SocketException {
      throw const VaultAccessException(
        'app_unavailable',
        '无法连接 DoBuilder：应用未运行或尚未解锁',
      );
    } on TimeoutException {
      throw const VaultAccessException(
        'app_unavailable',
        '连接 DoBuilder 超时：应用未响应',
      );
    } on HttpException catch (error) {
      throw VaultAccessException('network', '连接 DoBuilder 失败：$error');
    } finally {
      client.close(force: true);
    }
  }
}
