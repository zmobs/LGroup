import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show ChatClientInfo, normalizeChatServerUrl;
import 'package:path/path.dart' as p;

import '../../core/app_info.dart';
import '../chat/chat_server_url.dart';
import '../chat/device_identity.dart';

/// 服务端返回的单个版本发布信息。
class AppReleaseInfo {
  const AppReleaseInfo({
    required this.id,
    required this.appId,
    required this.platform,
    required this.arch,
    required this.channel,
    required this.version,
    required this.build,
    required this.sha256,
    required this.size,
    required this.format,
    required this.downloadUrl,
    required this.notes,
    required this.mandatory,
    required this.minSupportedVersion,
    required this.publishedAt,
  });

  final String id;
  final String appId;
  final String platform;
  final String arch;
  final String channel;
  final String version;
  final String build;
  final String sha256;
  final int size;
  final String format;

  /// 已解析成绝对地址的下载链接。
  final String downloadUrl;
  final String notes;
  final bool mandatory;
  final String minSupportedVersion;
  final int publishedAt;

  static AppReleaseInfo? tryParse(Object? value, {required String serverBase}) {
    if (value is! Map) {
      return null;
    }
    String read(String key) {
      final raw = value[key];
      return raw is String ? raw.trim() : '';
    }

    final id = read('id');
    final version = read('version');
    final sha256 = read('sha256').toLowerCase();
    final rawDownload = read('downloadUrl');
    final rawUrl = read('url');
    final downloadUrl = rawDownload.isNotEmpty
        ? _resolveUrl(serverBase, rawDownload)
        : _resolveUrl(serverBase, rawUrl);
    if (id.isEmpty || version.isEmpty || downloadUrl.isEmpty) {
      return null;
    }
    final size = value['size'];
    final publishedAt = value['publishedAt'];
    return AppReleaseInfo(
      id: id,
      appId: read('appId'),
      platform: read('platform'),
      arch: read('arch'),
      channel: read('channel'),
      version: version,
      build: read('build'),
      sha256: sha256,
      size: size is num ? size.toInt() : 0,
      format: read('format'),
      downloadUrl: downloadUrl,
      notes: read('notes'),
      mandatory: value['mandatory'] == true,
      minSupportedVersion: read('minSupportedVersion'),
      publishedAt: publishedAt is num ? publishedAt.toInt() : 0,
    );
  }

  static String _resolveUrl(String base, String url) {
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return url;
    }
    if (url.startsWith('/')) {
      return '$base$url';
    }
    return '';
  }
}

/// 一次更新检查结果。
class AppUpdateCheckResult {
  const AppUpdateCheckResult({
    required this.currentVersion,
    required this.latestVersion,
    required this.updateAvailable,
    required this.mandatory,
    required this.release,
    required this.serverVersion,
  });

  final String currentVersion;
  final String latestVersion;
  final bool updateAvailable;
  final bool mandatory;
  final AppReleaseInfo? release;
  final String serverVersion;
}

class AppUpdateException implements Exception {
  const AppUpdateException(this.message, {this.code = ''});

  final String message;
  final String code;

  @override
  String toString() => message;
}

