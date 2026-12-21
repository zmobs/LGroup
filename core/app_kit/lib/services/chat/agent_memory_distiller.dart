import 'dart:convert';

import '../../core/app_logger.dart';
import '../../data/agent_memory_store.dart';
import '../../models/llm_agent.dart';
import '../../models/llm_config.dart';
import '../llm/llm_service.dart';

/// 会话结束后从一轮对话里提炼长期记忆。
///
/// 与 [AgentMemoryCompiler] 共用同一个 store：编译器负责注入，提炼器负责写入，
/// `source` 标记为 `auto` 以便日后区分显式/自动来源。
///
/// 设计取舍：
/// - 默认只对「看起来在表达长期偏好/约定」的指令做提炼（[shouldDistill]），
///   避免每轮对话都额外烧一次大模型调用；
/// - 提炼是一次无工具的 `complete`，失败/格式不对一律静默丢弃，绝不影响对话；
/// - [llm] 可注入以便测试；不注入时自建并在 [close] 时释放。
class AgentMemoryDistiller {
  AgentMemoryDistiller({
    required this.store,
    required this.configLoader,
    LlmService? llm,
    this.maxFacts = 3,
  }) : _llm = llm ?? LlmService(),
       _ownsLlm = llm == null;

  final AgentMemoryStore store;
  final Future<LlmConfig?> Function() configLoader;

  /// 一轮最多提炼几条，防止把整段对话灌进记忆。
  final int maxFacts;

  final LlmService _llm;
  final bool _ownsLlm;

  /// 轻量预筛：命中这些信号才值得花一次大模型调用做提炼。
  ///
  /// 只做「可能」判断，宁可多提炼一次（结果会被模型与去重挡掉），
  /// 也不漏掉用户明确表达的长期约定。
  static final RegExp _signal = RegExp(
    r'记住|记一下|别忘了|以后|始终|一直|每次|习惯|偏好|约定|规则|不许|不要再做|从今以后|'
    r'remember|always|never|from now on|prefer|i like|i hate',
    caseSensitive: false,
  );

  static bool shouldDistill(String instruction) =>
      _signal.hasMatch(instruction.trim());

  static const String _systemPrompt =
      '你在从一段对话里提取需要长期记住的事实。'
      '只提取用户明确表达的、对未来仍有价值的稳定偏好、项目约定或事实，'
      '忽略一次性的请求、当前任务细节与机器人自己的回答。'
      '没有值得记住的内容就返回空数组。'
      '严格只输出 JSON 数组，元素是字符串，每条不超过 80 字，最多 3 条，不要任何解释或代码块标记。';

  /// 提炼并写入；返回实际写入的条数。任何异常都吞掉并返回 0。
  Future<int> distill({
    required String instruction,
    required String reply,
    String scope = '',
  }) async {
    try {
      final config = await configLoader();
      if (config == null || !config.isConfigured) {
        return 0;
      }
      final raw = await _llm.complete(
        config: config,
        messages: <Map<String, String>>[
          {'role': 'system', 'content': _systemPrompt},
          {'role': 'user', 'content': '用户说：$instruction\n\n助手回答：$reply'},
        ],
        maxTokens: 200,
        temperature: 0,
        source: '记忆提炼',
        agent: LlmAgentId.chat,
      );
      final facts = parseFacts(raw, maxFacts);
      var written = 0;
      for (final fact in facts) {
        if (fact.isEmpty || fact.length > AgentMemoryEntry.maxTextLength) {
          continue;
        }
        await store.remember(text: fact, scope: scope, source: 'auto');
        written++;
      }
      if (written > 0) {
        AppLogger.instance.info(
          'AgentMemory',
          '自动提炼写入 $written 条：scope=$scope',
        );
      }
      return written;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AgentMemory',
        '自动提炼失败，静默跳过',
        error: error,
        stackTrace: stackTrace,
      );
      return 0;
    }
  }

  /// 从模型输出里解析 JSON 字符串数组；容忍 ```json 包裹与前后文字。
  static List<String> parseFacts(String raw, [int limit = 3]) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      // 去掉代码块围栏与前后噪声后重试一次。
      final start = trimmed.indexOf('[');
      final end = trimmed.lastIndexOf(']');
      if (start < 0 || end <= start) {
        return const <String>[];
      }
      try {
        decoded = jsonDecode(trimmed.substring(start, end + 1));
      } catch (_) {
        return const <String>[];
      }
    }
    if (decoded is! List) {
      return const <String>[];
    }
    final facts = <String>[];
    for (final item in decoded) {
      if (item is String && item.trim().isNotEmpty) {
        facts.add(item.trim());
        if (facts.length >= limit) {
          break;
        }
      }
    }
    return facts;
  }

  void close() {
    if (_ownsLlm) {
      _llm.close();
    }
  }
}
