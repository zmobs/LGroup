import 'dart:convert';

import 'app_interaction.dart';
import 'app_invoke_spec.dart';

/// 一条归一后的应用运行事件（§3.3）。
///
/// `seq` 在单个任务内单调递增；`kind` 取
/// `phase / assistant_text / tool_call / tool_result / interaction / artifact / result / error`。
/// 适配器只回传事件类型、工具名与短摘要，不回灌原始输出或文件内容。
class AppRunEvent {
  const AppRunEvent({
    required this.seq,
    required this.kind,
    this.phase = '',
    this.text = '',
    this.tool = '',
    this.summary = '',
    this.interaction,
  });

  final int seq;
  final String kind;

  /// `thinking / tool_call / working / done …`；仅 `phase` 类事件或阶段推进时有值。
  final String phase;

  /// 阶段性文本（`assistant_text`），已截断。
  final String text;

  /// 工具名（`tool_call` / `tool_result`）。
  final String tool;

  /// 短摘要（≤ 200 字），用于进度卡与时间线。
  final String summary;

  /// `kind = interaction` 时的交互请求（提问 / 权限）。
  final AppInteraction? interaction;

  AppRunEvent copyWith({int? seq}) => AppRunEvent(
    seq: seq ?? this.seq,
    kind: kind,
    phase: phase,
    text: text,
    tool: tool,
    summary: summary,
    interaction: interaction,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'seq': seq,
    'kind': kind,
    if (phase.trim().isNotEmpty) 'phase': phase.trim(),
    if (text.trim().isNotEmpty) 'text': text.trim(),
    if (tool.trim().isNotEmpty) 'tool': tool.trim(),
    if (summary.trim().isNotEmpty) 'summary': summary.trim(),
    if (interaction != null) 'interaction': interaction!.toJson(),
  };

  static AppRunEvent? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final seq = value['seq'];
    final kind = value['kind'];
    if (seq is! num || kind is! String || kind.trim().isEmpty) {
      return null;
    }
    return AppRunEvent(
      seq: seq.toInt(),
      kind: kind.trim(),
      phase: value['phase'] is String ? '${value['phase']}'.trim() : '',
      text: value['text'] is String ? '${value['text']}'.trim() : '',
      tool: value['tool'] is String ? '${value['tool']}'.trim() : '',
      summary: value['summary'] is String ? '${value['summary']}'.trim() : '',
      interaction: AppInteraction.tryParse(value['interaction']),
    );
  }
}

/// 结构化运行事件回调。
typedef AppRunEventSink = void Function(AppRunEvent event);

/// 把各 CLI 的行事件归一为 [AppRunEvent]（§3.3）。
///
/// 非事件格式（纯文本输出）不猜事件，返回 null。
class AppRunEventAdapter {
  const AppRunEventAdapter._();

  static const int maxTextLength = 2000;
  static const int maxSummaryLength = 200;

  static AppRunEvent? parse(AppInvokeSpec spec, String line, int seq) {
    if (spec.outputFormat == AppInvokeOutputFormat.opencodeEvents) {
      return _fromOpencode(line, seq);
    }
    if (spec.outputFormat == AppInvokeOutputFormat.jsonEvents) {
      return _fromJsonEvent(line, seq);
    }
    return null;
  }

