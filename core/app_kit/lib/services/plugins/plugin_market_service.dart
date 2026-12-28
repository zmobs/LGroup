import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../models/chat_models.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import '../chat/chat_credentials_store.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'plugin_market_keys.dart';
import 'plugin_ui_action_registry.dart';

PluginInstallService _createPluginInstallService(
  Directory dataDirectory,
  PluginHostEligibility? eligibility,
) {
  PluginUiActionRegistry.instance;
  return PluginInstallService(dataDirectory, eligibility: eligibility);
}

/// 市场访问失败；[message] 可直接展示。
final class PluginMarketException implements Exception {
  const PluginMarketException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class MarketPluginSummary {
  const MarketPluginSummary({
    required this.id,
    required this.name,
    required this.description,
    required this.repo,
    required this.version,
    required this.hostApiVersion,
    required this.uiSchemaVersion,
    this.platforms = const <String>{},
    this.publishedAt,
  });

  final String id;
  final String name;
  final String description;
  final String repo;
  final String version;
  final int hostApiVersion;
  final int uiSchemaVersion;

  /// 插件 manifest 声明的桌面主终端平台（`windows` / `macos` / `linux`）；
  /// 空集表示不额外限制。
  final Set<String> platforms;
  final int? publishedAt;

  static MarketPluginSummary? tryParse(Object? value) {
    final map = _map(value);
    if (map == null) {
      return null;
    }
    final id = _string(map['id']);
    final name = _string(map['name']);
    final version = _string(map['version']);
    if (id == null || name == null || version == null) {
      return null;
    }
    return MarketPluginSummary(
      id: id,
      name: name,
      description: _string(map['description']) ?? '',
      repo: _string(map['repo']) ?? '',
      version: version,
      hostApiVersion:
          _int(map['host_api_version'] ?? map['hostApiVersion']) ?? 1,
      uiSchemaVersion:
          _int(map['ui_schema_version'] ?? map['uiSchemaVersion']) ?? 1,
      platforms: _platformSet(map['platforms']),
      publishedAt: _int(map['published_at'] ?? map['publishedAt']),
    );
  }
}

final class MarketArtifact {
  const MarketArtifact({
    required this.platform,
    required this.arch,
    required this.fileName,
    required this.sha256,
    required this.size,
    required this.url,
  });

  final String platform;
  final String arch;
  final String fileName;
  final String sha256;
  final int size;
  final String url;

  static MarketArtifact? tryParse(Object? value, {required String baseUrl}) {
    final map = _map(value);
    if (map == null) {
      return null;
    }
    final platform = _string(map['platform']);
    final arch = _string(map['arch']);
    final sha = _string(map['sha256']);
    final url = _string(map['url']);
    if (platform == null ||
        arch == null ||
        sha == null ||
        shaLower(sha).length != 64 ||
        url == null) {
      return null;
    }
    return MarketArtifact(
      platform: platform,
      arch: arch,
      fileName: _string(map['fileName']) ?? 'artifact.zip',
      sha256: shaLower(sha),
      size: _int(map['size']) ?? 0,
      url: url.startsWith('http') ? url : '$baseUrl$url',
    );
  }
}

final class MarketResolvedPlugin {
  const MarketResolvedPlugin({
    required this.manifest,
    required this.ui,
    required this.uiJson,
    required this.artifact,
    this.signature,
  });

  final PluginManifest manifest;

