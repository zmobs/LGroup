import 'dart:convert';

import 'package:dobuilder_chat_core/chat_models.dart';
import 'package:http/http.dart' as http;

import 'artifact.dart';

/// 读产物索引失败。[message] 直接给界面用，中文、一句话。
class ArtifactIndexException implements Exception {
  const ArtifactIndexException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 分身产物索引客户端：问服务端「各平台当前最新的产物是哪个构建」。
///
/// 只读、按终端凭据鉴权（`x-terminal-id` / `x-terminal-token`）。只看最新版，
/// 不支持历史版本——服务端每个 `(platform, arch, kind)` 只留一份 `latest.json`。
class ArtifactIndexService {
  ArtifactIndexService({
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  /// 关闭底层 HTTP 客户端；页面释放时调用。
  void close() {
    _client.close();
  }

  Future<List<SatelliteArtifact>> fetchLatest({
    required ChatCredentials credentials,
  }) async {
    final base = normalizeChatServerUrl(credentials.serverUrl);
    final response = await _client
        .get(
          Uri.parse('$base/api/artifacts/latest'),
          headers: <String, String>{
            'x-terminal-id': credentials.terminalId,
            'x-terminal-token': credentials.token,
          },
        )
        .timeout(timeout);

    // 旧部署还没有这个接口：按「没有产物」处理，不要把整页的红条拉出来。
    if (response.statusCode == 404) {
      return const <SatelliteArtifact>[];
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const ArtifactIndexException('终端凭据无效，读不到产物索引');
    }
    if (response.statusCode != 200) {
      throw ArtifactIndexException('读取产物索引失败：HTTP ${response.statusCode}');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const ArtifactIndexException('产物索引返回格式无法识别');
    }
    final raw = decoded['artifacts'];
    if (raw is! List) {
      return const <SatelliteArtifact>[];
    }
    final artifacts = <SatelliteArtifact>[];
    for (final item in raw) {
      final parsed = SatelliteArtifact.tryParse(item);
      if (parsed != null) {
        artifacts.add(parsed);
      }
    }
    return List<SatelliteArtifact>.unmodifiable(artifacts);
  }
}