  static AppRunEvent? _fromOpencode(String line, int seq) {
    try {
      final decoded = jsonDecode(line.trim());
      if (decoded is! Map) {
        return null;
      }
      final interaction = _fromInteraction(decoded, seq);
      if (interaction != null) {
        return interaction;
      }
      final type = '${decoded['type'] ?? ''}';
      switch (type) {
        case 'step_start':
        case 'message.updated':
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'thinking');
        case 'tool_use':
          final tool = _toolName(decoded);
          return AppRunEvent(
            seq: seq,
            kind: 'tool_call',
            phase: 'tool_call',
            tool: tool,
            summary: tool.isEmpty ? '' : tool,
          );
        case 'step_finish':
        case 'session.updated':
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'working');
        case 'session.idle':
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'done');
        default:
          final part = decoded['part'];
          if (part is Map && '${part['type'] ?? ''}' == 'text') {
            final text = _truncate(
              '${part['text'] ?? ''}'.trim(),
              maxTextLength,
            );
            if (text.isNotEmpty) {
              return AppRunEvent(
                seq: seq,
                kind: 'assistant_text',
                phase: 'working',
                text: text,
                summary: _truncate(text, maxSummaryLength),
              );
            }
          }
          return null;
      }
    } catch (_) {
      return null;
    }
  }

  static AppRunEvent? _fromJsonEvent(String line, int seq) {
    try {
      final decoded = jsonDecode(line.trim());
      if (decoded is! Map) {
        return null;
      }
      final interaction = _fromInteraction(decoded, seq);
      if (interaction != null) {
        return interaction;
      }
      switch ('${decoded['type'] ?? ''}') {
        case 'system':
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'thinking');
        case 'result':
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'done');
        case 'assistant':
          final message = decoded['message'];
          final content = message is Map ? message['content'] : null;
          if (content is List) {
            var hasThinking = false;
            final texts = <String>[];
            for (final block in content) {
              if (block is! Map) {
                continue;
              }
              final type = '${block['type'] ?? ''}';
              if (type == 'tool_use') {
                final tool = '${block['name'] ?? ''}'.trim();
                return AppRunEvent(
                  seq: seq,
                  kind: 'tool_call',
                  phase: 'tool_call',
                  tool: tool,
                  summary: tool,
                );
              }
              if (type == 'thinking') {
                hasThinking = true;
              } else if (type == 'text') {
                final text = '${block['text'] ?? ''}'.trim();
                if (text.isNotEmpty) {
                  texts.add(text);
                }
              }
            }
            if (texts.isNotEmpty) {
              final text = _truncate(texts.join('\n'), maxTextLength);
              return AppRunEvent(
                seq: seq,
                kind: 'assistant_text',
                phase: 'working',
                text: text,
                summary: _truncate(text, maxSummaryLength),
              );
            }
            if (hasThinking) {
              return AppRunEvent(seq: seq, kind: 'phase', phase: 'thinking');
            }
          }
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'working');
        case 'user':
          final message = decoded['message'];
          final content = message is Map ? message['content'] : null;
          if (content is List) {
            for (final block in content) {
              if (block is Map && '${block['type'] ?? ''}' == 'tool_result') {
                return AppRunEvent(
                  seq: seq,
                  kind: 'tool_result',
                  phase: 'working',
                  summary: _truncate(
                    '${block['content'] ?? ''}'.trim(),
                    maxSummaryLength,
                  ),
                );
              }
            }
          }
          return AppRunEvent(seq: seq, kind: 'phase', phase: 'working');
        default:
          return null;
      }
    } catch (_) {
      return null;
    }
  }

  static const Set<String> _interactionTypes = <String>{
    'interaction',
    'question',
    'permission_request',
    'permission.asked',
    'ask_user',
  };

  /// 识别交互/权限请求事件（保守匹配：只在明确的交互类型或 `interaction` 字段时触发）。
  static AppRunEvent? _fromInteraction(Map decoded, int seq) {
    final type = '${decoded['type'] ?? ''}'.trim();
    final raw = decoded['interaction'];
    if (!_interactionTypes.contains(type) && raw is! Map) {
      return null;
    }
    final source = raw is Map
        ? Map<String, dynamic>.from(raw)
        : Map<String, dynamic>.from(decoded);
    final kindRaw = '${source['kind'] ?? ''}'.trim();
    final isPermission =
        kindRaw == 'permission' || type.toLowerCase().contains('permission');
    final kind = isPermission ? 'permission' : 'question';
    final prompt =
        '${source['prompt'] ?? source['question'] ?? source['message'] ?? ''}'
            .trim();
    final idRaw = '${source['interactionId'] ?? source['id'] ?? ''}'.trim();
    final options = <AppInteractionOption>[];
    final rawOptions = source['options'];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        final option = AppInteractionOption.tryParse(item);
        if (option != null) {
          options.add(option);
        }
      }
    }
    if (isPermission && options.isEmpty) {
      options.addAll(const <AppInteractionOption>[
        AppInteractionOption(id: 'allow', label: '允许'),
        AppInteractionOption(id: 'deny', label: '拒绝', risk: 'high'),
      ]);
    }
    final expiresRaw = source['expiresAt'];
    final interaction = AppInteraction(
      interactionId: idRaw.isEmpty ? 'int_$seq' : idRaw,
      kind: kind,
      prompt: prompt.isEmpty ? (isPermission ? '应用请求执行权限' : '应用向你提问') : prompt,
      options: options,
      multiSelect: source['multiSelect'] == true,
      allowFreeText:
          source['allowFreeText'] == true || (!isPermission && options.isEmpty),
      details: AppInteractionDetails.tryParse(source['details']),
      expiresAt: expiresRaw is num ? expiresRaw.toInt() : 0,
    );
    return AppRunEvent(
      seq: seq,
      kind: 'interaction',
      phase: interaction.waitingPhase,
      summary: _truncate(interaction.prompt, maxSummaryLength),
      interaction: interaction,
    );
  }

  static String _toolName(Map decoded) {
    final tool = decoded['tool'];
    if (tool is String && tool.trim().isNotEmpty) {
      return tool.trim();
    }
    final part = decoded['part'];
    if (part is Map && part['tool'] is String) {
      return '${part['tool']}'.trim();
    }
    return '';
  }

  static String _truncate(String value, int max) {
    if (value.length <= max) {
      return value;
    }
    return '${value.substring(0, max)}…';
  }
}
