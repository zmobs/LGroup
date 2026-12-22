/// 相对时间解析已下沉到 `packages/reminder_core`，这里只保留 Flutter 侧转发入口。
library;

export 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show
        ReminderRelativeTimeException,
        formatReminderRelativeDuration,
        parseReminderRelativeDuration,
        resolveReminderRelativeTime;