  /// 声明式 UI 文档；脚本 UI（`uiKind=script`）没有，此时为 null。
  final PluginUiDocument? ui;
  final Map<String, Object?> uiJson;
  final MarketArtifact artifact;
  final String? signature;
}

/// 官方插件市场的客户端：目录、解析、下载、校验并交给本地安装服务。
///
/// 服务端契约见 `server/src/market.ts`；只读接口公开，不需要终端凭据。
final class PluginMarketService {
  PluginMarketService({
    required this.dataDirectory,
    http.Client? client,
    String? baseUrl,
    PluginInstallService? installer,
    PluginHostEligibility? eligibility,
    String? publicKey,
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _baseUrl = baseUrl?.trim(),
       _explicitPublicKey = publicKey?.trim(),
       _eligibility = eligibility,
       _installer =
           installer ?? _createPluginInstallService(dataDirectory, eligibility);

  final Directory dataDirectory;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;
  final String? _baseUrl;
  final String? _explicitPublicKey;
  final PluginInstallService _installer;
  final PluginHostEligibility? _eligibility;
  String? _fetchedPublicKey;

  PluginHostEligibility get hostEligibility =>
      _eligibility ?? PluginHostEligibility.current;

  /// 本机安装器；市场弹窗用它查询磁盘上的历史版本并执行「回退」。
  PluginInstallService get installer => _installer;

  String? _resolvedBase;

  Future<void> close() async {
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<String> baseUrl() async {
    final cached = _resolvedBase;
    if (cached != null) {
      return cached;
    }
    final configured = _baseUrl;
    if (configured != null && configured.isNotEmpty) {
      final normalized = normalizeChatServerUrl(configured);
      if (normalized.isEmpty) {
        throw const PluginMarketException('服务器地址无效');
      }
      _resolvedBase = normalized;
      return normalized;
    }
    ChatCredentials? credentials;
    try {
      credentials = await ChatCredentialsStore(dataDirectory).read();
    } catch (_) {
      credentials = null;
    }
    final saved = credentials?.serverUrl;
    final raw = saved == null || saved.trim().isEmpty
        ? kDefaultChatServerUrl
        : saved;
    final normalized = normalizeChatServerUrl(raw);
    if (normalized.isEmpty) {
      throw const PluginMarketException('未配置云端服务器地址');
    }
    _resolvedBase = normalized;
    return normalized;
  }

  /// 解析验签公钥：显式注入 > 编译期注入 > 服务端下发（必须命中指纹）。
  Future<String?> _publicKeyFor(String base) async {
    final explicit = _explicitPublicKey;
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    if (kPluginMarketPublicKey.isNotEmpty) {
      final check = checkPluginMarketKey(kPluginMarketPublicKey);
      if (!check.ok) {
        throw PluginMarketException(check.message);
      }
      return kPluginMarketPublicKey;
    }
    final cached = _fetchedPublicKey;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    try {
      final decoded = await _getJson(Uri.parse('$base/api/market/public-key'));
      final map = _map(decoded);
      final key = _string(map?['publicKey']);
      if (key == null || key.isEmpty) {
        return null;
      }
      final check = checkPluginMarketKey(key);
      if (!check.ok) {
        throw PluginMarketException(check.message);
      }
      _fetchedPublicKey = key;
      return key;
    } on PluginMarketException {
      rethrow;
    } catch (error) {
      throw PluginMarketException('读取插件市场公钥失败：$error');
    }
  }

  Future<List<MarketPluginSummary>> listPlugins({
    String query = '',
    int limit = 50,
  }) async {
    final base = await baseUrl();
    final trimmed = query.trim();
    final params = <String, String>{'limit': '${limit.clamp(1, 100)}'};
    if (trimmed.isNotEmpty) {
      params['q'] = trimmed;
    }
    final uri = Uri.parse('$base/api/market/plugins')
        .replace(queryParameters: params);
    final decoded = await _getJson(uri);
    final map = _map(decoded);
    final raw = map?['plugins'];
    if (raw is! List) {
      throw const PluginMarketException('插件目录格式不正确');
    }
    return <MarketPluginSummary>[
      for (final item in raw) ?MarketPluginSummary.tryParse(item),
    ];
  }

  /// 拉取撤销列表：默认只取 `since` 之后的新记录。
  ///
  /// 服务端已从 list/resolve 过滤撤销版本；客户端再取一次是为了提示
  /// 「已安装的版本后来被撤销」，而不是只防新安装。
  Future<List<PluginRevocation>> revocations({int since = 0}) async {
    final base = await baseUrl();
    final uri = Uri.parse('$base/api/market/revocations').replace(
      queryParameters: <String, String>{'since': '${since < 0 ? 0 : since}'},
    );
    final decoded = await _getJson(uri);
    final map = _map(decoded);
    final raw = map?['revocations'];
    if (raw is! List) {
      throw const PluginMarketException('撤销列表格式不正确');
    }
    return <PluginRevocation>[
      for (final item in raw) ?PluginRevocation.tryParse(item),
    ];
  }

  Future<MarketResolvedPlugin> resolve(String pluginId) async {
    _ensureHost();
    final platform = _currentPlatform();
    if (platform == null) {
      throw const PluginMarketException('当前平台不支持插件市场（仅 Windows / macOS）');
    }
    final arch = _currentArch();
    final base = await baseUrl();
    final uri =
        Uri.parse(
          '$base/api/market/plugins/${Uri.encodeComponent(pluginId)}/resolve',
        ).replace(
          queryParameters: <String, String>{
            'platform': platform,
            'arch': arch,
            'appApi': '1',
            'uiSchema': '1',
          },
        );
    final decoded = await _getJson(uri);
    final map = _map(decoded);
    if (map == null) {
      throw const PluginMarketException('市场解析结果格式不正确');
    }
    final manifestJson = _map(map['manifest']);
    // 脚本 / 能力插件没有声明式 UI 文档，市场侧会回 `ui: {}` 或干脆不带；
    // 只有声明式界面才要求 market 返回可解析的 ui 对象。
    final rawKind = _string(manifestJson?['kind']);
    final rawRender =
        _string(manifestJson?['render']) ?? _string(manifestJson?['uiKind']);
    final needsUiDocument =
        rawKind != 'capability' &&
        (rawRender == null || rawRender == 'declarative');
    final uiJson =
        _map(map['ui']) ?? (needsUiDocument ? null : const <String, Object?>{});
    if (manifestJson == null || uiJson == null) {
      throw const PluginMarketException('市场返回的 manifest / ui 不完整');
    }
    final artifact = MarketArtifact.tryParse(map['artifact'], baseUrl: base);
    if (artifact == null) {
      throw const PluginMarketException('市场没有当前平台可用的产物');
    }

    final scriptActions = _scriptActionList(manifestJson['actions']);
    final uses = _deriveUses(uiJson, manifestJson['uses'], scriptActions);
    final canonical = <String, Object?>{
      'schemaVersion': 1,
      'apiVersion': _int(manifestJson['hostApiVersion']) ?? 1,
      'id': _string(manifestJson['id']) ?? pluginId,
      'name': _string(manifestJson['name']) ?? pluginId,
      'version':
          _string(manifestJson['version']) ?? _string(map['version']) ?? '',
      'description': _string(manifestJson['description']) ?? '',
      'minAppVersion': _string(manifestJson['minAppVersion']) ?? '1.0.0',
      'compatibility':
          _map(manifestJson['compatibility']) ??
          <String, Object?>{'roles': <Object?>[], 'platforms': <Object?>[]},
      if (needsUiDocument) 'ui': 'ui.json',
      if (manifestJson['cleanup'] != null) 'cleanup': manifestJson['cleanup'],
      'uses': uses,
      if (rawKind != null) 'kind': rawKind,
      if (rawRender != null) 'render': rawRender,
      if (manifestJson['uiKind'] != null) 'uiKind': manifestJson['uiKind'],
      if (manifestJson['icon'] != null) 'icon': manifestJson['icon'],
      if (manifestJson['permissions'] != null)
        'permissions': manifestJson['permissions'],
      if (manifestJson['networkHosts'] != null)
        'networkHosts': manifestJson['networkHosts'],
      if (manifestJson['dashboard'] != null)
        'dashboard': manifestJson['dashboard'],
      if (manifestJson['native'] != null) 'native': manifestJson['native'],
      if (manifestJson['runtime'] != null) 'runtime': manifestJson['runtime'],
      if (scriptActions.isNotEmpty) 'actions': scriptActions,
    };

    final manifestResult = parsePluginManifest(canonical);
    final manifest = manifestResult.value;
    if (manifest == null || manifestResult.hasErrors) {
      throw PluginMarketException(
        '插件 manifest 不兼容：${summarizeIssues(manifestResult.issues)}',
      );
    }
    if (manifest.native != null) {
      final signature = _string(map['signature']);
      if (signature == null || signature.trim().isEmpty) {
        throw const PluginMarketException('原生插件缺少市场签名，已拒绝安装');
      }
      final publicKey = await _publicKeyFor(base);
      if (publicKey == null || publicKey.isEmpty) {
        throw const PluginMarketException('未配置插件市场公钥，无法安装原生插件');
      }
      final check = await verifyPluginManifestSignature(
        manifest: manifestJson,
        signature: signature,
        publicKey: publicKey,
      );
      if (!check.ok) {
        throw PluginMarketException(check.message);
      }
    }
    PluginUiDocument? ui;
    if (manifest.isDeclarativeUi) {
      final uiResult = parsePluginUiDocument(
        uiJson,
        allowedActions: <String>{...uses, ...scriptActions},
      );
      ui = uiResult.value;
      if (ui == null || uiResult.hasErrors) {
        throw PluginMarketException(
          '插件 UI 不兼容：${summarizeIssues(uiResult.issues)}',
        );
      }
    }
    final signature = _string(map['signature']);
    return MarketResolvedPlugin(
      manifest: manifest,
      ui: ui,
      uiJson: uiJson,
      artifact: artifact,
      signature: signature,
    );
  }

  /// 解析 → 下载 → SHA256 校验 → 解压 → 写入 manifest/ui → 本地安装。
  Future<PluginManifest> install(String pluginId) async {
    return installResolved(await resolve(pluginId));
  }

  /// 按已经解析过的市场结果安装；市场弹窗在用户确认权限后走这里，
  /// 避免确认前后重复请求 `/resolve`。
  Future<PluginManifest> installResolved(MarketResolvedPlugin resolved) async {
    _ensureHost();
    final id = resolved.manifest.id;
    final version = resolved.manifest.version.toString();
    // 回退到旧版本后，目标版本目录仍在磁盘上；这里只切 `installed.json`
    // 指针，而不是报「已安装」或重新下载。
    final records = await _installer.listInstalled();
    if (records.containsKey(id)) {
      final versions = await _installer.installedVersions(id);
      if (versions.contains(version)) {
        await _installer.switchVersion(id, version);
        return resolved.manifest;
      }
    }
    final temp = await Directory.systemTemp.createTemp('dobuilder_market_');
    try {
      final zipFile = await _download(resolved.artifact, temp);
      final unpacked = Directory(p.join(temp.path, 'unpacked'));
      await unpacked.create(recursive: true);
      await _extract(zipFile, unpacked);
      await File(p.join(unpacked.path, 'manifest.json'))
          .writeAsString(jsonEncode(_canonicalManifestJson(resolved)));
      if (resolved.manifest.isDeclarativeUi) {
        await File(p.join(unpacked.path, 'ui.json'))
            .writeAsString(jsonEncode(resolved.uiJson));
      }
      // 覆盖安装/升级前先停掉旧 sidecar，避免 Windows 占用旧 exe。
      await NativePluginSupervisor.instance.stopForPlugin(
        id,
        reason: '安装/升级插件',
      );
      final installed = await _installer.installFromDirectory(
        unpacked.path,
        role: _currentRole(),
        platformId: _currentPlatform(),
        allowReservedIds: true,
        requireProvenance: isReservedPluginId(id),
        source: 'market',
        artifactSha256: resolved.artifact.sha256,
      );
      if (installed.id != id) {
        throw PluginMarketException('插件包 id「${installed.id}」与市场声明「$id」不一致');
      }
      return installed;
    } finally {
      try {
        await temp.delete(recursive: true);
      } catch (_) {
        // 临时目录清理失败不影响安装结果。
      }
    }
  }

  /// 落盘用的 manifest：直接用解析结果回写，避免新增字段（dashboard /
  /// networkHosts / icon）在市场安装链路上悄悄丢失。
  Map<String, Object?> _canonicalManifestJson(MarketResolvedPlugin resolved) {
    final json = resolved.manifest.toJson();
    if (resolved.manifest.isDeclarativeUi) {
      json['ui'] = 'ui.json';
    } else {
      json.remove('ui');
    }
    return json;
  }

  Future<Object?> _getJson(Uri uri) async {
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(timeout);
    } on TimeoutException {
      throw const PluginMarketException('连接插件市场超时');
    } catch (error) {
      throw PluginMarketException('无法连接插件市场：$error');
    }
    if (response.statusCode != 200) {
      throw PluginMarketException(_errorMessage(response));
    }
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } catch (error) {
      throw PluginMarketException('插件市场返回的不是 JSON：$error');
    }
  }

  String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      final map = _map(decoded);
      final message = map == null ? null : _string(map['error']);
      if (message != null && message.isNotEmpty) {
        return message;
      }
    } catch (_) {
      // 非 JSON 错误体只保留状态码。
    }
    return '插件市场返回 HTTP ${response.statusCode}';
  }

