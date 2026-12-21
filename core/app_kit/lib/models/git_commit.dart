import 'git_status.dart';

class GitCommit {
  const GitCommit({
    required this.hash,
    required this.shortHash,
    required this.authorName,
    required this.authorEmail,
    required this.authoredAt,
    required this.parents,
    required this.subject,
    required this.body,
  });

  final String hash;
  final String shortHash;
  final String authorName;
  final String authorEmail;
  final DateTime? authoredAt;
  final List<String> parents;
  final String subject;
  final String body;

  bool get isMerge => parents.length > 1;

  String get fullMessage {
    final trimmed = body.trim();
    return trimmed.isEmpty ? subject : '$subject\n\n$trimmed';
  }
}

class GitCommitFile {
  const GitCommitFile({
    required this.path,
    required this.state,
    this.originalPath,
  });

  final String path;
  final GitFileState state;
  final String? originalPath;
}

class GitHistory {
  const GitHistory({required this.rootPath, required this.commits});

  final String rootPath;
  final List<GitCommit> commits;
}
