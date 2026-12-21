import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_usage.dart';

/// 一次大模型请求的完整记录。
///
/// 排查「机器人为什么这么回答」时最需要两样东西：真正发出去的 prompt（含
/// system、工具定义）和模型原样的返回。这里是唯一采集点，`LlmService` 的
/// 每次请求都会写一条，不参与任何业务逻辑。
class LlmTraceEntry {
  const LlmTraceEntry({
    required this.id,
    required this.groupId,
    required this.startedAt,
    required this.durationMs,
    required this.source,
    this.agent,
    required this.model,
    required this.endpoint,
    required this.messages,
    required this.tools,
    this.content,
    this.toolCalls = const <Map<String, dynamic>>[],
    this.usage,
    this.statusCode,
    this.error,
  });

  /// 单条记录 id，界面选中用。
  final String id;

  /// 同一次任务的多轮工具调用共用一个分组；单个请求时等于 [id]。
  final String groupId;

  final DateTime startedAt;
  final int durationMs;

  /// 调用方声明的来源，例如「聊天室机器人」「远程机器人」。
  final String source;

  /// 这条请求属于哪个内置 agent；旧记录没有字段时按 [source] 推断。
  final LlmAgentId? agent;

  final String model;

  /// 请求地址（已去掉查询串）。
  final String endpoint;

  /// 发给模型的完整消息列表，原样保存。
  final List<Map<String, dynamic>> messages;

  /// 发给模型的工具定义（`tools[]`），没有工具时为空。
  final List<Map<String, dynamic>> tools;

  /// 模型返回的文本；工具调用轮次里可能为空串。
  final String? content;

  /// 模型要求执行的工具调用，形如 `{id, name, arguments}`。
  final List<Map<String, dynamic>> toolCalls;

  /// token 用量；服务端没回 usage 时是按字符估算（见 [LlmUsage.estimated]）。
  final LlmUsage? usage;

  /// HTTP 状态码；请求在建立连接阶段就失败时为 null。
  final int? statusCode;

  /// 失败原因；成功时为 null。
  final String? error;

  bool get failed => error != null;

  /// 模型看到的工具名，列表行上一眼能看出「这次给了几个工具」。
  List<String> get toolNames => <String>[
    for (final tool in tools)
      if (tool['function'] is Map &&
          (tool['function'] as Map)['name'] is String)
        '${(tool['function'] as Map)['name']}',
  ];

  /// prompt 总字符数，用来判断是不是上下文塞爆了。
  int get promptChars {
    var total = 0;
    for (final message in messages) {
      total += '${message['content'] ?? ''}'.length;
    }
    return total;
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'group': groupId,
      'at': startedAt.toIso8601String(),
      'durationMs': durationMs,
      'source': source,
      if (agent != null) 'agent': agent!.storageKey,
      'model': model,
      'endpoint': endpoint,
      'messages': messages,
      'tools': tools,
      if (content != null) 'content': content,
      if (toolCalls.isNotEmpty) 'toolCalls': toolCalls,
      if (usage != null) 'usage': usage!.toJson(),
      if (statusCode != null) 'statusCode': statusCode,
      if (error != null) 'error': error,
    };
  }

  static LlmTraceEntry? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(raw);
    final id = map['id'];
    final at = DateTime.tryParse('${map['at'] ?? ''}');
    if (id is! String || id.isEmpty || at == null) {
      return null;
    }
    final group = map['group'];
    return LlmTraceEntry(
      id: id,
      groupId: group is String && group.isNotEmpty ? group : id,
      startedAt: at,
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      source: '${map['source'] ?? ''}',
      agent: _agentOf(map),
      model: '${map['model'] ?? ''}',
      endpoint: '${map['endpoint'] ?? ''}',
      messages: _mapList(map['messages']),
      tools: _mapList(map['tools']),
      content: map['content'] is String ? map['content'] as String : null,
      toolCalls: _mapList(map['toolCalls']),
      usage: map['usage'] is Map
          ? LlmUsage.fromMap(Map<String, dynamic>.from(map['usage'] as Map))
          : null,
      statusCode: (map['statusCode'] as num?)?.toInt(),
      error: map['error'] is String ? map['error'] as String : null,
    );
  }

  static List<Map<String, dynamic>> _mapList(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 旧记录没有 `agent` 字段，按来源标签补一个，避免筛选时丢掉历史。
  static LlmAgentId? _agentOf(Map<String, dynamic> map) {
    final raw = map['agent'];
    final parsed = LlmAgentId.fromStorageKey(raw is String ? raw : null);
    if (parsed != null) {
      return parsed;
    }
    return switch ('${map['source'] ?? ''}') {
      '聊天室机器人' || '设备助手' || '主终端任务解析' => LlmAgentId.chat,
      '主终端任务审批' => LlmAgentId.review,
      _ => null,
    };
  }
}

