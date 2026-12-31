import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/atomic_file.dart';
import '../core/app_logger.dart';
import '../core/secret_protector.dart';
import '../core/vault_key_guard.dart';
import '../models/llm_agent.dart';
import '../models/llm_config.dart';
import '../models/llm_source.dart';

/// 配置文件无法读取或解析时抛出，调用方可以据此避免覆盖原文件。
class AppConfigException implements Exception {
  const AppConfigException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? message : '$message（${cause.runtimeType}: $cause）';
}

class AppConfig {
  AppConfig({Directory? rootDirectory})
    : rootDirectory = rootDirectory ?? _defaultRootDirectory();

  static const String appFolderName = 'DoBuilder';
  static const String configFileName = 'config.json';

  /// 进程内共享的配置实例，默认读写 `%APPDATA%/DoBuilder/config.json`。
  ///
  /// 可赋值只为一件事：widget 测试把配置指向临时目录，避免读到开发机上的真实
  /// 配置（例如已经配好的云端地址会让聊天页在测试里去申领终端）。
  static AppConfig instance = AppConfig();

  final Directory rootDirectory;

  Future<void> _writeQueue = Future<void>.value();
  Object? _lastReadError;

  /// 顶部状态灯与设置页用：每个内置 agent 的配置快照。
  final ValueNotifier<Map<LlmAgentId, LlmConfig?>> _llmAgentConfigs =
      ValueNotifier<Map<LlmAgentId, LlmConfig?>>(
        const <LlmAgentId, LlmConfig?>{},
      );

  /// 供顶部状态灯与设置页监听的大模型配置流。空 Map 表示尚未读取过配置。
  ValueListenable<Map<LlmAgentId, LlmConfig?>> get llmAgentConfigs =>
      _llmAgentConfigs;

  /// 智能代理页用：代理源快照（`llm.sources.<id>`），键是源 id。
  final ValueNotifier<Map<String, LlmSource>> _llmSources =
      ValueNotifier<Map<String, LlmSource>>(const <String, LlmSource>{});

  ValueListenable<Map<String, LlmSource>> get llmSources => _llmSources;

  /// 槽位（内置 agent）绑定的源 id 快照（`llm.slots.<agentKey>`）。
  final ValueNotifier<Map<LlmAgentId, String>> _llmSlotBindings =
      ValueNotifier<Map<LlmAgentId, String>>(const <LlmAgentId, String>{});

  ValueListenable<Map<LlmAgentId, String>> get llmSlotBindings =>
      _llmSlotBindings;

  /// 最近一次读取配置是否失败。配置损坏时读取接口会返回默认值，
  /// 但写入会抛错，避免把损坏的文件覆盖成空配置。
  bool get lastReadFailed => _lastReadError != null;

  Object? get lastReadError => _lastReadError;

  Directory get defaultDataDirectory =>
      Directory(p.join(rootDirectory.path, 'data'));

  /// 工程代码的默认根目录，与数据目录分开。
  ///
  /// 工程目录不参与备份、不随数据目录切换：数据目录会被整包加密上传，
  /// 把 Git 仓库放进去既浪费带宽，放进同步盘还容易损坏仓库。
  Directory get defaultWorkspaceDirectory {
    final home =
        Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.current.path;
    return Directory(p.join(home, appFolderName, 'projects'));
  }

  File get configFile => File(p.join(rootDirectory.path, configFileName));

