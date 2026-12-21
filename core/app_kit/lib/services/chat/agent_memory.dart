import '../../data/agent_memory_store.dart';
import '../../models/llm_usage.dart';

/// 把长期记忆编译进 system prompt 的片段。
///
/// 职责单一：读取 [AgentMemoryStore]、按 scope 过滤、按 token 预算裁剪、拼一段
/// 可注入的文本。写入口是 [RememberTool]，两者共用同一个 store 实例。
class AgentMemoryCompiler {
  AgentMemoryCompiler(this.store);

  final AgentMemoryStore store;

  /// 默认给记忆留 400 token，避免挤掉聊天窗口与工具说明。
  static const int defaultTokenBudget = 400;

  /// 前缀本身也占 token，裁剪时一并计入。
  static const String _heading = '以下是你此前被明确要求记住的长期事实，按原样参考，不要复述：';

  Future<String> compile({
    String scope = '',
    int tokenBudget = defaultTokenBudget,
  }) async {
    if (tokenBudget <= 0) {
      return '';
    }
    final entries = await store.load();
    // 全局记忆 + 当前 scope 记忆都可见；scope 记忆在前。
    final visible = <AgentMemoryEntry>[
      for (final entry in entries)
        if (entry.scope.isNotEmpty && entry.scope == scope) entry,
      for (final entry in entries)
        if (entry.scope.isEmpty) entry,
    ];
    final selected = <String>[];
    var used = LlmUsage.estimateTokens(<String>[_heading]);
    for (final entry in visible) {
      final line = '- ${entry.text}';
      final cost = LlmUsage.estimateTokens(<String>[line]);
      if (used + cost > tokenBudget) {
        continue;
      }
      selected.add(line);
      used += cost;
    }
    if (selected.isEmpty) {
      return '';
    }
    return <String>[_heading, ...selected].join('\n');
  }
}
