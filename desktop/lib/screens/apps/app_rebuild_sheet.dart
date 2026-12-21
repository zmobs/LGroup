import 'dart:async';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/app_logger.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/core/formatters.dart';
import 'package:dobuilder_app_kit/services/apps/app_catalog_store.dart';
import 'package:flutter/material.dart';

/// 生成安装计划并让用户勾选执行「重建环境」。
///
/// 入口在应用页页头；返回 true 表示执行过安装（调用方需要刷新网格）。
Future<bool> showAppRebuildSheet(
  BuildContext context, {
  required AppCatalogStore store,
}) async {
  final controller = store.buildController();
  if (controller == null) {
    context.showAppMessage('请先登录账号，再重建环境');
    return false;
  }
  try {
    await controller.load();
  } on Object catch (error, stackTrace) {
    AppLogger.instance.error(
      'Apps',
      '加载安装计划失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError('生成安装计划失败：$error');
    }
    return false;
  }
  if (!context.mounted) {
    return false;
  }
  final plan = controller.buildPlan();
  if (!plan.ok) {
    final reasons = <String>[
      ...plan.blockedReasons.values,
      ...plan.missing.map((key) => '$key 未找到定义'),
    ];
    context.showAppError('安装计划不可用：${reasons.join('；')}');
    return false;
  }
  if (plan.ordered.isEmpty) {
    context.showAppMessage('账号清单为空，先订阅应用再重建环境');
    return false;
  }
  final selected = await _showPlanSheet(
    context,
    plan: plan,
    platform: store.hostPlatform,
    arch: store.hostArch,
  );
  if (selected == null || selected.isEmpty || !context.mounted) {
    return false;
  }
  return _executePlan(
    context,
    controller: controller,
    plan: plan,
    selected: selected,
  );
}

Future<Set<String>?> _showPlanSheet(
  BuildContext context, {
  required InstallPlan plan,
  required String platform,
  required String arch,
}) {
  final selected = <String>{
    for (final definition in <AppDefinition>[
      ...plan.toInstall,
      ...plan.toUpgrade,
    ])
      definition.key,
  };
  return showModalBottomSheet<Set<String>>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setSheetState) => SafeArea(
        child: Padding(
          padding: AppSpacing.pagePadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '安装计划',
                      style: TextStyle(
                        fontSize: AppTextSizes.heading,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: '关闭',
                  ),
                ],
              ),
              Text(
                '按依赖顺序安装，共 ${plan.ordered.length} 项，'
                '待下载 ${formatBytes(plan.bytesFor(platform, arch))}；'
                '勾选要执行的项。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: <Widget>[
                    for (final definition in plan.ordered)
                      _buildPlanTile(
                        context,
                        plan,
                        definition,
                        selected,
                        setSheetState,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: <Widget>[
                  TextButton(
                    onPressed: () => setSheetState(() {
                      selected
                        ..clear()
                        ..addAll(
                          <AppDefinition>[
                            ...plan.toInstall,
                            ...plan.toUpgrade,
                          ].map((item) => item.key),
                        );
                    }),
                    child: const Text('全选待装'),
                  ),
                  TextButton(
                    onPressed: () => setSheetState(selected.clear),
                    child: const Text('清空'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => Navigator.of(sheetContext).pop(selected),
                    child: Text('安装 ${selected.length} 项'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Widget _buildPlanTile(
  BuildContext context,
  InstallPlan plan,
  AppDefinition definition,
  Set<String> selected,
  StateSetter setSheetState,
) {
  final scheme = Theme.of(context).colorScheme;
  final actionable =
      plan.toInstall.contains(definition) ||
      plan.toUpgrade.contains(definition);
  final status = plan.toKeep.contains(definition)
      ? '保持'
      : plan.toUpgrade.contains(definition)
      ? '升级'
      : '待装';
  return CheckboxListTile(
    value: selected.contains(definition.key),
    onChanged: actionable
        ? (value) => setSheetState(() {
            if (value == true) {
              selected.add(definition.key);
            } else {
              selected.remove(definition.key);
            }
          })
        : null,
    title: Text(
      '${definition.name}  ${definition.key}',
      style: TextStyle(fontSize: AppTextSizes.body),
    ),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '${plan.reasons[definition.key] ?? '—'} · $status',
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (definition.dependencies.isNotEmpty)
          Text(
            '依赖 ${definition.dependencies.map((dep) => dep.key).join('、')}',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
            ),
          ),
      ],
    ),
    isThreeLine: definition.dependencies.isNotEmpty,
  );
}

Future<bool> _executePlan(
  BuildContext context, {
  required AppCenterController controller,
  required InstallPlan plan,
  required Set<String> selected,
}) async {
  final confirmed = await showAppConfirm(
    context,
    title: '确认安装 ${selected.length} 个应用？',
    message:
        '将按依赖顺序下载、校验 sha256 并解压到应用数据目录；'
        '已安装的版本会跳过，失败项不影响其它项。',
    actionLabel: '开始安装',
  );
  if (!confirmed || !context.mounted) {
    return false;
  }
  try {
    final outcomes = await controller.installPlan(
      plan,
      shouldInstall: (definition) => selected.contains(definition.key),
    );
    try {
      await controller.commitOutcomes(outcomes);
    } on Object catch (error, stackTrace) {
      // 装成功了但清单没写回去：不阻断，只提示下次重建可能重复。
      AppLogger.instance.warn(
        'Apps',
        '安装完成但写回 lock 失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!context.mounted) {
      return true;
    }
    final failed = outcomes.where((item) => !item.ok).length;
    if (failed == 0) {
      context.showAppMessage('安装完成，共 ${outcomes.length} 项');
    } else {
      context.showAppError('安装完成，$failed 项失败；详情见运行日志');
    }
    return true;
  } on Object catch (error, stackTrace) {
    AppLogger.instance.error(
      'Apps',
      '执行安装计划失败',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      context.showAppError('安装失败：$error');
    }
    return false;
  }
}