  Future<File> _download(MarketArtifact artifact, Directory temp) async {
    final http.StreamedResponse response;
    try {
      response = await _client
          .send(http.Request('GET', Uri.parse(artifact.url)))
          .timeout(timeout);
    } on TimeoutException {
      throw const PluginMarketException('下载插件超时');
    } catch (error) {
      throw PluginMarketException('下载插件失败：$error');
    }
    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throw PluginMarketException(
        body.isEmpty ? '下载插件失败：HTTP ${response.statusCode}' : body,
      );
    }
    final headerSha = response.headers['x-plugin-sha256']?.trim().toLowerCase();
    if (headerSha != null &&
        headerSha.isNotEmpty &&
        headerSha != artifact.sha256) {
      throw const PluginMarketException('市场返回的摘要与解析结果不一致');
    }
    final fileName = p.basename(artifact.fileName);
    final file = File(
      p.join(temp.path, fileName.isEmpty ? 'artifact.zip' : fileName),
    );
    final sink = file.openWrite();
    final digestSink = _DigestSink();
    final hasher = sha256.startChunkedConversion(digestSink);
    var written = 0;
    try {
      // `send().timeout()` 只覆盖响应头；body 卡住时也要有超时，否则安装会
      // 一直挂在下载阶段。
      await for (final chunk in response.stream.timeout(timeout)) {
        written += chunk.length;
        if (written > PluginInstallService.maxBytes) {
          throw const PluginMarketException('插件包超过大小上限');
        }
        sink.add(chunk);
        hasher.add(chunk);
      }
      await sink.close();
      hasher.close();
    } on TimeoutException {
      await sink.close();
      throw const PluginMarketException('下载插件超时');
    } catch (error) {
      await sink.close();
      rethrow;
    }
    final digest = digestSink.value?.toString() ?? '';
    if (digest != artifact.sha256) {
      throw const PluginMarketException('插件包 SHA256 校验失败');
    }
    if (artifact.size > 0 && written != artifact.size) {
      throw const PluginMarketException('插件包大小与市场记录不一致');
    }
    return file;
  }

  Future<void> _extract(File zipFile, Directory target) async {
    final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
    var files = 0;
    var bytes = 0;
    for (final entry in archive) {
      if (!entry.isFile) {
        continue;
      }
      var name = entry.name.replaceAll('\\', '/');
      while (name.startsWith('./')) {
        name = name.substring(2);
      }
      final segments = name.split('/');
      if (name.startsWith('/') ||
          segments.contains('..') ||
          segments.contains('.')) {
        throw const PluginMarketException('插件包包含非法路径');
      }
      if (segments.length == 1 &&
          (segments.first == 'manifest.json' || segments.first == 'ui.json')) {
        continue; // 以服务端返回的 manifest/ui 为准。
      }
      files++;
      bytes += entry.size;
      if (files > PluginInstallService.maxFiles ||
          bytes > PluginInstallService.maxBytes * 2) {
        throw const PluginMarketException('插件包解压后超过大小上限');
      }
      final file = File(p.joinAll(<String>[target.path, ...segments]));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.content as List<int>);
    }
  }

  List<String> _deriveUses(
    Map<String, Object?> ui,
    Object? rawUses,
    List<String> scriptActions,
  ) {
    final scriptSet = scriptActions.toSet();
    final result = <String>{};
    if (rawUses is List) {
      for (final value in rawUses) {
        if (value is String && isValidActionId(value.trim())) {
          result.add(value.trim());
        }
      }
    }
    void visit(Object? value) {
      if (value is Map) {
        final action = value['action'];
        if (action is String &&
            isValidActionId(action.trim()) &&
            !scriptSet.contains(action.trim())) {
          result.add(action.trim());
        }
        for (final item in value.values) {
          visit(item);
        }
      } else if (value is List) {
        for (final item in value) {
          visit(item);
        }
      }
    }

    visit(ui);
    return result.toList(growable: false)..sort();
  }

  List<String> _scriptActionList(Object? raw) {
    if (raw is! List) {
      return const <String>[];
    }
    final result = <String>[];
    for (final value in raw) {
      if (value is String && isValidScriptActionId(value.trim())) {
        result.add(value.trim());
      }
    }
    return result;
  }

  void _ensureHost() {
    final eligibility = hostEligibility;
    if (!eligibility.allowed) {
      throw PluginMarketException(eligibility.message);
    }
  }

  PluginRole _currentRole() {
    return switch (currentTerminalRole()) {
      TerminalRole.primary => PluginRole.primary,
      TerminalRole.satellite => PluginRole.satellite,
    };
  }

  String? _currentPlatform() {
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    return null;
  }

  String _currentArch() {
    if (Platform.isMacOS) {
      return Abi.current() == Abi.macosArm64 ? 'arm64' : 'x64';
    }
    return 'x64';
  }
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

Map<String, Object?>? _map(Object? value) {
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}

Set<String> _platformSet(Object? value) {
  if (value is! List) {
    return const <String>{};
  }
  final result = <String>{};
  for (final item in value) {
    if (item is String) {
      final id = item.trim().toLowerCase();
      if (id.isNotEmpty) {
        result.add(id);
      }
    }
  }
  return result;
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) {
  if (value is num && value.isFinite) {
    return value.toInt();
  }
  return null;
}

String shaLower(String value) => value.trim().toLowerCase();
