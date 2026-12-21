import 'package:flutter/material.dart';

import '../models/git_commit.dart';
import 'project_sidebar_message.dart';
import 'project_workspace_dialogs.dart';

class ProjectHistoryList extends StatelessWidget {
  const ProjectHistoryList({
    super.key,
    required this.loading,
    required this.error,
    required this.commits,
    required this.onReload,
    required this.onOpenCommit,
  });

  final bool loading;
  final String? error;
  final List<GitCommit>? commits;
  final VoidCallback onReload;
  final ValueChanged<GitCommit> onOpenCommit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (loading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }

    final error = this.error;
    if (error != null) {
      return ProjectSidebarMessage(
        icon: Icons.history_toggle_off_rounded,
        title: '无法读取提交历史',
        message: error,
        action: OutlinedButton.icon(
          onPressed: onReload,
          icon: const Icon(Icons.refresh_rounded, size: 17),
          label: const Text('重试'),
        ),
      );
    }

    final commits = this.commits;
    if (commits == null) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }

    if (commits.isEmpty) {
      return const ProjectSidebarMessage(
        icon: Icons.history_rounded,
        title: '暂无提交记录',
        message: '仓库还没有任何提交。',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: commits.length,
      separatorBuilder: (_, _) => Divider(
        height: 1,
        indent: 14,
        endIndent: 14,
        color: scheme.outlineVariant.withValues(alpha: 0.35),
      ),
      itemBuilder: (context, index) => CommitRow(
        commit: commits[index],
        onTap: () => onOpenCommit(commits[index]),
      ),
    );
  }
}
