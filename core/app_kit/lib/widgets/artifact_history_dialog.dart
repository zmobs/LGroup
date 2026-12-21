import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_colors.dart';
import '../core/artifact_resolver.dart';
import '../core/design_tokens.dart';
import '../models/build_record.dart';

/// 展示某个应用、某个打包类型的历史：先按构建批次列出，再补上未记录构建
/// 信息的更早产物，允许直接打开旧版本客户端。
Future<void> showArtifactHistoryDialog(
  BuildContext context, {
  required String appName,
  required String buildLabel,
  required List<ArtifactInfo> artifacts,
  List<BuildRecord> builds = const <BuildRecord>[],
  required Future<void> Function(String path) onOpen,
  required Future<void> Function(String path) onReveal,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ArtifactHistoryDialog(
      appName: appName,
      buildLabel: buildLabel,
      artifacts: artifacts,
      builds: builds,
      onOpen: onOpen,
      onReveal: onReveal,
    ),
  );
}

class ArtifactHistoryDialog extends StatelessWidget {
  const ArtifactHistoryDialog({
    super.key,
    required this.appName,
    required this.buildLabel,
    required this.artifacts,
    this.builds = const <BuildRecord>[],
    required this.onOpen,
    required this.onReveal,
  });

  final String appName;
  final String buildLabel;
  final List<ArtifactInfo> artifacts;

  /// 已记录构建批次（新的在前）；与 [artifacts] 不重复。
  final List<BuildRecord> builds;
  final Future<void> Function(String path) onOpen;
  final Future<void> Function(String path) onReveal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('历史产物 · $appName · $buildLabel'),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '按生成时间从新到旧排列。旧版本客户端仍然可用，无需重新打包。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (builds.isEmpty && artifacts.isEmpty)
              Container(
                padding: const EdgeInsets.all(AppSpacing.lg),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                ),
                child: Text(
                  '没有找到产物，请检查编辑里的产物路径配置，或先打包一次。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (builds.isNotEmpty) ...[
                      const _SectionTitle('构建记录'),
                      for (var index = 0; index < builds.length; index++) ...[
                        if (index > 0) const SizedBox(height: AppSpacing.xs),
                        _BuildTile(
                          record: builds[index],
                          isLatest: index == 0,
                          onOpen: onOpen,
                          onReveal: onReveal,
                        ),
                      ],
                    ],
                    if (artifacts.isNotEmpty) ...[
                      if (builds.isNotEmpty)
                        const SizedBox(height: AppSpacing.sm),
                      const _SectionTitle('更早的产物'),
                      for (
                        var index = 0;
                        index < artifacts.length;
                        index++
                      ) ...[
                        if (index > 0) const SizedBox(height: AppSpacing.xs),
                        _ArtifactTile(
                          artifact: artifacts[index],
                          isLatest: false,
                          onOpen: () => onOpen(artifacts[index].path),
                          onReveal: () => onReveal(artifacts[index].path),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w700,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 一次构建批次：时间、源码依据（commit / 指纹版本）、脏标记与产物文件。
class _BuildTile extends StatelessWidget {
  const _BuildTile({
    required this.record,
    required this.isLatest,
    required this.onOpen,
    required this.onReveal,
  });

  final BuildRecord record;
  final bool isLatest;
  final Future<void> Function(String path) onOpen;
  final Future<void> Function(String path) onReveal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.history_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _formatTime(record.finishedDateTime),
                  style: const TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (isLatest) _chip('最新', scheme.primary),
              if (record.dirty) ...[
                const SizedBox(width: 4),
                _chip('含未提交改动', AppColors.warning(scheme)),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            _basisLabel(record),
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
          for (final artifact in record.artifacts) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.basename(artifact.path),
                        style: const TextStyle(fontSize: AppTextSizes.body),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        artifact.path,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '打开此版本',
                  onPressed: () => unawaited(onOpen(artifact.path)),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  tooltip: '在资源管理器中定位',
                  onPressed: () => unawaited(onReveal(artifact.path)),
                  icon: const Icon(Icons.folder_open_outlined, size: 17),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _basisLabel(BuildRecord record) {
    final parts = <String>[];
    if (record.commit.isNotEmpty) {
      parts.add('commit ${record.commit}');
    } else if (record.tree.isNotEmpty) {
      parts.add('tree ${_short(record.tree)}');
    }
    if (record.fingerprintVersion > 0) {
      parts.add('指纹 v${record.fingerprintVersion}');
    }
    if (record.fingerprintVersion == 0) {
      parts.add('旧记录，缺少源码依据');
    }
    return parts.isEmpty ? '未记录源码信息' : parts.join(' · ');
  }

  String _short(String value) =>
      value.length <= 8 ? value : value.substring(0, 8);

  Widget _chip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadii.xs),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: AppTextSizes.caption, color: color),
      ),
    );
  }
}

class _ArtifactTile extends StatelessWidget {
  const _ArtifactTile({
    required this.artifact,
    required this.isLatest,
    required this.onOpen,
    required this.onReveal,
  });

  final ArtifactInfo artifact;
  final bool isLatest;
  final Future<void> Function() onOpen;
  final Future<void> Function() onReveal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Row(
        children: [
          Icon(Icons.folder_zip_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        p.basename(artifact.path),
                        style: const TextStyle(
                          fontSize: AppTextSizes.body,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (isLatest)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(AppRadii.xs),
                        ),
                        child: Text(
                          '最新',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  _formatTime(artifact.modified),
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                Text(
                  artifact.path,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '打开此版本',
            onPressed: () => unawaited(onOpen()),
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            visualDensity: VisualDensity.compact,
          ),
          IconButton(
            tooltip: '在资源管理器中定位',
            onPressed: () => unawaited(onReveal()),
            icon: const Icon(Icons.folder_open_outlined, size: 17),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}
