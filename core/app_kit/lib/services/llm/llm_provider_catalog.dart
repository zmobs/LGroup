import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../data/app_config.dart';
import '../../models/llm_provider.dart';
import '../chat/chat_server_url.dart';

/// 服务商目录：默认内置名单，登录/配对后从服务端拉取管理台维护的目录并缓存。
///
/// - 服务端 `GET /api/llm-providers` 返回全部条目（含 `enabled=false` 与顺序）；
/// - 下拉只展示启用条目，但 [find] / [resolve] 仍能解析已隐藏的服务商，
///   保证历史代理源编辑时不会突然变成「自定义」；
/// - 未配对、网络失败或旧服务端没有该接口时，回退缓存与内置名单。
class LlmProviderCatalog extends ChangeNotifier {
  LlmProviderCatalog({
    http.Client? client,
    this.timeout = const Duration(seconds: 8),
    Future<Directory> Function()? dataDirectoryResolver,
    Future<String> Function(Directory)? serverUrlResolver,
  }) : _client = client ?? http.Client(),
       _dataDirectoryResolver =
           dataDirectoryResolver ??
           (() => AppConfig.instance.resolveDataDirectory()),
       _serverUrlResolver =
           serverUrlResolver ??
           ((directory) => resolveChatServerUrl(dataDirectory: directory));

  static final LlmProviderCatalog instance = LlmProviderCatalog();

  static const String _tag = 'LlmProviders';

  final http.Client _client;
  final Duration timeout;
  final Future<Directory> Function() _dataDirectoryResolver;
  final Future<String> Function(Directory) _serverUrlResolver;

  List<LlmProvider> _providers = kLlmProviders;
  bool _loaded = false;
  bool _cacheChecked = false;
  Future<void>? _inFlight;

  /// 全部服务商（含已隐藏，末尾固定为「自定义 OpenAI 兼容」）。
  List<LlmProvider> get providers => _providers;

  /// 供应商下拉可选项：启用的预设 + 末尾自定义；[includeId] 对应条目即使被隐藏也会保留。
  List<LlmProvider> selectableProviders({String? includeId}) {
    final result = <LlmProvider>[];
    for (final provider in _providers) {
      if (provider.custom) {
        continue;
      }
      if (provider.enabled || provider.id == includeId) {
        result.add(provider);
      }
    }
    result.add(kCustomLlmProvider);
    return result;
  }

  LlmProvider? find(String id) => findLlmProviderIn(_providers, id);

  LlmProvider resolve({required String providerId, required String baseUrl}) {
    return resolveLlmProviderIn(
      _providers,
      providerId: providerId,
      baseUrl: baseUrl,
    );
  }

  /// 首次使用时加载缓存并拉取服务端目录；已加载过则直接返回。
  Future<void> ensureLoaded() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _inFlight ??= _load().whenComplete(() => _inFlight = null);
  }

  /// 强制重新拉取服务端目录（打开智能代理页时刷新，拿到管理端最新配置）。
  Future<void> refresh() {
    return _inFlight ??= _load(force: true)
        .whenComplete(() => _inFlight = null);
  }

  Future<void> _load({bool force = false}) async {
    Directory? directory;
    try {
      directory = await _dataDirectoryResolver();
    } catch (error) {
      AppLogger.instance.debug(_tag, '解析数据目录失败，跳过服务商目录加载：$error');
    }
    if (!force && !_cacheChecked && directory != null) {
      await _loadCache(directory);
    }
    _cacheChecked = true;
    if (directory == null) {
      _loaded = true;
      return;
    }
    String base = '';
    try {
      base = (await _serverUrlResolver(directory)).trim();
    } catch (error) {
      AppLogger.instance.debug(_tag, '解析服务器地址失败：$error');
    }
    if (base.isEmpty) {
      _loaded = true;
      return;
    }
    try {
      final response = await _client
          .get(
            Uri.parse('$base/api/llm-providers'),
            headers: const <String, String>{
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
            },
          )
          .timeout(timeout);
      if (response.statusCode != 200) {
        AppLogger.instance.debug(
          _tag,
          '读取服务商目录失败（HTTP ${response.statusCode}），使用本地名单',
        );
        return;
      }
      final decoded = jsonDecode(
        utf8.decode(response.bodyBytes, allowMalformed: true),
      );
      if (decoded is! Map) {
        return;
      }
      final rawList = decoded['providers'];
      if (rawList is! List) {
        return;
      }
      final entries = parseRemoteProviders(rawList);
      _applyProviders(entries);
      await _writeCache(directory, entries);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '读取服务商目录超时，使用本地名单');
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取服务商目录失败，使用本地名单：$error');
    } finally {
      _loaded = true;
    }
  }

  Future<void> _loadCache(Directory directory) async {
    try {
      final file = _cacheFile(directory);
      if (!await file.exists()) {
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return;
      }
      final rawList = decoded['providers'];
      if (rawList is! List) {
        return;
      }
      _applyProviders(parseRemoteProviders(rawList));
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取服务商缓存失败，使用内置名单：$error');
    }
  }

  Future<void> _writeCache(
    Directory directory,
    List<LlmProvider> entries,
  ) async {
    try {
      final payload = <String, Object?>{
        'providers': <Object?>[
          for (final entry in entries)
            <String, Object?>{
              'id': entry.id,
              'label': entry.label,
              'baseUrl': entry.baseUrl,
              'models': <String>[for (final model in entry.models) model.id],
              'enabled': entry.enabled,
            },
        ],
      };
      await writeStringAtomically(_cacheFile(directory), jsonEncode(payload));
    } catch (error) {
      AppLogger.instance.debug(_tag, '写入服务商缓存失败：$error');
    }
  }

  File _cacheFile(Directory directory) =>
      File(p.join(directory.path, 'llm', 'providers.json'));

  void _applyProviders(List<LlmProvider> entries) {
    final next = <LlmProvider>[
      for (final entry in entries)
        if (!entry.custom) entry,
      kCustomLlmProvider,
    ];
    _providers = List<LlmProvider>.unmodifiable(next);
    notifyListeners();
  }

  /// 解析服务端 / 缓存里的条目数组；忽略非法条目与保留的 custom。
  static List<LlmProvider> parseRemoteProviders(Object? rawList) {
    if (rawList is! List) {
      return const <LlmProvider>[];
    }
    final result = <LlmProvider>[];
    for (final item in rawList) {
      if (item is! Map) {
        continue;
      }
      final map = item.map((key, value) => MapEntry('$key', value));
      final id = map['id'] is String ? (map['id'] as String).trim() : '';
      final label = map['label'] is String
          ? (map['label'] as String).trim()
          : '';
      final baseUrl = map['baseUrl'] is String
          ? (map['baseUrl'] as String).trim()
          : '';
      if (id.isEmpty || label.isEmpty || baseUrl.isEmpty) {
        continue;
      }
      if (id.toLowerCase() == 'custom') {
        continue;
      }
      final models = <LlmProviderModel>[];
      final seen = <String>{};
      final rawModels = map['models'];
      if (rawModels is List) {
        for (final modelRaw in rawModels) {
          if (modelRaw is! String) {
            continue;
          }
          final model = modelRaw.trim();
          if (model.isEmpty || seen.contains(model)) {
            continue;
          }
          seen.add(model);
          models.add(LlmProviderModel(model));
        }
      }
      final enabled = map['enabled'] == true || map['enabled'] == 1;
      result.add(
        LlmProvider(
          id: id,
          label: label,
          baseUrl: baseUrl,
          models: models,
          enabled: enabled,
        ),
      );
    }
    return result;
  }
}
