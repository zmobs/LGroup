import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_colors.dart';
import '../core/formatters.dart';
import '../core/git_colors.dart';
import '../models/git_commit.dart';
import '../models/git_status.dart';
import '../services/git_status_service.dart';
import '../core/design_tokens.dart';

class CommitDetailDialog extends StatefulWidget {
  const CommitDetailDialog({
    super.key,
    required this.service,
    required this.projectPath,
    required this.commit,
  });

  final GitStatusService service;
  final String projectPath;
  final GitCommit commit;

  @override
  State<CommitDetailDialog> createState() => _CommitDetailDialogState();
}

class _CommitDetailDialogState extends State<CommitDetailDialog> {
  late final Future<List<GitCommitFile>?> _files = widget.service
      .readCommitFiles(widget.projectPath, widget.commit.hash);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final commit = widget.commit;
    final date = commit.authoredAt == null
        ? ''
        : formatDateTime(commit.authoredAt!);

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.commit_rounded, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '提交 ${commit.shortHash}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: AppTextSizes.titleLarge,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildMeta(
                  scheme,
                  '作者',
                  '${commit.authorName} <${commit.authorEmail}>',
                ),
                if (date.isNotEmpty) _buildMeta(scheme, '时间', date),
                _buildMeta(scheme, '哈希', commit.hash),
                if (commit.parents.isNotEmpty)
                  _buildMeta(
                    scheme,
                    '父提交',
                    commit.parents
                        .map(
                          (hash) =>
                              hash.length > 7 ? hash.substring(0, 7) : hash,
                        )
                        .join('  '),
                  ),
                const SizedBox(height: 14),
                _buildMessage(scheme, commit.fullMessage),
                const SizedBox(height: 16),
                Text(
                  '改动文件',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                FutureBuilder<List<GitCommitFile>?>(
                  future: _files,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '正在读取改动文件…',
                              style: TextStyle(
                                fontSize: AppTextSizes.small,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    final files = snapshot.data;
                    if (files == null) {
                      return Text(
                        '无法读取改动文件。',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      );
                    }
                    if (files.isEmpty) {
                      return Text(
                        '这次提交没有文件改动。',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      );
                    }

                    return Column(
                      children: [
                        for (final file in files)
                          _buildCommitFileRow(scheme, file),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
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

  Widget _buildMeta(ColorScheme scheme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 52,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(ColorScheme scheme, String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        message,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          height: 1.6,
          fontFamily: 'Consolas',
          fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI'],
          color: scheme.onSurface,
        ),
      ),
    );
  }

  Future<void> _showCommitFileDiff(GitCommitFile file) async {
    await showDialog<void>(
      context: context,
      builder: (_) => DiffDialog(
        title: p.posix.basename(file.path),
        subtitle: '提交 ${widget.commit.shortHash} 中的改动',
        diff: widget.service.readCommitDiff(
          widget.projectPath,
          widget.commit.hash,
          file.path,
        ),
      ),
    );
  }

  Widget _buildCommitFileRow(ColorScheme scheme, GitCommitFile file) {
    final color = gitStateColor(scheme, file.state);

    return InkWell(
      onTap: () => unawaited(_showCommitFileDiff(file)),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          children: [
            Container(
              width: 17,
              height: 17,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                file.state.badge,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    file.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurface,
                    ),
                  ),
                  if (file.originalPath != null)
                    Text(
                      '来自 ${file.originalPath}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}

class WorkspaceMenuItem extends StatelessWidget {
  const WorkspaceMenuItem({super.key, required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 10),
        Text(label),
      ],
    );
  }
}

class CommitRow extends StatelessWidget {
  const CommitRow({super.key, required this.commit, required this.onTap});

  final GitCommit commit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final date = commit.authoredAt == null
        ? ''
        : formatDateTime(commit.authoredAt!);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    commit.shortHash,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      fontFamily: 'Consolas',
                      fontFamilyFallback: const ['Microsoft YaHei'],
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (commit.isMerge) ...[
                  const SizedBox(width: 5),
                  Icon(
                    Icons.call_split_rounded,
                    size: 12,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ],
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    commit.subject,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              date.isEmpty ? commit.authorName : '${commit.authorName} · $date',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DiffDialog extends StatelessWidget {
  const DiffDialog({
    super.key,
    required this.title,
    required this.subtitle,
    required this.diff,
  });

  final String title;
  final String subtitle;
  final Future<String?> diff;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.sizeOf(context);
    final width = media.width < 960 ? media.width * 0.85 : 900.0;
    final height = media.height < 700 ? media.height * 0.72 : 560.0;

    return AlertDialog(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: AppTextSizes.titleLarge,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: FutureBuilder<String?>(
          future: diff,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              );
            }

            final text = snapshot.data;
            if (text == null) {
              return Center(
                child: Text(
                  '无法读取差异。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              );
            }
            if (text.trim().isEmpty) {
              return Center(
                child: Text(
                  '没有可显示的差异（可能只是模式或空白变化）。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              );
            }

            return Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(14),
                child: SelectionArea(child: _DiffText(text: text)),
              ),
            );
          },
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

class _DiffText extends StatelessWidget {
  const _DiffText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final addColor = AppColors.success(scheme);
    final deleteColor = AppColors.danger(scheme);
    final hintColor = scheme.onSurfaceVariant.withValues(alpha: 0.6);

    final lines = text.split('\n');
    final spans = <TextSpan>[];
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      late final Color color;
      var fontWeight = FontWeight.w400;

      if (line.startsWith('+++') || line.startsWith('---')) {
        color = scheme.onSurfaceVariant;
        fontWeight = FontWeight.w600;
      } else if (line.startsWith('diff --git') ||
          line.startsWith('index ') ||
          line.startsWith('new file mode') ||
          line.startsWith('deleted file mode') ||
          line.startsWith('similarity index') ||
          line.startsWith('rename from') ||
          line.startsWith('rename to')) {
        color = scheme.onSurfaceVariant;
      } else if (line.startsWith('@@')) {
        color = scheme.tertiary;
        fontWeight = FontWeight.w600;
      } else if (line.startsWith('+')) {
        color = addColor;
      } else if (line.startsWith('-')) {
        color = deleteColor;
      } else if (line.startsWith(r'\ No newline')) {
        color = hintColor;
      } else {
        color = scheme.onSurface;
      }

      spans.add(
        TextSpan(
          text: line,
          style: TextStyle(color: color, fontWeight: fontWeight),
        ),
      );
      if (index != lines.length - 1) {
        spans.add(const TextSpan(text: '\n'));
      }
    }

    return Text.rich(
      TextSpan(children: spans),
      style: TextStyle(
        fontSize: AppTextSizes.body,
        height: 1.55,
        fontFamily: 'Consolas',
        fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI'],
        color: scheme.onSurface,
      ),
    );
  }
}

class FileHistoryDialog extends StatefulWidget {
  const FileHistoryDialog({
    super.key,
    required this.service,
    required this.projectPath,
    required this.filePath,
    required this.fileName,
  });

  final GitStatusService service;
  final String projectPath;
  final String filePath;
  final String fileName;

  @override
  State<FileHistoryDialog> createState() => _FileHistoryDialogState();
}

class _FileHistoryDialogState extends State<FileHistoryDialog> {
  late final Future<GitHistory?> _history = widget.service.readFileHistory(
    widget.projectPath,
    widget.filePath,
  );

  Future<void> _openCommit(GitCommit commit) async {
    await showDialog<void>(
      context: context,
      builder: (_) => CommitDetailDialog(
        service: widget.service,
        projectPath: widget.projectPath,
        commit: commit,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.history_rounded, size: 20, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '文件历史',
                  style: TextStyle(
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  widget.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 460,
        child: FutureBuilder<GitHistory?>(
          future: _history,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
              );
            }

            final history = snapshot.data;
            if (history == null) {
              return Center(
                child: Text(
                  '无法读取文件历史（可能不在 Git 仓库中）。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              );
            }
            if (history.commits.isEmpty) {
              return Center(
                child: Text(
                  '这个文件还没有提交记录。',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              );
            }

            return Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: history.commits.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 14,
                  endIndent: 14,
                  color: scheme.outlineVariant.withValues(alpha: 0.35),
                ),
                itemBuilder: (context, index) {
                  final commit = history.commits[index];
                  return CommitRow(
                    commit: commit,
                    onTap: () => unawaited(_openCommit(commit)),
                  );
                },
              ),
            );
          },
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