/// 客户端应用更新：查询服务端发布清单、下载并校验 SHA-256。
class AppUpdateService {
  AppUpdateService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  /// 检查当前宿主是否有可用更新；服务端无发布记录时返回 updateAvailable=false。
  /// [skipVersion] 非空时由服务端直接过滤该版本（服务端返回的
  /// `updateAvailable` 会变成 false）。主终端控制器默认不传，保留发布信息
  /// 以便设置页展示“已跳过”并允许取消跳过，是否提示由本地状态决定。
  Future<AppUpdateCheckResult> check({
    required Directory dataDirectory,
    String? serverUrl,
    String channel = 'stable',
    String skipVersion = '',
  }) async {
    final rawBase =
        serverUrl ?? await resolveChatServerUrl(dataDirectory: dataDirectory);
    final base = normalizeChatServerUrl(rawBase);
    if (base.isEmpty) {
      throw const AppUpdateException('服务器地址无效');
    }
    final identity = await DeviceIdentityService(dataDirectory).loadOrCreate();
    final info = ChatClientInfo.current;
    final version = info.version.isNotEmpty
        ? info.version
        : AppInfo.clientVersion;
    final platform = info.platform.isNotEmpty
        ? info.platform
        : ChatClientInfo.platformName();
    final arch = info.arch.isNotEmpty ? info.arch : ChatClientInfo.archName();
    final uri = Uri.parse('$base/api/releases/latest').replace(
      queryParameters: <String, String>{
        'app': 'lgroup',
        'platform': platform,
        'arch': arch,
        'channel': channel,
        'currentVersion': version,
        'deviceId': identity.deviceId,
        if (skipVersion.trim().isNotEmpty) 'skipVersion': skipVersion.trim(),
      },
    );
    final response = await _client
        .get(uri, headers: info.headers)
        .timeout(const Duration(seconds: 15));
    final body = _decodeBody(response.bodyBytes);
    if (response.statusCode == 426) {
      final minVersion = body?['minClientVersion'];
      throw AppUpdateException(
        '当前版本过低，请升级到 ${minVersion is String ? minVersion : '最新版本'} 或更高版本',
        code: body?['code'] is String ? body!['code'] as String : '',
      );
    }
    if (response.statusCode != 200 || body == null) {
      final message = body?['error'];
      throw AppUpdateException(
        message is String && message.trim().isNotEmpty
            ? message.trim()
            : '检查更新失败（HTTP ${response.statusCode}）',
      );
    }
    final release = AppReleaseInfo.tryParse(body['release'], serverBase: base);
    String asString(String key) {
      final raw = body[key];
      return raw is String ? raw.trim() : '';
    }

    return AppUpdateCheckResult(
      currentVersion: asString('currentVersion').isEmpty
          ? version
          : asString('currentVersion'),
      latestVersion: asString('latestVersion'),
      updateAvailable: body['updateAvailable'] == true,
      mandatory: body['mandatory'] == true,
      release: release,
      serverVersion: asString('serverVersion'),
    );
  }

  /// 下载更新包到 `<数据目录>/updates/` 并校验 SHA-256；返回校验后的文件。
  Future<File> download({
    required AppUpdateCheckResult update,
    required Directory dataDirectory,
    void Function(int received, int? total)? onProgress,
  }) async {
    final release = update.release;
    if (release == null || !update.updateAvailable) {
      throw const AppUpdateException('当前没有可下载的更新');
    }
    final dir = Directory(p.join(dataDirectory.path, 'updates'));
    await dir.create(recursive: true);
    final extension = release.format.isEmpty ? 'bin' : release.format;
    final target = File(
      p.join(
        dir.path,
        '${release.appId}-${release.version}-${release.platform}-${release.arch}.$extension',
      ),
    );
    final temp = File('${target.path}.download');
    if (await temp.exists()) {
      await temp.delete();
    }
    final request = http.Request('GET', Uri.parse(release.downloadUrl));
    request.headers.addAll(ChatClientInfo.current.headers);
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppUpdateException('下载更新失败（HTTP ${response.statusCode}）');
    }
    final total = response.contentLength ?? release.size;
    final sink = temp.openWrite();
    final digestCollector = _DigestCollector();
    final digestSink = sha256.startChunkedConversion(digestCollector);
    var received = 0;
    try {
      await for (final chunk in response.stream) {
        sink.add(chunk);
        digestSink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total > 0 ? total : null);
      }
      await sink.close();
      digestSink.close();
    } catch (error) {
      await sink.close();
      if (await temp.exists()) {
        await temp.delete();
      }
      throw AppUpdateException('下载更新中断：$error');
    }
    final actual = digestCollector.value?.toString() ?? '';
    if (release.sha256.isNotEmpty && actual != release.sha256) {
      if (await temp.exists()) {
        await temp.delete();
      }
      throw AppUpdateException('更新包校验失败：SHA-256 不一致');
    }
    if (await target.exists()) {
      await target.delete();
    }
    await temp.rename(target.path);
    return target;
  }

  void close() {
    _client.close();
  }

  static Map<String, dynamic>? _decodeBody(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry(key.toString(), value));
      }
    } catch (_) {
      // 非 JSON 响应交给调用方按状态码报错。
    }
    return null;
  }
}

class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
