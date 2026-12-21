import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/git_colors.dart';
import '../models/git_status.dart';
import 'project_sidebar_message.dart';
import '../core/design_tokens.dart';

enum ProjectChangeDiffMode { staged, unstaged, untracked }

class ProjectChangesList extends StatelessWidget {
  const ProjectChangesList({
    super.key,
    required this.gitStatus,
    required this.onOpenDiff,
    required this.onShowMenu,
  });

  final GitStatus? gitStatus;
  final void Function(GitFileStatus file, ProjectChangeDiffMode mode)
  onOpenDiff;
  final void Function(
    BuildContext context,
    Offset position,
    GitFileStatus file,
    ProjectChangeDiffMode mode,
  )
  onShowMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final git = gitStatus;
    if (git == null) {
      return const ProjectSidebarMessage(
        icon: Icons.commit_rounded,
        title: '当前目录不是 Git 仓库',
        message: '在工程目录中初始化 Git 仓库后，这里会显示工作区的修改。',
      );
    }

    final files = git.files.values.toList()
      ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    if (files.isEmpty) {
      return const ProjectSidebarMessage(
        icon: Icons.check_circle_outline_rounded,
        title: '工作区干净',
        message: '没有未提交的修改。',
      );
    }

    final conflicted = files
        .where((file) => file.state == GitFileState.conflicted)
        .toList();
    final staged = files.where(_isStaged).toList();
    final unstaged = files.where(_isUnstaged).toList();
    final untracked = files
        .where((file) => file.state == GitFileState.untracked)
        .toList();

    return ListView(
      padding: const EdgeInsets.only(top: 2, bottom: 10),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
          child: Text(
            '${git.changedCount} 个文件有更改',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ),
        if (conflicted.isNotEmpty)
          ..._buildSection(
            context,
            scheme,
            '冲突',
            conflicted,
            mode: ProjectChangeDiffMode.unstaged,
            color: scheme.error,
          ),
        if (staged.isNotEmpty)
          ..._buildSection(
            context,
            scheme,
            '已暂存',
            staged,
            mode: ProjectChangeDiffMode.staged,
          ),
        if (unstaged.isNotEmpty)
          ..._buildSection(
            context,
            scheme,
            '未暂存',
            unstaged,
            mode: ProjectChangeDiffMode.unstaged,
          ),
        if (untracked.isNotEmpty)
          ..._buildSection(
            context,
            scheme,
            '未跟踪',
            untracked,
            mode: ProjectChangeDiffMode.untracked,
          ),
      ],
    );
  }

  List<Widget> _buildSection(
    BuildContext context,
    ColorScheme scheme,
    String title,
    List<GitFileStatus> files, {
    required ProjectChangeDiffMode mode,
    Color? color,
  }) {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        child: Row(
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                color: color ?? scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${files.length}',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
      for (final file in files) _buildRow(context, scheme, file, mode),
    ];
  }

  Widget _buildRow(
    BuildContext context,
    ColorScheme scheme,
    GitFileStatus file,
    ProjectChangeDiffMode mode,
  ) {
    final color = gitStateColor(scheme, file.state);
    final name = p.posix.basename(file.path);
    final directory = p.posix.dirname(file.path);

    return GestureDetector(
      onSecondaryTapDown: (details) =>
          onShowMenu(context, details.globalPosition, file, mode),
      child: InkWell(
        onTap: () => onOpenDiff(file, mode),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 5, 12, 5),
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
                  file.badge,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: file.path,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (directory.isNotEmpty && directory != '.')
                        Text(
                          directory,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

bool _isStaged(GitFileStatus file) =>
    file.state != GitFileState.conflicted &&
    file.indexStatus != '.' &&
    file.indexStatus != '?' &&
    file.indexStatus != ' ';

bool _isUnstaged(GitFileStatus file) =>
    file.state != GitFileState.conflicted &&
    file.state != GitFileState.untracked &&
    file.worktreeStatus != '.' &&
    file.worktreeStatus != '?' &&
    file.worktreeStatus != ' ';
