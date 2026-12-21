import 'dart:async';
import 'dart:convert';

import 'package:dobuilder_chat_core/chat_models.dart';
import 'package:http/http.dart' as http;

import 'artifact.dart';
import 'artifact_index_client.dart';
import 'device.dart';
import 'version_report.dart';

/// 巡检请求失败。[code] 给 CLI 的 JSON 信封用。
class SatelliteRequestException implements Exception {
  const SatelliteRequestException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 主终端侧版本巡检：读席位列表 + 最新产物，组装成报告。
///
/// 只依赖两个现有接口，不改服务端：
/// - `GET /api/terminals/slots?room=`（主终端凭据；返回 `slots[].version`）
/// - `GET /api/artifacts/latest`（终端凭据；返回各平台最新产物）
class SatelliteVersionService {
  SatelliteVersionService({
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;

  /// [fallbackSha]：服务端没有产物索引时的退路（主终端当前提交 / 显式指定）。
  ///
  /// 不主动覆盖已有产物：只有 `/api/artifacts/latest` 返回空时才用它，
  /// 避免把「本机代码比产物新」误当成部署版本。
  Future<SatelliteVersionReport> check({
    required ChatCredentials credentials,
    bool includePrimary = false,
    DateTime Function()? clock,
    String? fallbackSha,
    String fallbackLabel = '主终端代码',
  }) async {
    final base = normalizeChatServerUrl(credentials.serverUrl);
    if (base.isEmpty) {
      throw const SatelliteRequestException('invalid_server', '服务器地址不合法，无法巡检');
    }

    final results = await Future.wait<Object>(<Future<Object>>[
      _fetchSlots(credentials: credentials, base: base),
      _fetchArtifacts(credentials: credentials),
    ]);
    final slots = results[0] as List<SatelliteDevice>;
    final artifacts = results[1] as List<SatelliteArtifact>;

    final wanted = <SatelliteDevice>[
      for (final device in slots)
        if (device.isClaimed && (includePrimary || !device.isPrimary)) device,
    ];

    var reference = 'artifact';
    var referenceSha = '';
    var referenceLabel = '最新产物';
    var effectiveArtifacts = artifacts;
    final fallback = (fallbackSha ?? '').trim();
    if (artifacts.isEmpty && fallback.isNotEmpty) {
      reference = 'git';
      referenceSha = fallback;
      referenceLabel = fallbackLabel;
      final platforms = <String>{for (final device in wanted) device.platform};
      effectiveArtifacts = <SatelliteArtifact>[
        for (final platform in platforms)
          SatelliteArtifact(
            platform: platform,
            arch: 'git',
            kind: 'agent',
            sha: fallback,
            file: 'git',
            size: 0,
            sha256: '',
            builtAt: 0,
            runner: '',
          ),
      ];
    }

    final devices = <DeviceVersionCheck>[
      for (final device in wanted)
        resolveDeviceDrift(
          device: device,
          artifacts: effectiveArtifacts,
          referenceLabel: referenceLabel,
        ),
    ];
    return SatelliteVersionReport(
      checkedAt: (clock ?? DateTime.now)(),
      serverUrl: base,
      devices: List<DeviceVersionCheck>.unmodifiable(devices),
      reference: reference,
      referenceSha: referenceSha,
    );
  }

  Future<List<SatelliteDevice>> _fetchSlots({
    required ChatCredentials credentials,
    required String base,
  }) async {
    final uri = Uri.parse('$base/api/terminals/slots')
        .replace(queryParameters: _roomQuery(credentials.room));
    final http.Response response;
    try {
      response = await _client
          .get(uri, headers: _headers(credentials))
          .timeout(timeout);
    } on TimeoutException {
      throw const SatelliteRequestException('network', '读取终端名额超时');
    } on Object catch (error) {
      throw SatelliteRequestException('network', '读取终端名额失败：$error');
    }

    if (response.statusCode == 401) {
      throw const SatelliteRequestException(
        'auth',
        '主终端凭据无效或已失效，请在这台机器重新登录/配对',
      );
    }
    if (response.statusCode == 403) {
      throw const SatelliteRequestException(
        'forbidden',
        '这台机器保存的不是本账号的主终端凭据，无法读取名额列表',
      );
    }
    if (response.statusCode == 404) {
      throw const SatelliteRequestException(
        'unsupported_server',
        '服务端没有终端名额接口，请先升级服务端',
      );
    }
    if (response.statusCode != 200) {
      throw SatelliteRequestException(
        'server',
        '读取终端名额失败：HTTP ${response.statusCode}',
      );
    }

    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const SatelliteRequestException('server', '终端名额返回格式无法识别');
    }
    if (decoded is! Map) {
      throw const SatelliteRequestException('server', '终端名额返回格式无法识别');
    }
    final raw = decoded['slots'];
    if (raw is! List) {
      return const <SatelliteDevice>[];
    }
    final devices = <SatelliteDevice>[];
    for (final item in raw) {
      final parsed = SatelliteDevice.tryParse(item);
      if (parsed != null) {
        devices.add(parsed);
      }
    }
    return List<SatelliteDevice>.unmodifiable(devices);
  }

  Future<List<SatelliteArtifact>> _fetchArtifacts({
    required ChatCredentials credentials,
  }) async {
    try {
      return await ArtifactIndexService(
        client: _client,
        timeout: timeout,
      ).fetchLatest(credentials: credentials);
    } on ArtifactIndexException catch (error) {
      throw SatelliteRequestException('artifacts', error.message);
    } on TimeoutException {
      throw const SatelliteRequestException('network', '读取产物索引超时');
    } on Object catch (error) {
      throw SatelliteRequestException('artifacts', '读取产物索引失败：$error');
    }
  }

  static Map<String, String>? _roomQuery(String room) {
    final value = room.trim();
    return value.isEmpty ? null : <String, String>{'room': value};
  }

  static Map<String, String> _headers(ChatCredentials credentials) {
    return <String, String>{
      'x-terminal-id': credentials.terminalId,
      'x-terminal-token': credentials.token,
    };
  }
}
