import 'dart:io';

import '../../models/project_capability.dart';
import '../../models/project_memory.dart';
import '../../models/project_record.dart';

/// 不依赖大模型的「工程记忆」派生：只看能力清单与本机执行状态。
///
/// 产出都是 `source=derived`，id 稳定（`d_...`），由
/// [ProjectMemoryStore.replaceDerived] 整体替换；清单里删掉的环境 / 能力会自动
/// 失效，用户手写的 `explicit` 条目不受影响。
///
/// 这里刻意不调 LLM：规则结果可解释、免成本，而且是「操作步骤」最可靠的来源。
class ProjectMemoryDeriver {
  const ProjectMemoryDeriver();

  List<ProjectMemoryEntry> derive({
    required ProjectCapabilities capabilities,
    required ProjectRecord? record,
    required String platform,
    DateTime? now,
  }) {
    if (capabilities.items.isEmpty &&
        capabilities.build == null &&
        capabilities.deployment == null) {
      return const <ProjectMemoryEntry>[];
    }
    final at = now ?? DateTime.now();
    final entries = <ProjectMemoryEntry>[];

    void add({
      required String id,
      required String text,
      required ProjectMemoryKind kind,
    }) {
      final value = text.trim();
      if (value.isEmpty) {
        return;
      }
      entries.add(
        ProjectMemoryEntry(
          id: id,
          text: value.length > ProjectMemoryEntry.maxTextLength
              ? value.substring(0, ProjectMemoryEntry.maxTextLength)
              : value,
          kind: kind,
          source: ProjectMemorySource.derived,
          platform: platform,
          updatedAt: at,
          createdAt: at,
        ),
      );
    }

    final build = capabilities.build;
    if (build != null && build.isNotEmpty) {
      final defaultName = build.defaultEnvironment;
      final defaultEnv = build.defaultEnv;
      if (defaultName.isNotEmpty) {
        final label = defaultEnv?.label.trim() ?? '';
        add(
          id: 'd_build_default_$platform',
          kind: ProjectMemoryKind.preference,
          text: label.isEmpty
              ? '默认构建环境：$defaultName'
              : '默认构建环境：$defaultName（$label）',
        );
      }
      for (final environment in build.environments.values) {
        final state = record?.buildState(stateKey: 'build.${environment.name}');
        if (state?.completedAt == null) {
          continue;
        }
        final completed = DateTime.fromMillisecondsSinceEpoch(
          state!.completedAt!,
        );
        add(
          id: 'd_build_${_slug(environment.name)}_$platform',
          kind: ProjectMemoryKind.step,
          text:
              '构建环境 ${environment.name} 上次成功：'
              '${_formatDate(completed)}',
        );
      }
    }

    for (final item in capabilities.items) {
      final name = item.title;
      switch (item.kind) {
        case CapabilityKind.run:
          final url = item.url.trim();
          if (item.isLongRunning) {
            add(
              id: 'd_run_${_slug(item.id)}_$platform',
              kind: ProjectMemoryKind.step,
              text: url.isEmpty
                  ? '运行（${item.mode.label}）：$name'
                  : '运行（${item.mode.label}）：$name（打开 $url）',
            );
          } else {
            add(
              id: 'd_run_${_slug(item.id)}_$platform',
              kind: ProjectMemoryKind.step,
              text: '运行入口：$name',
            );
          }
        case CapabilityKind.open:
          final url = item.url.trim();
          add(
            id: 'd_open_${_slug(item.id)}_$platform',
            kind: ProjectMemoryKind.step,
            text: url.isEmpty ? '打开入口：$name' : '打开入口：$url',
          );
        case CapabilityKind.publish:
          add(
            id: 'd_publish_${_slug(item.id)}_$platform',
            kind: ProjectMemoryKind.step,
            text: '手动发布：$name',
          );
        case CapabilityKind.build:
          // 构建走 lifecycle，额外能力里的 build 只在 v1 出现，交给上面的分支。
          break;
      }
    }

    final deployment = capabilities.deployment;
    final verify = deployment?.verify;
    if (verify != null && verify.enabled && verify.url.trim().isNotEmpty) {
      add(
        id: 'd_deploy_verify_$platform',
        kind: ProjectMemoryKind.step,
        text: '部署验证地址：${verify.url.trim()}',
      );
    }
    final manualUrl = capabilities.manualUrl.trim();
    if (manualUrl.isNotEmpty) {
      add(
        id: 'd_deploy_manual_$platform',
        kind: ProjectMemoryKind.step,
        text: '手动部署入口：$manualUrl',
      );
    }

    return entries;
  }

  static String currentPlatform() {
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    if (Platform.isLinux) {
      return 'linux';
    }
    return 'unknown';
  }

  static String _slug(String raw) {
    final value = raw.trim().toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9]+'),
      '_',
    );
    return value.isEmpty ? 'item' : value;
  }

  static String _formatDate(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }
}
