import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../data/app_config.dart';
import '../../models/git_provider.dart';
import '../chat/chat_server_url.dart';

/// Git 服务商目录：内置兜底规则，登录 / 配对后从服务端拉取管理台配置并缓存。
///
/// - 服务端 `GET /api/git-providers` 返回全部条目（含 `enabled=false` 与顺序）；
/// - 未配对、网络失败或旧服务端没有该接口时，回退缓存与内置规则。
class GitProviderCatalog extends ChangeNotifier {
  GitProviderCatalog({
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

  static final GitProviderCatalog instance = GitProviderCatalog();

  static const String _tag = 'GitProviders';

  final http.Client _client;
  final Duration timeout;
  final Future<Directory> Function() _dataDirectoryResolver;
  final Future<String> Function(Directory) _serverUrlResolver;

  List<GitProvider> _providers = kGitProviders;
  bool _loaded = false;
  bool _cacheChecked = false;
  Future<void>? _inFlight;

  /// 当前服务商目录（按管理端配置顺序，含兜底条目）。
  List<GitProvider> get providers => _providers;

  /// 首次使用时加载缓存并拉取服务端目录；已加载过则直接返回。
  Future<void> ensureLoaded() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _inFlight ??= _load().whenComplete(() => _inFlight = null);
  }

  /// 强制重新拉取服务端目录，拿到管理端最新配置。
  Future<void> refresh() {
    return _inFlight ??= _load(force: true)
        .whenComplete(() => _inFlight = null);
  }

  /// 按远程地址解析服务商标识；没有远程地址时返回 null。
  GitProvider? resolve(String remoteUrl) =>
      resolveGitProviderForRemote(_providers, remoteUrl);

  Future<void> _load({bool force = false}) async {
    Directory? directory;
    try {
      directory = await _dataDirectoryResolver();
    } catch (error) {
      AppLogger.instance.debug(_tag, '解析数据目录失败，跳过 Git 服务商目录加载：$error');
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
            Uri.parse('$base/api/git-providers'),
            headers: const <String, String>{
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
            },
          )
          .timeout(timeout);
      if (response.statusCode != 200) {
        AppLogger.instance.debug(
          _tag,
          '读取 Git 服务商目录失败（HTTP ${response.statusCode}），使用本地规则',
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
      if (entries.isEmpty) {
        return;
      }
      _applyProviders(entries);
      await _writeCache(directory, entries);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '读取 Git 服务商目录超时，使用本地规则');
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取 Git 服务商目录失败，使用本地规则：$error');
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
      final entries = parseRemoteProviders(rawList);
      if (entries.isNotEmpty) {
        _applyProviders(entries);
      }
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取 Git 服务商缓存失败，使用内置规则：$error');
    }
  }

  Future<void> _writeCache(
    Directory directory,
    List<GitProvider> entries,
  ) async {
    try {
      final payload = <String, Object?>{
        'providers': <Object?>[
          for (final entry in entries)
            <String, Object?>{
              'id': entry.id,
              'label': entry.label,
              'hosts': entry.hosts,
              'enabled': entry.enabled,
              'sortOrder': entry.sortOrder,
            },
        ],
      };
      await writeStringAtomically(_cacheFile(directory), jsonEncode(payload));
    } catch (error) {
      AppLogger.instance.debug(_tag, '写入 Git 服务商缓存失败：$error');
    }
  }

  File _cacheFile(Directory directory) =>
      File(p.join(directory.path, 'git', 'providers.json'));

  void _applyProviders(List<GitProvider> entries) {
    _providers = List<GitProvider>.unmodifiable(entries);
    notifyListeners();
  }

  /// 解析服务端 / 缓存里的条目数组；忽略非法条目。
  static List<GitProvider> parseRemoteProviders(Object? rawList) {
    if (rawList is! List) {
      return const <GitProvider>[];
    }
    final result = <GitProvider>[];
    final seenIds = <String>{};
    for (var index = 0; index < rawList.length; index++) {
      final item = rawList[index];
      if (item is! Map) {
        continue;
      }
      final map = item.map((key, value) => MapEntry('$key', value));
      final id = map['id'] is String ? (map['id'] as String).trim() : '';
      final label = map['label'] is String
          ? (map['label'] as String).trim()
          : '';
      if (id.isEmpty || label.isEmpty || seenIds.contains(id)) {
        continue;
      }
      seenIds.add(id);
      final hosts = <String>[];
      final seenHosts = <String>{};
      final rawHosts = map['hosts'];
      if (rawHosts is List) {
        for (final hostRaw in rawHosts) {
          if (hostRaw is! String) {
            continue;
          }
          final host = hostRaw.trim().toLowerCase();
          if (host.isEmpty || seenHosts.contains(host)) {
            continue;
          }
          seenHosts.add(host);
          hosts.add(host);
        }
      }
      final enabled = map['enabled'] == true || map['enabled'] == 1;
      final rawOrder = map['sortOrder'];
      final sortOrder = rawOrder is num ? rawOrder.toInt() : index;
      result.add(
        GitProvider(
          id: id,
          label: label,
          hosts: id == 'other' ? const <String>[] : hosts,
          enabled: enabled,
          sortOrder: sortOrder,
        ),
      );
    }
    return result;
  }
}