  static Directory _defaultRootDirectory() {
    // macOS 遵循系统约定，放在用户的 Application Support 下。
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.trim().isNotEmpty) {
        return Directory(
          p.join(home, 'Library', 'Application Support', appFolderName),
        );
      }
    }
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.trim().isNotEmpty) {
      return Directory(p.join(appData, appFolderName));
    }
    final home =
        Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory(p.join(home, '.do_builder'));
    }
    return Directory(p.join(Directory.current.path, appFolderName));
  }

  Future<String?> readDataDirectory() async {
    final config = await _readConfigMap();
    final value = config['dataDirectory'];
    if (value is! String || value.trim().isEmpty) {
      return null;
    }
    return p.normalize(p.absolute(value));
  }

  /// 解析当前生效的数据目录：优先配置里自定义的路径，否则用默认目录。
  Future<Directory> resolveDataDirectory() async {
    final configured = await readDataDirectory();
    if (configured == null || configured.isEmpty) {
      return defaultDataDirectory;
    }
    return Directory(configured);
  }

  Future<void> writeDataDirectory(String path) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['dataDirectory'] = p.normalize(p.absolute(path));
      await _writeConfigMap(config);
    });
  }

  /// 主终端 Hub 特性开关（`hub.enabled`）：开启后主终端 Hub 是唯一权威，
  /// 不再回退云端 Room。**缺省开启**（未显式写入或配置不可读时按开启处理）；
  /// 显式写入 `false` 保留为兼容回退旧云端 Room 模式的开关。
  Future<bool> readHubEnabled() async {
    final config = await _readConfigMap();
    if (lastReadFailed) {
      AppLogger.instance.warn(
        'Hub',
        '读取 hub.enabled 失败，按默认开启 Hub 模式处理',
        error: _lastReadError,
      );
      return true;
    }
    final hub = config['hub'];
    if (hub == null) {
      return true;
    }
    if (hub is! Map) {
      AppLogger.instance.warn('Hub', '配置项 hub 类型异常，按默认开启 Hub 模式处理');
      return true;
    }
    final enabled = hub['enabled'];
    if (enabled == null) {
      return true;
    }
    if (enabled is! bool) {
      AppLogger.instance.warn('Hub', '配置项 hub.enabled 类型异常，按默认开启 Hub 模式处理');
      return true;
    }
    return enabled;
  }

  /// 首次启动迁移：旧配置没有显式写 `hub.enabled` 时写入 `true`，
  /// 保留 `hub` 下其他字段；已有显式值（包括 `false`）原样保留。
  /// 返回是否真的写了盘；配置损坏时抛出 [AppConfigException] 由调用方记日志。
  Future<bool> ensureHubEnabledMigrated() {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final raw = config['hub'];
      if (raw is Map) {
        final hub = Map<String, dynamic>.from(raw);
        if (hub['enabled'] is bool) {
          return false;
        }
        hub['enabled'] = true;
        config['hub'] = hub;
      } else {
        config['hub'] = <String, dynamic>{'enabled': true};
      }
      await _writeConfigMap(config);
      return true;
    });
  }

  /// 写入 `hub.enabled`，保留 `hub` 下其他字段。
  Future<void> writeHubEnabled(bool enabled) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final raw = config['hub'];
      final hub = raw is Map
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{};
      hub['enabled'] = enabled;
      config['hub'] = hub;
      await _writeConfigMap(config);
    });
  }

  /// 工程代码根目录；未配置时返回 null，由调用方回退到默认目录。
  Future<String?> readWorkspaceDirectory() async {
    final config = await _readConfigMap();
    final value = config['workspaceDirectory'];
    if (value is! String || value.trim().isEmpty) {
      return null;
    }
    return p.normalize(p.absolute(value));
  }

  Future<void> writeWorkspaceDirectory(String path) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['workspaceDirectory'] = p.normalize(p.absolute(path));
      await _writeConfigMap(config);
    });
  }

  /// 「文件浏览」分区上次打开的文件夹；未配置时返回 null。
  Future<String?> readFilesPageDirectory() async {
    final config = await _readConfigMap();
    final value = config['filesDirectory'];
    if (value is! String || value.trim().isEmpty) {
      return null;
    }
    return p.normalize(p.absolute(value));
  }

  Future<void> writeFilesPageDirectory(String path) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['filesDirectory'] = p.normalize(p.absolute(path));
      await _writeConfigMap(config);
    });
  }

  /// 资料库上次使用的展示方式：`grid` / `list`；缺省网格。
  Future<String> readLibraryViewMode() async {
    final config = await _readConfigMap();
    final value = config['libraryViewMode'];
    return value == 'list' ? 'list' : 'grid';
  }

  Future<void> writeLibraryViewMode(String mode) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['libraryViewMode'] = mode == 'list' ? 'list' : 'grid';
      await _writeConfigMap(config);
    });
  }

  Future<List<String>> readTraceDataDirectories(String appId) async {
    final config = await _readConfigMap();
    final value = config['traceDataDirectories'];
    if (value is! Map) {
      return const [];
    }
    final list = value[appId];
    if (list is! List) {
      return const [];
    }
    final paths = <String>[];
    for (final item in list) {
      if (item is! String || item.trim().isEmpty) {
        continue;
      }
      final normalized = p.normalize(p.absolute(item));
      if (!paths.contains(normalized)) {
        paths.add(normalized);
      }
    }
    return paths;
  }

  Future<void> writeTraceDataDirectories(String appId, List<String> paths) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final raw = config['traceDataDirectories'];
      final grouped = raw is Map
          ? raw.map((key, value) => MapEntry('$key', value))
          : <String, dynamic>{};
      final normalized = <String>[];
      for (final path in paths) {
        if (path.trim().isEmpty) {
          continue;
        }
        final value = p.normalize(p.absolute(path));
        if (!normalized.contains(value)) {
          normalized.add(value);
        }
      }
      grouped[appId] = normalized;
      config['traceDataDirectories'] = grouped;
      await _writeConfigMap(config);
    });
  }

  Future<String?> readTraceReinstallCommand(String appId) async {
    final config = await _readConfigMap();
    final value = config['traceReinstallCommands'];
    if (value is! Map) {
      return null;
    }
    final command = value[appId];
    if (command is! String || command.trim().isEmpty) {
      return null;
    }
    return command.trim();
  }

  Future<void> writeTraceReinstallCommand(String appId, String command) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final raw = config['traceReinstallCommands'];
      final grouped = raw is Map
          ? raw.map((key, value) => MapEntry('$key', value))
          : <String, dynamic>{};
      final trimmed = command.trim();
      if (trimmed.isEmpty) {
        grouped.remove(appId);
      } else {
        grouped[appId] = trimmed;
      }
      config['traceReinstallCommands'] = grouped;
      await _writeConfigMap(config);
    });
  }

  Future<String?> readThemeMode() async {
    final config = await _readConfigMap();
    final value = config['themeMode'];
    return value is String ? value : null;
  }

  Future<void> writeThemeMode(String mode) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['themeMode'] = mode;
      await _writeConfigMap(config);
    });
  }

  /// 编辑器默认正文字号，未保存时返回 null，由调用方决定默认值。
  Future<double?> readEditorFontSize() async {
    final config = await _readConfigMap();
    final value = config['editorFontSize'];
    return value is num ? value.toDouble() : null;
  }

  Future<void> writeEditorFontSize(double size) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['editorFontSize'] = size;
      await _writeConfigMap(config);
    });
  }

  /// 编辑器是否默认显示行号，默认开启。
  Future<bool> readShowLineNumbers() async {
    final config = await _readConfigMap();
    final value = config['showLineNumbers'];
    return value is bool ? value : true;
  }

  Future<void> writeShowLineNumbers(bool show) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['showLineNumbers'] = show;
      await _writeConfigMap(config);
    });
  }

  /// 是否把本程序注册成文本文件的打开方式，默认开启。
  Future<bool> readFileAssociationEnabled() async {
    final config = await _readConfigMap();
    final value = config['fileAssociationEnabled'];
    return value is bool ? value : true;
  }

  Future<void> writeFileAssociationEnabled(bool enabled) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['fileAssociationEnabled'] = enabled;
      await _writeConfigMap(config);
    });
  }

  /// 用户确认过"默认以文本打开"的扩展名，含前导点且为小写。
  Future<List<String>> readTextFileExtensions() async {
    final config = await _readConfigMap();
    final value = config['textFileExtensions'];
    if (value is! List) {
      return const [];
    }
    final extensions = <String>[];
    for (final item in value) {
      if (item is String &&
          item.trim().isNotEmpty &&
          !extensions.contains(item)) {
        extensions.add(item);
      }
    }
    return extensions;
  }

  Future<void> writeTextFileExtensions(List<String> extensions) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['textFileExtensions'] = extensions;
      await _writeConfigMap(config);
    });
  }

  /// 读取一个字符串列表配置项；缺失或类型不符时返回空列表。
  ///
  /// 文件浏览能力（文本 / 图片 / 音频）的自定义与禁用后缀都走这里，
  /// 避免为每一种能力再加一对专用方法。
  Future<List<String>> readStringListSetting(String key) async {
    final config = await _readConfigMap();
    final value = config[key];
    if (value is! List) {
      return const [];
    }
    final items = <String>[];
    for (final item in value) {
      if (item is String && item.trim().isNotEmpty && !items.contains(item)) {
        items.add(item);
      }
    }
    return items;
  }

  Future<void> writeStringListSetting(String key, List<String> values) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config[key] = values;
      await _writeConfigMap(config);
    });
  }

  /// 返回 null 表示尚未保存过快捷入口，调用方可以据此写入默认值。
  Future<List<Map<String, dynamic>>?> readQuickTools() async {
    final config = await _readConfigMap();
    final value = config['quickTools'];
    if (value is! List) {
      return null;
    }
    final tools = <Map<String, dynamic>>[];
    for (final item in value) {
      if (item is Map) {
        tools.add(Map<String, dynamic>.from(item));
      }
    }
    return tools;
  }

  Future<void> writeQuickTools(List<Map<String, dynamic>> tools) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['quickTools'] = tools;
      await _writeConfigMap(config);
    });
  }

  /// 用户启用/关闭过的内置快捷入口 id；null 表示从未配置过，按默认启用态处理。
  Future<Set<String>?> readQuickToolEnabledIds() async {
    final config = await _readConfigMap();
    final value = config['quickToolEnabledIds'];
    if (value is! List) {
      return null;
    }
    return <String>{
      for (final item in value)
        if (item is String && item.trim().isNotEmpty) item,
    };
  }

  Future<void> writeQuickToolEnabledIds(Set<String> ids) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['quickToolEnabledIds'] = ids.toList()..sort();
      await _writeConfigMap(config);
    });
  }

  /// JS 控制台的历史命令，最新的在末尾。
  Future<List<String>> readConsoleHistory() async {
    final config = await _readConfigMap();
    final value = config['consoleHistory'];
    if (value is! List) {
      return const [];
    }
    return [
      for (final item in value)
        if (item is String && item.isNotEmpty) item,
    ];
  }

  Future<void> writeConsoleHistory(List<String> history) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['consoleHistory'] = history;
      await _writeConfigMap(config);
    });
  }

  /// 读出一个内置 agent 的配置；未单独填写时继承旧的单份 `llm` 配置。
  Future<LlmConfig?> readLlmAgentConfig(LlmAgentId agent) async {
    final configs = await readLlmAgentConfigs();
    return configs[agent];
  }

  /// 读出全部内置 agent 的配置（一次读取，供状态灯与消费方）。
  ///
  /// 槽位显式绑定了代理源时以源为准；未绑定的槽位回退到各自的 agent 配置，
  /// 更旧的账号则继承旧的单份 `llm` 配置。同时刷新代理源与槽位绑定快照。
  Future<Map<LlmAgentId, LlmConfig?>> readLlmAgentConfigs() async {
    final config = await _readConfigMap();
    final llm = _llmMap(config);
    final sources = _sourcesMap(llm);
    final slots = _slotMap(llm);
    final result = <LlmAgentId, LlmConfig?>{};
    for (final agent in LlmAgentId.values) {
      final boundId = slots[agent.storageKey];
      if (boundId != null && sources.containsKey(boundId)) {
        result[agent] = _decodeSource(boundId, sources[boundId]!).toLlmConfig();
        continue;
      }
      final raw = _agentMap(llm, agent);
      if (raw != null && raw.isNotEmpty) {
        result[agent] = _decodeLlm(raw);
      } else if (llm != null && _hasLlmValues(llm)) {
        // 旧配置只有一份：两个 agent 都先继承它，迁移时再各自落盘。
        result[agent] = _decodeLlm(llm);
      } else {
        result[agent] = null;
      }
    }
    _llmAgentConfigs.value = Map<LlmAgentId, LlmConfig?>.unmodifiable(result);
    _llmSources.value = Map<String, LlmSource>.unmodifiable({
      for (final entry in sources.entries)
        entry.key: _decodeSource(entry.key, entry.value),
    });
    _llmSlotBindings.value = Map<LlmAgentId, String>.unmodifiable({
      for (final entry in slots.entries)
        if (LlmAgentId.fromStorageKey(entry.key) != null)
          LlmAgentId.fromStorageKey(entry.key)!: entry.value,
    });
    return result;
  }

  /// 写入一个 agent 的配置；另一个 agent 的配置保持不变。
  Future<void> writeLlmAgentConfig(LlmAgentId agent, LlmConfig config) {
    return _enqueueWrite(() async {
      final values = await _readConfigMap(strict: true);
      final llm = _llmMap(values) ?? <String, dynamic>{};
      final agents = <String, dynamic>{};
      final rawAgents = llm['agents'];
      if (rawAgents is Map) {
        for (final entry in rawAgents.entries) {
          agents['${entry.key}'] = entry.value;
        }
      }
      agents[agent.storageKey] = config.toJson();
      llm['agents'] = agents;
      values['llm'] = llm;
      await _writeConfigMap(values);
      final current = Map<LlmAgentId, LlmConfig?>.from(_llmAgentConfigs.value);
      current[agent] = config;
      _llmAgentConfigs.value = Map<LlmAgentId, LlmConfig?>.unmodifiable(
        current,
      );
    });
  }

  // ------------------------------------------------------------ 智能代理源

  /// 读出全部代理源（id → 源）与槽位绑定，并刷新两个快照。
  Future<Map<String, LlmSource>> readLlmSources() async {
    final config = await _readConfigMap();
    final llm = _llmMap(config);
    final sources = _sourcesMap(llm);
    _llmSources.value = Map<String, LlmSource>.unmodifiable({
      for (final entry in sources.entries)
        entry.key: _decodeSource(entry.key, entry.value),
    });
    final slots = _slotMap(llm);
    _llmSlotBindings.value = Map<LlmAgentId, String>.unmodifiable({
      for (final entry in slots.entries)
        if (LlmAgentId.fromStorageKey(entry.key) != null)
          LlmAgentId.fromStorageKey(entry.key)!: entry.value,
    });
    return _llmSources.value;
  }

  /// 新增或更新一个代理源；明文 Key 落盘前由保险箱加密（未解锁则拒绝）。
  Future<void> writeLlmSource(LlmSource source) {
    return _enqueueWrite(() async {
      final values = await _readConfigMap(strict: true);
      final llm = _llmMap(values) ?? <String, dynamic>{};
      final rawSources = llm['sources'];
      final sources = <String, dynamic>{};
      if (rawSources is Map) {
        for (final entry in rawSources.entries) {
          sources['${entry.key}'] = entry.value;
        }
      }
      sources[source.id] = source.toJson();
      llm['sources'] = sources;
      values['llm'] = llm;
      await _writeConfigMap(values);
      // 一次读盘同步刷新源 / 绑定 / 状态灯三个快照。
      await readLlmAgentConfigs();
    });
  }

  /// 删除一个代理源；指向它的槽位绑定一并解除。返回被解除绑定的槽位。
  Future<List<LlmAgentId>> deleteLlmSource(String id) {
    return _enqueueWrite(() async {
      final values = await _readConfigMap(strict: true);
      final llm = _llmMap(values) ?? <String, dynamic>{};
      final rawSources = llm['sources'];
      if (rawSources is Map) {
        final sources = Map<String, dynamic>.from(rawSources);
        sources.remove(id);
        if (sources.isEmpty) {
          llm.remove('sources');
        } else {
          llm['sources'] = sources;
        }
      }
      final detached = <LlmAgentId>[];
      final rawSlots = llm['slots'];
      if (rawSlots is Map) {
        final slots = Map<String, dynamic>.from(rawSlots);
        for (final entry in slots.entries.toList(growable: false)) {
          if (entry.value == id) {
            slots.remove(entry.key);
            final agent = LlmAgentId.fromStorageKey(entry.key);
            if (agent != null) {
              detached.add(agent);
            }
          }
        }
        if (slots.isEmpty) {
          llm.remove('slots');
        } else {
          llm['slots'] = slots;
        }
      }
      values['llm'] = llm;
      await _writeConfigMap(values);
      await readLlmAgentConfigs();
      return detached;
    });
  }

  /// 把槽位绑定到代理源；[sourceId] 为 null / 空串表示解除绑定。
  Future<void> bindLlmSlot(LlmAgentId agent, String? sourceId) {
    return _enqueueWrite(() async {
      final values = await _readConfigMap(strict: true);
      final llm = _llmMap(values) ?? <String, dynamic>{};
      final rawSlots = llm['slots'];
      final slots = <String, dynamic>{};
      if (rawSlots is Map) {
        for (final entry in rawSlots.entries) {
          slots['${entry.key}'] = entry.value;
        }
      }
      final id = sourceId?.trim() ?? '';
      if (id.isEmpty) {
        slots.remove(agent.storageKey);
      } else {
        slots[agent.storageKey] = id;
      }
      if (slots.isEmpty) {
        llm.remove('slots');
      } else {
        llm['slots'] = slots;
      }
      values['llm'] = llm;
      await _writeConfigMap(values);
      await readLlmAgentConfigs();
    });
  }

  /// 把旧的单份 `llm` 配置一次性复制到两个内置 agent。
  ///
  /// 复制的是磁盘上的原值：Key 密文与 `keySalt` 一起搬，所以保险箱锁着也能迁移，
  /// 不需要先解锁。返回是否真的写了盘。
  Future<bool> ensureLlmAgentsMigrated() async {
    final config = await _readConfigMap();
    final llm = _llmMap(config);
    if (llm == null ||
        _agentMap(llm, LlmAgentId.chat) != null ||
        _agentMap(llm, LlmAgentId.review) != null ||
        !_hasLlmValues(llm)) {
      await readLlmAgentConfigs();
      return false;
    }
    final snapshot = <String, dynamic>{
      'providerId': '${llm['providerId'] ?? ''}',
      'baseUrl': '${llm['baseUrl'] ?? ''}',
      'model': '${llm['model'] ?? ''}',
      if (llm['apiKey'] is String) 'apiKey': llm['apiKey'],
      if (llm['keySalt'] is String) 'keySalt': llm['keySalt'],
    };
    final migrated = await _enqueueWrite(() async {
      final values = await _readConfigMap(strict: true);
      final current = _llmMap(values);
      if (current == null ||
          _agentMap(current, LlmAgentId.chat) != null ||
          _agentMap(current, LlmAgentId.review) != null) {
        return false;
      }
      current['agents'] = <String, dynamic>{
        for (final agent in LlmAgentId.values) agent.storageKey: snapshot,
      };
      current['agentsMigratedAt'] = DateTime.now().toIso8601String();
      values['llm'] = current;
      await _writeConfigMap(values);
      return true;
    });
    await readLlmAgentConfigs();
    return migrated;
  }

  static Map<String, dynamic>? _llmMap(Map<String, dynamic> config) {
    final raw = config['llm'];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  static Map<String, dynamic>? _agentMap(
    Map<String, dynamic>? llm,
    LlmAgentId agent,
  ) {
    if (llm == null) {
      return null;
    }
    final agents = llm['agents'];
    if (agents is! Map) {
      return null;
    }
    final raw = agents[agent.storageKey];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  static bool _hasLlmValues(Map<String, dynamic> values) {
    for (final key in const <String>['baseUrl', 'model', 'apiKey']) {
      final value = values[key];
      if (value is String && value.trim().isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  static LlmConfig _decodeLlm(Map<String, dynamic> raw) {
    final config = LlmConfig.fromJson(raw);
    final rawKey = raw['apiKey'];
    if (rawKey is String && VaultKeyGuard.isVaultValue(rawKey)) {
      // 密文还在，说明保险箱未解锁或解密失败；不能把它当成明文 Key。
      return LlmConfig(
        providerId: config.providerId,
        baseUrl: config.baseUrl,
        apiKey: '',
        model: config.model,
        keyLocked: true,
      );
    }
    return config;
  }

  static Map<String, Map<String, dynamic>> _sourcesMap(
    Map<String, dynamic>? llm,
  ) {
    if (llm == null) {
      return const {};
    }
    final raw = llm['sources'];
    if (raw is! Map) {
      return const {};
    }
    return {
      for (final entry in raw.entries)
        if (entry.value is Map)
          '${entry.key}': Map<String, dynamic>.from(entry.value as Map),
    };
  }

  /// 槽位绑定：agentKey → 源 id；缺失/空串都视为未绑定。
  static Map<String, String> _slotMap(Map<String, dynamic>? llm) {
    if (llm == null) {
      return const {};
    }
    final raw = llm['slots'];
    if (raw is! Map) {
      return const {};
    }
    return {
      for (final entry in raw.entries)
        if (entry.value is String && (entry.value as String).trim().isNotEmpty)
          '${entry.key}': (entry.value as String).trim(),
    };
  }

  static LlmSource _decodeSource(String id, Map<String, dynamic> raw) {
    final source = LlmSource.fromJson(id, raw);
    final rawKey = raw['apiKey'];
    if (rawKey is String && VaultKeyGuard.isVaultValue(rawKey)) {
      // 密文还在，说明保险箱未解锁或解密失败；不能把它当成明文 Key。
      return LlmSource(
        id: id,
        name: source.name,
        providerId: source.providerId,
        baseUrl: source.baseUrl,
        apiKey: '',
        model: source.model,
        keySalt: source.keySalt,
        keyLocked: true,
      );
    }
    return source;
  }

  /// 插件自己的配置，按插件 id 分开存放。
  ///
  /// 约定字段 `apiKey` 会在读写时自动经过 DPAPI 保护，插件无需自己处理。
  Future<Map<String, dynamic>> readPluginConfig(String pluginId) async {
    final config = await _readConfigMap();
    final plugins = config['plugins'];
    if (plugins is! Map) {
      return {};
    }
    final value = plugins[pluginId];
    return value is Map ? Map<String, dynamic>.from(value) : {};
  }

  Future<void> writePluginConfig(String pluginId, Map<String, dynamic> values) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final raw = config['plugins'];
      final plugins = raw is Map
          ? raw.map((key, value) => MapEntry('$key', value))
          : <String, dynamic>{};
      if (values.isEmpty) {
        plugins.remove(pluginId);
      } else {
        plugins[pluginId] = values;
      }
      config['plugins'] = plugins;
      await _writeConfigMap(config);
    });
  }

  /// 首页实时信息面板选择的插件 id，最多由调用方限制数量。
  Future<List<String>> readDashboardPluginIds() async {
    final config = await _readConfigMap();
    final value = config['dashboardPlugins'];
    if (value is! List) {
      return const [];
    }
    final ids = <String>[];
    for (final item in value) {
      if (item is String && item.trim().isNotEmpty && !ids.contains(item)) {
        ids.add(item);
      }
    }
    return ids;
  }

  Future<void> writeDashboardPluginIds(List<String> ids) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['dashboardPlugins'] = ids;
      await _writeConfigMap(config);
    });
  }

  /// 顶部实时面板固定的面板 id，最多 4 个。
  ///
  /// **旧版存储只用于一次性迁移**：新存储是模块目录下的
  /// `dashboard_panels.json`（账号级、参与同步）；`dashboardHomePanelIds`
  /// 与更早的 `dashboardPlugins` 在首次读到新存储为空时迁入并清掉。
  Future<List<String>> readDashboardHomePanelIds() async {
    final config = await _readConfigMap();
    final value = config['dashboardHomePanelIds'];
    if (value is! List) {
      return const [];
    }
    final ids = <String>[];
    for (final item in value) {
      if (item is String && item.trim().isNotEmpty && !ids.contains(item)) {
        ids.add(item);
      }
    }
    return ids;
  }

  Future<void> writeDashboardHomePanelIds(List<String> ids) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['dashboardHomePanelIds'] = ids;
      await _writeConfigMap(config);
    });
  }

  /// 清掉 `config.json` 里旧版顶部面板选择键（迁移到模块存储后调用）。
  Future<void> clearDashboardPanelSelection() {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      final removed =
          config.remove('dashboardHomePanelIds') != null ||
          config.remove('dashboardPlugins') != null;
      if (removed) {
        await _writeConfigMap(config);
      }
    });
  }

  /// 实时信息面板是否自动刷新，默认开启。
  Future<bool> readDashboardAutoRefresh() async {
    final config = await _readConfigMap();
    final value = config['dashboardAutoRefresh'];
    return value is bool ? value : true;
  }

  Future<void> writeDashboardAutoRefresh(bool enabled) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['dashboardAutoRefresh'] = enabled;
      await _writeConfigMap(config);
    });
  }

  /// 实时信息自动刷新的间隔分钟数，默认 5 分钟。
  Future<int> readDashboardRefreshMinutes() async {
    final config = await _readConfigMap();
    final value = config['dashboardRefreshMinutes'];
    return value is num ? value.round() : 5;
  }

  Future<void> writeDashboardRefreshMinutes(int minutes) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['dashboardRefreshMinutes'] = minutes;
      await _writeConfigMap(config);
    });
  }

  /// 定时备份默认时点：每天 08:00 一次；配置缺失时使用。
  /// 候选时点在设置页由 `AutoBackupScheduler.availableTimes` 提供；用户清空列表表示不备份。
  static const List<String> defaultAutoBackupTimes = ['08:00'];

  Future<bool> readAutoBackupEnabled() async {
    final config = await _readConfigMap();
    return config['autoBackupEnabled'] == true;
  }

  Future<void> writeAutoBackupEnabled(bool enabled) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['autoBackupEnabled'] = enabled;
      await _writeConfigMap(config);
    });
  }

  Future<List<String>> readAutoBackupTimes() async {
    final config = await _readConfigMap();
    final raw = config['autoBackupTimes'];
    if (raw == null) {
      return List<String>.of(defaultAutoBackupTimes);
    }
    if (raw is! List) {
      return List<String>.of(defaultAutoBackupTimes);
    }
    return [
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  Future<void> writeAutoBackupTimes(List<String> times) {
    return _enqueueWrite(() async {
      final config = await _readConfigMap(strict: true);
      config['autoBackupTimes'] = times;
      await _writeConfigMap(config);
    });
  }

  static void _transformLlmKeys(
    Map<String, dynamic> config,
    String Function(String) transform,
  ) {
    final llm = config['llm'];
    if (llm is! Map) {
      return;
    }
    final values = Map<String, dynamic>.from(llm);
    _transformLlmEntry(values, transform);
    final agents = values['agents'];
    if (agents is Map) {
      final next = <String, dynamic>{};
      for (final entry in agents.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final agentValues = Map<String, dynamic>.from(raw);
          _transformLlmEntry(agentValues, transform);
          next['${entry.key}'] = agentValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['agents'] = next;
    }
    final rawSources = values['sources'];
    if (rawSources is Map) {
      final next = <String, dynamic>{};
      for (final entry in rawSources.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final sourceValues = Map<String, dynamic>.from(raw);
          _transformLlmEntry(sourceValues, transform);
          next['${entry.key}'] = sourceValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['sources'] = next;
    }
    config['llm'] = values;
  }

  static void _transformLlmEntry(
    Map<String, dynamic> values,
    String Function(String) transform,
  ) {
    final apiKey = values['apiKey'];
    if (apiKey is String) {
      values['apiKey'] = transform(apiKey);
    }
  }

  static void _transformPluginSecrets(
    Map<String, dynamic> config,
    String Function(String) transform,
  ) {
    final plugins = config['plugins'];
    if (plugins is! Map) {
      return;
    }
    var changed = false;
    final values = <String, dynamic>{};
    for (final entry in plugins.entries) {
      final plugin = entry.value;
      if (plugin is Map && plugin['apiKey'] is String) {
        final updated = Map<String, dynamic>.from(plugin);
        updated['apiKey'] = transform(updated['apiKey'] as String);
        values['${entry.key}'] = updated;
        changed = true;
      } else {
        values['${entry.key}'] = plugin;
      }
    }
    if (changed) {
      config['plugins'] = values;
    }
  }

  /// 用保险箱主密码加密大模型 Key：旧的平坦字段与每个 agent 各一份。
  ///
  /// 未解锁却要写入明文 Key 时直接拒绝。DPAPI 密文原样保留，兼容旧配置；
  /// 新写入一律使用 `vault:v1:` 格式，每个 agent 有自己的 `keySalt`。
  Future<void> _protectLlmKeys(Map<String, dynamic> config) async {
    final llm = config['llm'];
    if (llm is! Map) {
      return;
    }
    final values = Map<String, dynamic>.from(llm);
    await _protectLlmEntry(values);
    final agents = values['agents'];
    if (agents is Map) {
      final next = <String, dynamic>{};
      for (final entry in agents.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final agentValues = Map<String, dynamic>.from(raw);
          await _protectLlmEntry(agentValues);
          next['${entry.key}'] = agentValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['agents'] = next;
    }
    final rawSources = values['sources'];
    if (rawSources is Map) {
      final next = <String, dynamic>{};
      for (final entry in rawSources.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final sourceValues = Map<String, dynamic>.from(raw);
          await _protectLlmEntry(sourceValues);
          next['${entry.key}'] = sourceValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['sources'] = next;
    }
    config['llm'] = values;
  }

  Future<void> _protectLlmEntry(Map<String, dynamic> values) async {
    final apiKey = values['apiKey'];
    if (apiKey is! String ||
        apiKey.isEmpty ||
        SecretProtector.isProtected(apiKey)) {
      return;
    }
    if (!VaultKeyGuard.isUnlocked) {
      throw const AppConfigException('保存大模型 API Key 前请先解锁保险箱');
    }
    final salt = _ensureLlmSalt(values);
    values['apiKey'] = await VaultKeyGuard.protect(apiKey, saltBase64: salt);
    values['keySalt'] = salt;
  }

  /// 读取时尽力解密（平坦字段与每个 agent）；保险箱未解锁则保留密文，
  /// 由 [readLlmAgentConfigs] 标记 locked。
  Future<void> _unprotectLlmKeys(Map<String, dynamic> config) async {
    final llm = config['llm'];
    if (llm is! Map) {
      return;
    }
    final values = Map<String, dynamic>.from(llm);
    await _unprotectLlmEntry(values);
    final agents = values['agents'];
    if (agents is Map) {
      final next = <String, dynamic>{};
      for (final entry in agents.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final agentValues = Map<String, dynamic>.from(raw);
          await _unprotectLlmEntry(agentValues);
          next['${entry.key}'] = agentValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['agents'] = next;
    }
    final rawSources = values['sources'];
    if (rawSources is Map) {
      final next = <String, dynamic>{};
      for (final entry in rawSources.entries) {
        final raw = entry.value;
        if (raw is Map) {
          final sourceValues = Map<String, dynamic>.from(raw);
          await _unprotectLlmEntry(sourceValues);
          next['${entry.key}'] = sourceValues;
        } else {
          next['${entry.key}'] = raw;
        }
      }
      values['sources'] = next;
    }
    config['llm'] = values;
  }

  Future<void> _unprotectLlmEntry(Map<String, dynamic> values) async {
    final apiKey = values['apiKey'];
    if (apiKey is! String || !VaultKeyGuard.isVaultValue(apiKey)) {
      return;
    }
    final salt = values['keySalt'];
    if (!VaultKeyGuard.isUnlocked || salt is! String || salt.isEmpty) {
      return;
    }
    try {
      values['apiKey'] = await VaultKeyGuard.unprotect(
        apiKey,
        saltBase64: salt,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Config',
        '解密大模型 API Key 失败，保留密文',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  static String _ensureLlmSalt(Map<String, dynamic> values) {
    final existing = values['keySalt'];
    if (existing is String && existing.isNotEmpty) {
      try {
        if (base64.decode(existing).length >= 8) {
          return existing;
        }
      } on FormatException {
        // salt 损坏时换新的；此时 Key 也必须是刚输入的明文。
      }
    }
    return VaultKeyGuard.newSalt();
  }

  Future<T> _enqueueWrite<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _writeQueue = _writeQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<Map<String, dynamic>> _readConfigMap({bool strict = false}) async {
    try {
      if (!await configFile.exists()) {
        _lastReadError = null;
        return {};
      }
      final raw = await configFile.readAsString();
      if (raw.trim().isEmpty) {
        _lastReadError = null;
        return {};
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const AppConfigException('配置文件根节点必须是 JSON 对象');
      }
      final values = decoded.map((key, value) => MapEntry('$key', value));
      _transformLlmKeys(values, SecretProtector.readOrKeep);
      _transformPluginSecrets(values, SecretProtector.readOrKeep);
      await _unprotectLlmKeys(values);
      _lastReadError = null;
      return values;
    } catch (error, stackTrace) {
      final failure = error is AppConfigException
          ? error
          : AppConfigException('读取配置文件失败', error);
      _lastReadError = failure;
      if (strict) {
        Error.throwWithStackTrace(failure, stackTrace);
      }
      return {};
    }
  }

  Future<void> _writeConfigMap(Map<String, dynamic> config) async {
    await rootDirectory.create(recursive: true);
    final values = Map<String, dynamic>.from(config);
    try {
      await _protectLlmKeys(values);
      _transformLlmKeys(values, SecretProtector.protectIfNeeded);
      _transformPluginSecrets(values, SecretProtector.protectIfNeeded);
    } on SecretProtectorException catch (error) {
      // 加密失败时整次写入中止，绝不把明文密钥落盘。
      throw AppConfigException('保护密钥失败，已取消配置写入', error);
    }
    await writeStringAtomically(configFile, jsonEncode(values));
  }
}
