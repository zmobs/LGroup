import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_info.dart';
import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../plugins/plugin_catalog_service.dart';

/// 报障接口失败：服务端返回的非 2xx、网络错误或本地校验失败。
class BugReportException implements Exception {
  const BugReportException(this.message, {this.statusCode = 0});

  final String message;

  /// HTTP 状态码；本地校验失败或网络错误时为 0。
  final int statusCode;

  @override
  String toString() => message;
}

/// 报障提交成功回执。
class BugReportReceipt {
  const BugReportReceipt({required this.id, required this.status});

  final String id;
  final String status;
}

/// 一键报障：采集本机诊断快照并以 multipart/form-data 提交到服务端。
///
/// 身份二选一：已登录账号用 `Authorization: Bearer <access token>`，否则用
/// 本机终端凭据 `x-terminal-id` + `x-terminal-token`（见 lg-server 报障接口）。
class BugReportService {
  BugReportService({
    required this.dataDirectory,
    required String serverUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : serverUrl = _normalizeBaseUrl(serverUrl),
       _client = client ?? http.Client();

  final Directory dataDirectory;

  /// 规范化后的服务端基址（无尾斜杠）。
  final String serverUrl;

  final Duration timeout;
  final http.Client _client;

  static const int maxDescriptionLength = 4000;
  static const int maxDiagnosticsChars = 60000;
  static const int maxScreenshotBytes = 5 * 1024 * 1024;

  static final RegExp _sensitiveLine = RegExp(
    r'(token|api[_-]?key|authorization)',
    caseSensitive: false,
  );

  static String _normalizeBaseUrl(String raw) {
    var value = raw.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// 当前平台（如 windows / macos / linux）。
  static String get currentPlatform => Platform.operatingSystem;

  /// 当前 CPU 架构（从 [Platform.version] 解析，如 x64 / arm64）。
  static String get currentArch {
    final match = RegExp(
      r'on\s+"?[a-z0-9]+_([a-z0-9]+)"?',
      caseSensitive: false,
    ).firstMatch(Platform.version);
    return match?.group(1)?.toLowerCase() ?? '';
  }

  static String get currentDeviceName {
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  /// 去掉日志里可能带凭据的行（token / api_key / authorization）。
  ///
  /// 服务端还会再脱敏一次，这里是客户端侧的二次保险。
  static String redactLogText(String raw) {
    if (raw.isEmpty) {
      return raw;
    }
    final kept = <String>[];
    for (final line in raw.split('\n')) {
      if (_sensitiveLine.hasMatch(line)) {
        continue;
      }
      kept.add(line);
    }
    return kept.join('\n');
  }

  /// 组装诊断 JSON 字符串：应用信息、网络/LAN 直连状态、插件摘要与脱敏日志。
  Future<String> collectDiagnostics() async {
    final networkStatus = await _readOptionalFile(
      p.join(dataDirectory.path, 'network', 'status.json'),
    );
    final lanDirect = await _readOptionalFile(
      p.join(dataDirectory.path, 'lan_direct', 'status.json'),
    );

    final catalog = PluginCatalogService.instance;
    final plugins = <String, Object?>{
      'loaded': catalog.loaded,
      'entries': <Map<String, Object?>>[
        for (final entry in catalog.entries)
          <String, Object?>{
            'id': entry.manifest.id,
            'name': entry.manifest.name,
            'version': entry.manifest.version,
            'enabled': entry.enabled,
          },
      ],
      'installed': <Map<String, Object?>>[
        for (final record in catalog.installed.values)
          <String, Object?>{
            'id': record.id,
            'version': record.version,
            'enabled': record.enabled,
          },
      ],
      'failures': <Map<String, Object?>>[
        for (final failure in catalog.failures)
          <String, Object?>{
            'id': failure.pluginId,
            'version': failure.version,
            'reason': failure.reason,
          },
      ],
    };

    String logs;
    try {
      logs = redactLogText(
        await AppLogger.instance.readTail(maxChars: maxDiagnosticsChars),
      );
    } catch (_) {
      logs = '';
    }

    final payload = <String, Object?>{
      'collectedAt': DateTime.now().toUtc().toIso8601String(),
      'app': <String, Object?>{
        'name': AppInfo.name,
        'version': AppInfo.version,
        'versionLabel': AppInfo.versionLabel,
        'buildNumber': AppInfo.buildNumber,
        'buildDate': AppInfo.buildDate,
        'platform': currentPlatform,
        'arch': currentArch,
      },
      'networkStatus': networkStatus,
      'lanDirect': lanDirect,
      'plugins': plugins,
      'logs': logs,
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<String?> _readOptionalFile(String path) async {
    final file = File(path);
    try {
      if (!await file.exists()) {
        return null;
      }
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  /// 提交报障。
  ///
  /// [accessToken] 非空时用账号 Bearer 鉴权；否则必须提供 [terminalCredentials]。
  /// [screenshotPath] 可选，按扩展名映射 `image/png` 或 `image/jpeg`。
  Future<BugReportReceipt> submit({
    String? accessToken,
    ChatCredentials? terminalCredentials,
    required String description,
    String? screenshotPath,
  }) async {
    final trimmed = description.trim();
    if (trimmed.isEmpty) {
      throw const BugReportException('请填写问题描述');
    }
    if (trimmed.length > maxDescriptionLength) {
      throw const BugReportException('问题描述不能超过 4000 字');
    }
    final token = accessToken?.trim() ?? '';
    final terminal = terminalCredentials;
    final useAccount = token.isNotEmpty;
    final useTerminal =
        !useAccount &&
        terminal != null &&
        terminal.terminalId.trim().isNotEmpty &&
        terminal.token.trim().isNotEmpty;
    if (!useAccount && !useTerminal) {
      throw const BugReportException('请先登录账号后再提交报障');
    }
    if (serverUrl.isEmpty ||
        (!serverUrl.startsWith('http://') &&
            !serverUrl.startsWith('https://'))) {
      throw const BugReportException('服务器地址无效');
    }

    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$serverUrl/api/bug-reports'),
    );
    if (useAccount) {
      request.headers['authorization'] = 'Bearer $token';
    } else if (useTerminal) {
      request.headers['x-terminal-id'] = terminal.terminalId.trim();
      request.headers['x-terminal-token'] = terminal.token.trim();
      request.fields['terminalId'] = terminal.terminalId.trim();
    }

    request.fields['description'] = trimmed;
    request.fields['platform'] = currentPlatform;
    request.fields['arch'] = currentArch;
    request.fields['appVersion'] = AppInfo.clientVersion;
    request.fields['deviceName'] = currentDeviceName;
    request.fields['diagnostics'] = await collectDiagnostics();

    final screenshot = await _buildScreenshotPart(screenshotPath);
    if (screenshot != null) {
      request.files.add(screenshot);
    }

    final http.Response response;
    try {
      final streamed = await _client.send(request).timeout(timeout);
      response = await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException {
      throw BugReportException('提交报障超时，请检查网络后重试');
    } on BugReportException {
      rethrow;
    } catch (error) {
      throw BugReportException('提交报障失败：$error');
    }

    final body = _decodeJsonMap(response.bodyBytes);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      final id = body?['id'];
      if (id is! String || id.trim().isEmpty) {
        throw BugReportException(
          '服务器响应无效（HTTP ${response.statusCode}）',
          statusCode: response.statusCode,
        );
      }
      final status = body?['status'];
      return BugReportReceipt(
        id: id.trim(),
        status: status is String && status.isNotEmpty ? status : 'pending',
      );
    }

    final message = body?['error'];
    throw BugReportException(
      message is String && message.trim().isNotEmpty
          ? message.trim()
          : '提交报障失败（HTTP ${response.statusCode}）',
      statusCode: response.statusCode,
    );
  }

  Future<http.MultipartFile?> _buildScreenshotPart(
    String? screenshotPath,
  ) async {
    final raw = screenshotPath?.trim() ?? '';
    if (raw.isEmpty) {
      return null;
    }
    final file = File(raw);
    if (!await file.exists()) {
      throw const BugReportException('截图文件不存在，请重新截屏或选择图片');
    }
    final ext = p.extension(file.path).toLowerCase();
    final String mime;
    final String filename;
    if (ext == '.png') {
      mime = 'image/png';
      filename = 'screenshot.png';
    } else if (ext == '.jpg' || ext == '.jpeg') {
      mime = 'image/jpeg';
      filename = 'screenshot.jpg';
    } else {
      throw const BugReportException('截图仅支持 PNG 或 JPEG 格式');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      throw const BugReportException('截图文件为空，请重新截屏或选择图片');
    }
    if (bytes.length > maxScreenshotBytes) {
      throw const BugReportException('截图不能超过 5 MB');
    }
    return http.MultipartFile.fromBytes(
      'screenshot',
      bytes,
      filename: filename,
      contentType: http.MediaType.parse(mime),
    );
  }

  static Map<String, dynamic>? _decodeJsonMap(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return decoded.map((key, value) => MapEntry('$key', value));
      }
    } catch (_) {
      // 非 JSON 错误体按 HTTP 状态码兜底。
    }
    return null;
  }

  void close() {
    _client.close();
  }
}
