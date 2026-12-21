enum GitFileState {
  modified,
  added,
  deleted,
  renamed,
  untracked,
  conflicted,
  typeChanged,
}

class GitFileStatus {
  const GitFileStatus({
    required this.path,
    required this.state,
    required this.indexStatus,
    required this.worktreeStatus,
    this.originalPath,
  });

  final String path;
  final GitFileState state;
  final String indexStatus;
  final String worktreeStatus;
  final String? originalPath;

  String get badge => state.badge;

  String get label => state.label;
}

extension GitFileStateDisplay on GitFileState {
  String get badge {
    return switch (this) {
      GitFileState.modified => 'M',
      GitFileState.added => 'A',
      GitFileState.deleted => 'D',
      GitFileState.renamed => 'R',
      GitFileState.untracked => 'U',
      GitFileState.conflicted => '!',
      GitFileState.typeChanged => 'T',
    };
  }

  String get label {
    return switch (this) {
      GitFileState.modified => '已修改',
      GitFileState.added => '已添加',
      GitFileState.deleted => '已删除',
      GitFileState.renamed => '已重命名',
      GitFileState.untracked => '未跟踪',
      GitFileState.conflicted => '有冲突',
      GitFileState.typeChanged => '类型变更',
    };
  }
}

class GitStatus {
  const GitStatus({
    required this.rootPath,
    required this.branch,
    required this.detached,
    required this.hasCommits,
    required this.upstream,
    required this.ahead,
    required this.behind,
    required this.files,
    required this.changedDirectories,
  });

  final String rootPath;
  final String branch;
  final bool detached;
  final bool hasCommits;
  final String? upstream;
  final int ahead;
  final int behind;

  /// Keyed by lowercase relative path using `/` separators.
  final Map<String, GitFileStatus> files;

  /// Lowercase relative directory paths (including '') that contain changes.
  final Set<String> changedDirectories;

  String get branchLabel => detached ? 'HEAD（分离）' : branch;

  int get changedCount => files.length;

  bool get isDirty => files.isNotEmpty;

  /// 是否有可以推送到远程的内容。
  ///
  /// 只有领先上游的提交才需要推送；未设置上游时无法通过
  /// `git status` 判断，此时仍允许推送，首次推送会建立跟踪关系。
  bool get canPush =>
      !detached && hasCommits && (ahead > 0 || upstream == null);

  int get stagedCount => files.values
      .where((file) => file.indexStatus != '.' && file.indexStatus != '?')
      .length;

  int get unstagedCount => files.values
      .where(
        (file) =>
            file.worktreeStatus != '.' &&
            file.worktreeStatus != '?' &&
            file.state != GitFileState.untracked,
      )
      .length;

  int countOf(GitFileState state) =>
      files.values.where((file) => file.state == state).length;

  int get untrackedCount => countOf(GitFileState.untracked);

  int get conflictedCount => countOf(GitFileState.conflicted);

  GitFileStatus? fileStatus(String relativePath) =>
      files[_normalizePath(relativePath)];

  bool directoryHasChanges(String relativePath) {
    return changedDirectories.contains(_normalizeDirectory(relativePath));
  }

  static String _normalizePath(String path) =>
      path.replaceAll('\\', '/').toLowerCase();

  static String _normalizeDirectory(String path) {
    var normalized = path.replaceAll('\\', '/');
    while (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized.toLowerCase();
  }
}
