/// 内置指标的稳定 id 常量。
///
/// 跨模块、任务前置条件、指示器与后续插件目录都引用这里，不手写字符串。
abstract final class MetricIds {
  static const String vaultUnlocked = 'vault.unlocked';
  static const String reminderPending = 'reminder.pending';
  static const String taskRunning = 'task.running';
  static const String llmChatConfigured = 'llm.chat.configured';
  static const String llmChatKeyLocked = 'llm.chat.keyLocked';
  static const String llmReviewConfigured = 'llm.review.configured';
  static const String cloudConnection = 'cloud.connection';
  static const String accountSignedIn = 'account.signedIn';
  static const String backupAutoEnabled = 'backup.auto.enabled';
  static const String backupAutoPending = 'backup.auto.pending';
}
