import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'llm_client.dart';

/// Hub 侧模型配置存储：`<数据目录>/hub/llm.json`（非 Windows 权限 0600）。
///
/// 由桌面 UI 启动/配置变化时通过 `hub.llm.configure` 推送进来并持久化，
/// 因而桌面 UI 关闭后 daemon 仍能直连模型；密钥不写进 `hub.db`。
class HubLlmConfigStore {
  HubLlmConfigStore(this.file);

  final File file;

  static const String assistantAgent = 'assistant';
  static const String reviewAgent = 'review';

  /// 读取全部 agent 配置；文件缺失或损坏时返回空表。
  Map<String, HubLlmConfig> readAll() {
    if (!file.existsSync()) {
      return <String, HubLlmConfig>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } on Object {
      return <String, HubLlmConfig>{};
    }
    if (decoded is! Map) {
      return <String, HubLlmConfig>{};
    }
    final agents = decoded['agents'];
    if (agents is! Map) {
      return <String, HubLlmConfig>{};
    }
    final result = <String, HubLlmConfig>{};
    for (final entry in agents.entries) {
      if (entry.value is Map) {
        result['${entry.key}'] = HubLlmConfig.fromJson(
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    }
    return result;
  }

  HubLlmConfig? read(String agent) => readAll()[agent];

  /// 写入单个 agent 配置（保留其它 agent），同步原子替换并收紧权限。
  void write(String agent, HubLlmConfig config) {
    final raw = _readRawAgents();
    raw[agent] = config.toJson();
    _writeRawAgents(raw);
  }

  /// 批量写入（`agents` 为 agent → 配置）；未列出的 agent 保持不变。
  void writeAll(Map<String, HubLlmConfig> updates) {
    final raw = _readRawAgents();
    for (final entry in updates.entries) {
      raw[entry.key] = entry.value.toJson();
    }
    _writeRawAgents(raw);
  }

  /// 状态快照：只暴露结构信息，不回显密钥。
  Map<String, dynamic> maskedStatus() {
    final all = readAll();
    final agents = <String, dynamic>{};
    for (final agent in const <String>[assistantAgent, reviewAgent]) {
      final config = all[agent] ?? const HubLlmConfig();
      agents[agent] = <String, dynamic>{
        'configured': config.isConfigured,
        'providerId': config.providerId,
        'baseUrl': config.baseUrl,
        'model': config.model,
        'hasApiKey': config.apiKey.isNotEmpty,
        'keyLocked': config.keyLocked,
      };
    }
    return <String, dynamic>{
      'configured': (all[assistantAgent] ?? const HubLlmConfig()).isConfigured,
      'agents': agents,
    };
  }

  Map<String, dynamic> _readRawAgents() {
    if (!file.existsSync()) {
      return <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) {
        final agents = decoded['agents'];
        if (agents is Map) {
          return Map<String, dynamic>.from(agents);
        }
      }
    } on Object {
      // 文件损坏时用空表覆盖。
    }
    return <String, dynamic>{};
  }

  void _writeRawAgents(Map<String, dynamic> agents) {
    file.parent.createSync(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.llm.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    tmp.writeAsStringSync(
      const JsonEncoder.withIndent('  ')
          .convert(<String, dynamic>{'version': 1, 'agents': agents}),
      flush: true,
    );
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', <String>['600', tmp.path]);
      } on Object {
        // 权限收紧失败不阻断配置写入；目录仍在用户数据目录下。
      }
    }
    if (file.existsSync()) {
      file.deleteSync();
    }
    tmp.renameSync(file.path);
  }
}
