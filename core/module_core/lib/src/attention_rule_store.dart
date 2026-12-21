import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'attention_event.dart';
import 'attention_rule.dart';

/// 落盘的规则文档：规则定义、运行状态与未确认的提醒事件。
class AttentionRuleDocument {
  const AttentionRuleDocument({
    this.version = 1,
    this.rules = const <AttentionRule>[],
    this.states = const <String, AttentionRuleState>{},
    this.pendingEvents = const <AttentionEvent>[],
  });

  static const int currentVersion = 1;

  final int version;
  final List<AttentionRule> rules;
  final Map<String, AttentionRuleState> states;
  final List<AttentionEvent> pendingEvents;

  Map<String, Object?> toJson() {
    return {
      'version': version,
      'rules': [for (final rule in rules) rule.toJson()],
      'states': {
        for (final entry in states.entries) entry.key: entry.value.toJson(),
      },
      // 未确认的 confirm 事件随状态一起落盘，重启后继续展示。
      'events': [for (final event in pendingEvents) event.toJson()],
    };
  }

  static AttentionRuleDocument fromJson(Object? raw) {
    if (raw is! Map) {
      return const AttentionRuleDocument();
    }
    final rules = <AttentionRule>[];
    final rawRules = raw['rules'];
    if (rawRules is List) {
      for (final item in rawRules) {
        final rule = AttentionRule.fromJson(item);
        if (rule != null) {
          rules.add(rule);
        }
      }
    }
    final states = <String, AttentionRuleState>{};
    final rawStates = raw['states'];
    if (rawStates is Map) {
      for (final entry in rawStates.entries) {
        if (entry.key is String) {
          states[entry.key as String] = AttentionRuleState.fromJson(
            entry.value,
          );
        }
      }
    }
    final events = <AttentionEvent>[];
    final rawEvents = raw['events'];
    if (rawEvents is List) {
      for (final item in rawEvents) {
        final event = AttentionEvent.fromJson(item);
        if (event != null) {
          events.add(event);
        }
      }
    }
    final version = raw['version'];
    return AttentionRuleDocument(
      version: version is int ? version : currentVersion,
      rules: List.unmodifiable(rules),
      states: Map.unmodifiable(states),
      pendingEvents: List.unmodifiable(events),
    );
  }
}

/// 遇到读写失败时的回调：内核不依赖日志库，由前端注入（Flutter 接
/// `AppLogger`，worker 接 `AgentLogger`）。
typedef AttentionRuleStoreErrorHandler = void Function(
  String message,
  Object error,
  StackTrace stackTrace,
);

/// `dashboard_rules.json` 的读写封装。
///
/// 写入走「临时文件 + rename」原子替换，避免进程退出时留下半截 JSON；文件
/// 损坏时回退空文档并经 [onError] 记录，不让大盘因为规则文件起不来。
class AttentionRuleStore {
  AttentionRuleStore(Directory dataDirectory, {this.onError})
    : _dataDirectory = dataDirectory;

  Directory _dataDirectory;
  final AttentionRuleStoreErrorHandler? onError;

  File get file => File(p.join(_dataDirectory.path, 'dashboard_rules.json'));

  Future<void> setDirectory(Directory directory) async {
    if (p.equals(
      p.normalize(directory.path),
      p.normalize(_dataDirectory.path),
    )) {
      return;
    }
    _dataDirectory = directory;
  }

  Future<AttentionRuleDocument> load() async {
    try {
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        return const AttentionRuleDocument();
      }
      return AttentionRuleDocument.fromJson(jsonDecode(content));
    } on FileSystemException {
      return const AttentionRuleDocument();
    } catch (error, stackTrace) {
      onError?.call('条件提醒规则文件损坏，按空规则处理：${file.path}', error, stackTrace);
      return const AttentionRuleDocument();
    }
  }

  Future<void> save(AttentionRuleDocument document) async {
    await _dataDirectory.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(jsonEncode(document.toJson()), flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    } catch (error, stackTrace) {
      onError?.call('保存条件提醒规则失败：${file.path}', error, stackTrace);
      rethrow;
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    }
  }
}
