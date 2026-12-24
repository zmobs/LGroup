import '../../data/project_memory_store.dart';
import '../../models/llm_usage.dart';
import '../../models/project_memory.dart';
import 'project_memory_deriver.dart';

/// 把工程记忆编译进 system prompt 的片段。
///
/// 与 bot 的 `AgentMemoryCompiler` 并行：那份按 bot id 取 scope，这份按工程
/// 取文件。只在聊天 / 任务明确关联到某个工程时调用，避免把工程偏好注入
/// 与工程无关的对话。
class ProjectMemoryCompiler {
  ProjectMemoryCompiler(this.store, {this.platform});

  final ProjectMemoryStore store;

  /// 当前平台；为空时取运行平台。步骤类记忆带平台标记，避免跨平台误用命令。
  final String? platform;

  static const int defaultTokenBudget = 400;

  static const String _heading = '以下是当前工程的长期记忆（偏好与操作步骤），按原样参考，不要复述：';

  Future<String> compile({
    required String projectId,
    int tokenBudget = defaultTokenBudget,
    String? platform,
  }) async {
    if (tokenBudget <= 0 || projectId.trim().isEmpty) {
      return '';
    }
    final current =
        (platform ?? this.platform ?? ProjectMemoryDeriver.currentPlatform())
            .trim();
    final doc = await store.load(projectId);
    final visible = doc.visible
        .where(
          (entry) =>
              entry.platform.trim().isEmpty || entry.platform.trim() == current,
        )
        .toList(growable: false);
    if (visible.isEmpty) {
      return '';
    }
    final selected = <String>[];
    var used = LlmUsage.estimateTokens(<String>[_heading]);
    for (final entry in visible) {
      final line = '- ${_tag(entry)}${entry.text}';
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

  static String _tag(ProjectMemoryEntry entry) {
    switch (entry.kind) {
      case ProjectMemoryKind.preference:
        return '偏好：';
      case ProjectMemoryKind.step:
        return '步骤：';
      case ProjectMemoryKind.fact:
        return '';
    }
  }
}
