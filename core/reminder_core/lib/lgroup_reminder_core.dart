/// LGroup 提醒中心内核（纯 Dart）。
///
/// 这一层是提醒的"事实来源"：模型、文件存储、用例与 CLI。Flutter 的提醒中心
/// 页面只做展示与交互，外部应用通过 `remind` CLI 使用同一套能力。
///
/// 设计取舍：
/// - 不 import Flutter、不依赖 sqflite（CLI 要能 `dart compile exe` 单文件分发）；
/// - 存储是单个 JSON 文档 + 跨进程锁，读写整份、原子替换；
/// - `timer` 是到点提醒，`notice` 是外部事件通知（投递即待处理，需 ack）。
library;

export 'src/center.dart'
    show
        InboxImportResult,
        ReminderCenter,
        ReminderNotFoundException,
        ReminderValidationException;
export 'src/cli.dart'
    show
        exitNotFound,
        exitOk,
        exitStore,
        exitUnexpected,
        exitUsage,
        parseRelativeDuration,
        runReminderCli;
export 'src/legacy_inbox.dart' show LegacyInboxEntry, parseLegacyInbox;
export 'src/module_data_root.dart'
    show moduleDataRoot, readAccountId, sanitizeAccountId;
export 'src/relative_time.dart'
    show
        ReminderRelativeTimeException,
        formatReminderRelativeDuration,
        parseReminderRelativeDuration,
        resolveReminderRelativeTime;
export 'src/reminder.dart'
    show
        Reminder,
        ReminderComparator,
        ReminderCondition,
        ReminderDelivery,
        ReminderKind,
        ReminderLimits,
        ReminderSeverity,
        ReminderStatus;
export 'src/request.dart'
    show ReminderArgumentException, ReminderRequest, parseReminderRequest;
export 'src/run_on.dart' show RunOn, RunOnScope;
export 'src/sender.dart' show ReminderSender, ReminderSenderKind;
export 'src/store.dart' show ReminderStore, ReminderStoreException;
