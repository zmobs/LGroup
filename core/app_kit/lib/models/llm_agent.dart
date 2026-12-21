/// 主终端内置的大模型 agent。
///
/// 每个 agent 对应一类固定用途，各自可以配置 API 地址、模型与 Key；配置文件里
/// 未单独填写时继承旧的单份 `llm` 配置（见 `AppConfig.readLlmAgentConfigs`），
/// 所以升级不会丢配置。
enum LlmAgentId {
  /// 聊天室助手、设备助手与任务解析：需要 tool calling 与较强的指令遵循。
  chat('chat', '聊天理解', '聊天室助手、设备助手与任务解析'),

  /// 命令自动审核：只做一致性/风险判断，失败必须转人工（fail-closed）。
  review('review', '命令审核', '自动审批模式下复核主终端解析出的任务');

  const LlmAgentId(this.storageKey, this.label, this.scene);

  /// 配置文件 `llm.agents.<key>` 与请求记录里的稳定标识。
  final String storageKey;

  /// 界面上的名字。
  final String label;

  /// 这个 agent 负责哪些调用。
  final String scene;

  /// 是否走 function calling。审核只需要一次性 JSON 判断。
  bool get supportsTools => this == LlmAgentId.chat;

  static LlmAgentId? fromStorageKey(String? key) {
    for (final agent in LlmAgentId.values) {
      if (agent.storageKey == key) {
        return agent;
      }
    }
    return null;
  }
}
