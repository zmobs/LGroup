/// 条件提醒规则模型已下沉到 `packages/module_core`（主终端与 worker 共用），
/// 这里保留 Flutter 侧转发入口。
library;

export 'package:dobuilder_module_core/dobuilder_module_core.dart'
    show
        AttentionComparator,
        AttentionDeliveryKind,
        AttentionDeliveryKindLabel,
        AttentionPhase,
        AttentionRule,
        AttentionRuleState;
