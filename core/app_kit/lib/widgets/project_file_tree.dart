import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../models/git_status.dart';
import '../services/project_file_service.dart';
import 'git_file_badge.dart';

class ProjectFileTree extends StatelessWidget {
  const ProjectFileTree({
    super.key,
    required this.rootPath,
    required this.children,
    required this.expanded,
    required this.loadingDirectories,
    required this.failedDirectories,
    required this.selectedFile,
    required this.gitStatus,
    required this.loading,
    required this.error,
    this.relativePath,
    this.emptyText = '工程目录为空',
    required this.onReload,
    required this.onToggleDirectory,
    required this.onOpenFile,
    required this.onShowFileMenu,
  });

  final String rootPath;
  final Map<String, List<ProjectFileItem>> children;
  final Set<String> expanded;
  final Set<String> loadingDirectories;
  final Set<String> failedDirectories;
  final String? selectedFile;
  final GitStatus? gitStatus;
  final bool loading;
  final String? error;

  /// 相对根目录的路径，仅用于 Git 状态匹配；为空时按原始路径处理。
  final String Function(String path)? relativePath;

  /// 目录为空时的占位文案（工程页与通用文件浏览器共用同一棵树）。
  final String emptyText;

  final VoidCallback onReload;
  final ValueChanged<ProjectFileItem> onToggleDirectory;
  final ValueChanged<ProjectFileItem> onOpenFile;
  final void Function(
    BuildContext context,
    Offset position,
    ProjectFileItem item,
  )
  onShowFileMenu;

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
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.folder_off_outlined, size: 32, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: onReload,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }

    final rows = _buildRows(context, rootPath, 0, scheme);
    if (rows.isEmpty) {
      return Center(
        child: Text(
          emptyText,
          style: TextStyle(
            fontSize: AppTextSizes.body,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: rows,
    );
  }

  List<Widget> _buildRows(
    BuildContext context,
    String directoryPath,
    int depth,
    ColorScheme scheme,
  ) {
    final items = children[directoryPath];
    if (items == null) {
      if (failedDirectories.contains(directoryPath)) {
        return [_buildDirectoryMessageRow(depth, '无法读取此目录', scheme)];
      }
      return [_buildDirectoryLoadingRow(depth, scheme)];
    }

    final rows = <Widget>[];
    for (final item in items) {
      if (item.isDirectory) {
        rows.add(_buildDirectoryRow(context, item, depth, scheme));
        if (expanded.contains(item.path)) {
          rows.addAll(_buildRows(context, item.path, depth + 1, scheme));
        }
      } else {
        rows.add(_buildFileRow(context, item, depth, scheme));
      }
    }
    return rows;
  }

  String _relative(String path) => relativePath?.call(path) ?? path;

  Widget _buildDirectoryRow(
    BuildContext context,
    ProjectFileItem item,
    int depth,
    ColorScheme scheme,
  ) {
    final isExpanded = expanded.contains(item.path);
    final isLoading = loadingDirectories.contains(item.path);

    return GestureDetector(
      onSecondaryTapDown: (details) =>
          onShowFileMenu(context, details.globalPosition, item),
      child: InkWell(
        onTap: () => onToggleDirectory(item),
        child: Padding(
          padding: EdgeInsets.fromLTRB(8 + depth * 14.0, 6, 10, 6),
          child: Row(
            children: [
              Icon(
                isExpanded
                    ? Icons.keyboard_arrow_down_rounded
                    : Icons.keyboard_arrow_right_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 2),
              Icon(
                isExpanded ? Icons.folder_open_rounded : Icons.folder_outlined,
                size: 16,
                color: scheme.primary.withValues(alpha: 0.8),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (gitStatus?.directoryHasChanges(_relative(item.path)) ??
                  false) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: scheme.tertiary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (isLoading)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFileRow(
    BuildContext context,
    ProjectFileItem item,
    int depth,
    ColorScheme scheme,
  ) {
    final isSelected = selectedFile == item.path;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.8);
    final gitFile = gitStatus?.fileStatus(_relative(item.path));

    return GestureDetector(
      onSecondaryTapDown: (details) =>
          onShowFileMenu(context, details.globalPosition, item),
      child: Material(
        color: isSelected
            ? scheme.primary.withValues(alpha: 0.1)
            : Colors.transparent,
        child: InkWell(
          onTap: () => onOpenFile(item),
          child: Padding(
            padding: EdgeInsets.fromLTRB(8 + depth * 14.0, 6, 10, 6),
            child: Row(
              children: [
                const SizedBox(width: 18),
                Icon(
                  attachmentIconFor(item.name),
                  size: 16,
                  color: isSelected ? scheme.primary : muted,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: isSelected ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                ),
                if (gitFile != null) ...[
                  const SizedBox(width: 6),
                  GitFileBadge(status: gitFile),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDirectoryLoadingRow(int depth, ColorScheme scheme) {
    return Padding(
      padding: EdgeInsets.fromLTRB(26 + depth * 14.0, 7, 10, 7),
      child: Row(
        children: [
          SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.6,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '加载中…',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDirectoryMessageRow(
    int depth,
    String message,
    ColorScheme scheme,
  ) {
    return Padding(
      padding: EdgeInsets.fromLTRB(26 + depth * 14.0, 7, 10, 7),
      child: Text(
        message,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
      ),
    );
  }
}
