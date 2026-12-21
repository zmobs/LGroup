import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../models/backup_models.dart';

typedef BrowserLauncher = Future<bool> Function(Uri uri);
typedef AuthorizationCodePrompt = Future<String?> Function(
  Uri authorizationUri,
);

String _normalizeCredential(String value) {
  return value.replaceAll(RegExp(r'[\s\u200B-\u200D\uFEFF]'), '');
}

class BaiduOAuth {
  BaiduOAuth({http.Client? client, BrowserLauncher? browserLauncher})
    : _client = client ?? http.Client(),
      _browserLauncher = browserLauncher ?? _launchExternal;

  static const String _authorizeEndpoint =
      'https://openapi.baidu.com/oauth/2.0/authorize';
  static const String _tokenEndpoint =
      'https://openapi.baidu.com/oauth/2.0/token';
  static const String _oobRedirectUri = 'oob';

  final http.Client _client;
  final BrowserLauncher _browserLauncher;

  Future<BaiduTokens?> authorize(
    BackupConfig config, {
    required AuthorizationCodePrompt requestCode,
  }) async {
    if (!config.hasBaiduCredentials) {
      throw const BackupException('请先填写 AppKey、SecretKey 和应用名');
    }

    final state = _createState();
    final authorizationUri = Uri.parse(_authorizeEndpoint).replace(
      queryParameters: {
        'response_type': 'code',
        'client_id': _normalizeCredential(config.appKey),
        'redirect_uri': _oobRedirectUri,
        'scope': 'basic,netdisk',
        'state': state,
      },
    );

    final opened = await _browserLauncher(authorizationUri);
    if (!opened) {
      throw const BackupException('无法打开浏览器，请检查系统默认浏览器设置');
    }

    final code = _extractCode(
      await requestCode(authorizationUri),
      expectedState: state,
    );
    if (code == null) {
      return null;
    }
    return _exchangeCode(config: config, code: code);
  }

  Future<BaiduTokens> refresh(BackupConfig config) async {
    final refreshToken = config.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) {
      throw const BackupException('登录已失效，请重新连接百度网盘');
    }

    final response = await _postToken({
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'client_id': _normalizeCredential(config.appKey),
      'client_secret': _normalizeCredential(config.appSecret),
    });
    return _parseTokenResponse(response, fallbackRefreshToken: refreshToken);
  }

  Future<BaiduTokens> _exchangeCode({
    required BackupConfig config,
    required String code,
  }) async {
    final response = await _postToken({
      'grant_type': 'authorization_code',
      'code': code,
      'client_id': _normalizeCredential(config.appKey),
      'client_secret': _normalizeCredential(config.appSecret),
      'redirect_uri': _oobRedirectUri,
    });
    return _parseTokenResponse(response);
  }

  Future<http.Response> _postToken(Map<String, String> fields) {
    return _client
        .post(
          Uri.parse(_tokenEndpoint),
          headers: const {'Content-Type': 'application/x-www-form-urlencoded'},
          body: fields,
        )
        .timeout(const Duration(seconds: 20));
  }

  String _createState() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  String? _extractCode(String? raw, {required String expectedState}) {
    final value = raw?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }

    final uri = Uri.tryParse(value);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final returnedState = uri.queryParameters['state'];
      if (returnedState != expectedState) {
        throw const BackupException('百度授权校验失败，请重新连接');
      }
      final code = uri.queryParameters['code']?.trim();
      if (code != null && code.isNotEmpty) {
        return code;
      }
    }
    return value;
  }

  BaiduTokens _parseTokenResponse(
    http.Response response, {
    String? fallbackRefreshToken,
  }) {
    Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException();
      }
      json = decoded;
    } catch (_) {
      throw BackupException('百度授权接口返回异常（HTTP ${response.statusCode}）');
    }

    final error = json['error'];
    if (error != null) {
      final description = json['error_description'] ?? error.toString();
      throw BackupException('百度授权失败：$description');
    }

    final accessToken = json['access_token'] as String?;
    final refreshToken =
        json['refresh_token'] as String? ?? fallbackRefreshToken;
    final expiresIn = json['expires_in'];
    if (accessToken == null ||
        accessToken.isEmpty ||
        refreshToken == null ||
        refreshToken.isEmpty ||
        expiresIn is! num) {
      throw const BackupException('百度授权接口返回了不完整的令牌信息');
    }

    return BaiduTokens(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAt: DateTime.now().add(Duration(seconds: expiresIn.toInt())),
    );
  }

  static Future<bool> _launchExternal(Uri uri) {
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