/// 请求记录的环形缓冲 + 落盘。
///
/// 内存里只留最近 [maxEntries] 条，文件超过 [maxFileBytes] 时重写成最近的
/// 一小段，避免长期运行把磁盘撑大。写盘失败只落日志，绝不打断请求本身。
class LlmTraceStore extends ChangeNotifier {
  LlmTraceStore._();

  static final LlmTraceStore instance = LlmTraceStore._();

  /// 内存与界面上保留的条数。
  static const int maxEntries = 100;

  /// 单字段最大字符数，防止一次日记全量读取把记录撑爆。
  static const int maxFieldChars = 20000;

  static const int _maxFileBytes = 4 * 1024 * 1024;
  static const int _keepOnTrim = 60;

  final List<LlmTraceEntry> _entries = <LlmTraceEntry>[];

  File? _file;
  int _fileBytes = 0;
  Future<void> _writes = Future<void>.value();

  /// 新的在前，界面直接按这个顺序渲染。
  List<LlmTraceEntry> get entries => List<LlmTraceEntry>.unmodifiable(_entries);

  bool get isEmpty => _entries.isEmpty;

  String? get filePath => _file?.path;

  /// 绑定数据目录并从磁盘恢复上次运行留下的记录。
  ///
  /// 未初始化时（单测、早期启动）只写内存，功能不受影响。
  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'logs'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, 'llm-traces.jsonl'));
      _file = file;
      if (!await file.exists()) {
        _fileBytes = 0;
        return;
      }
      _fileBytes = await file.length();
      final lines = const LineSplitter().convert(await file.readAsString());
      final restored = <LlmTraceEntry>[];
      for (final line in lines.reversed) {
        if (restored.length >= maxEntries) {
          break;
        }
        if (line.trim().isEmpty) {
          continue;
        }
        try {
          final entry = LlmTraceEntry.tryParse(jsonDecode(line));
          if (entry != null) {
            restored.add(entry);
          }
        } catch (_) {
          // 单行损坏只丢这一条，不影响其余历史。
        }
      }
      _entries
        ..clear()
        ..addAll(restored);
      notifyListeners();
    } catch (error, stackTrace) {
      _file = null;
      AppLogger.instance.warn(
        'LlmTrace',
        '大模型请求记录初始化失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void add(LlmTraceEntry entry) {
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
    _append(entry);
  }

  /// 等待已排队的写盘完成；测试与退出前想立刻落盘时用。
  Future<void> flush() => _writes;

  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
    final file = _file;
    if (file == null) {
      return;
    }
    final pending = _writes;
    _writes = pending.then((_) async {
      try {
        // 用户可能清过日志目录或换过数据目录，写之前把父目录补回来。
        await file.parent.create(recursive: true);
        await file.writeAsString('', flush: true);
        _fileBytes = 0;
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'LlmTrace',
          '清空大模型请求记录失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    });
    await _writes;
  }

  /// 把单段文本截到 [maxFieldChars]，超长时留一个明确的截断标记。
  static String limitText(String text) {
    if (text.length <= maxFieldChars) {
      return text;
    }
    return '${text.substring(0, maxFieldChars)}…（已截断，原长 ${text.length} 字符）';
  }

  void _append(LlmTraceEntry entry) {
    final file = _file;
    if (file == null) {
      return;
    }
    final line = jsonEncode(entry.toJson());
    _writes = _writes.then((_) async {
      try {
        await file.parent.create(recursive: true);
        await file.writeAsString('$line\n', mode: FileMode.append);
        _fileBytes += line.length + 1;
        if (_fileBytes > _maxFileBytes) {
          await _rewrite(file);
        }
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'LlmTrace',
          '写入大模型请求记录失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    });
  }

  Future<void> _rewrite(File file) async {
    final kept = _entries.take(_keepOnTrim).toList().reversed;
    final buffer = StringBuffer();
    for (final entry in kept) {
      buffer.writeln(jsonEncode(entry.toJson()));
    }
    await file.writeAsString(buffer.toString(), flush: true);
    _fileBytes = buffer.length;
  }
}
