/// 一次成功构建产出的单个文件。
///
/// 记录确切路径而不是只有通配符：运行时优先打开这份记录里的产物，不必再猜
/// 「目录里最新的那个文件」是哪个环境、哪个参数构建出来的。
class BuildArtifact {
  const BuildArtifact({
    required this.path,
    this.size = 0,
    this.modifiedAt,
    this.sha256 = '',
  });

  final String path;
  final int size;

  /// 文件修改时间（毫秒时间戳）。
  final int? modifiedAt;

  /// 文件内容哈希；过大或读取失败时为空串。
  final String sha256;

  Map<String, Object?> toJson() => {
    'path': path,
    'size': size,
    if (modifiedAt != null) 'modifiedAt': modifiedAt,
    if (sha256.isNotEmpty) 'sha256': sha256,
  };

  static BuildArtifact? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final path = raw['path'];
    if (path is! String || path.trim().isEmpty) {
      return null;
    }
    final size = raw['size'];
    final modifiedAt = raw['modifiedAt'];
    final sha256 = raw['sha256'];
    return BuildArtifact(
      path: path.trim(),
      size: size is int ? size : 0,
      modifiedAt: modifiedAt is int ? modifiedAt : null,
      sha256: sha256 is String ? sha256 : '',
    );
  }
}

/// 一次远程构建的可追溯信息；本地构建为 null。
class RemoteBuildRecord {
  const RemoteBuildRecord({
    this.runId = '',
    this.runUrl = '',
    this.commit = '',
    this.conclusion = '',
  });

  final String runId;
  final String runUrl;
  final String commit;
  final String conclusion;

  Map<String, Object?> toJson() => {
    'runId': runId,
    'runUrl': runUrl,
    'commit': commit,
    'conclusion': conclusion,
  };

  static RemoteBuildRecord? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    String text(Object? value) => value is String ? value : '';
    return RemoteBuildRecord(
      runId: text(raw['runId']),
      runUrl: text(raw['runUrl']),
      commit: text(raw['commit']),
      conclusion: text(raw['conclusion']),
    );
  }
}

/// 一次成功构建的本机记录。
///
/// 与工程清单（可提交）和 `recent_projects.json`（只留最新基线）分开存放，
/// 有独立的保留策略：既能回答「这个产物是哪份源码、哪套配置构建的」，也不会
/// 让主记录无限膨胀。
class BuildRecord {
  const BuildRecord({
    required this.projectPath,
    required this.capabilityId,
    required this.finishedAt,
    this.fingerprint = '',
    this.fingerprintVersion = 0,
    this.buildSignature = '',
    this.commit = '',
    this.tree = '',
    this.dirty = false,
    this.artifacts = const <BuildArtifact>[],
    this.remote,
  });

  final String projectPath;

  /// 规范化的构建状态 key，如 `build.debug`。
  final String capabilityId;

  /// 本次构建完成时间（毫秒时间戳）。
  final int finishedAt;

  final String fingerprint;
  final int fingerprintVersion;
  final String buildSignature;

  /// 构建时的 HEAD 短 hash / 内容树，用于事后对账。
  final String commit;
  final String tree;

  /// 构建时工作区是否有未提交改动。
  final bool dirty;

  final List<BuildArtifact> artifacts;

  /// 远程构建信息；本地构建为 null。
  final RemoteBuildRecord? remote;

  bool get hasArtifacts => artifacts.isNotEmpty;

  bool get isRemote => remote != null;

  DateTime get finishedDateTime =>
      DateTime.fromMillisecondsSinceEpoch(finishedAt);

  /// 第一份仍然存在的产物路径；全部丢失时返回 null。
  BuildArtifact? get primaryArtifact =>
      artifacts.isEmpty ? null : artifacts.first;

  Map<String, Object?> toJson() => {
    'projectPath': projectPath,
    'capabilityId': capabilityId,
    'finishedAt': finishedAt,
    'fingerprint': fingerprint,
    'fingerprintVersion': fingerprintVersion,
    'buildSignature': buildSignature,
    'commit': commit,
    'tree': tree,
    'dirty': dirty,
    'artifacts': [for (final artifact in artifacts) artifact.toJson()],
    if (remote != null) 'remote': remote!.toJson(),
  };

  static BuildRecord? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final projectPath = raw['projectPath'];
    final capabilityId = raw['capabilityId'];
    final finishedAt = raw['finishedAt'];
    if (projectPath is! String ||
        projectPath.trim().isEmpty ||
        capabilityId is! String ||
        capabilityId.trim().isEmpty ||
        finishedAt is! int) {
      return null;
    }
    final artifacts = <BuildArtifact>[];
    final rawArtifacts = raw['artifacts'];
    if (rawArtifacts is List) {
      for (final item in rawArtifacts) {
        final artifact = BuildArtifact.fromJson(item);
        if (artifact != null) {
          artifacts.add(artifact);
        }
      }
    }
    final fingerprint = raw['fingerprint'];
    final version = raw['fingerprintVersion'];
    final signature = raw['buildSignature'];
    final commit = raw['commit'];
    final tree = raw['tree'];
    final remote = raw['remote'] == null
        ? null
        : RemoteBuildRecord.fromJson(raw['remote']);
    return BuildRecord(
      projectPath: projectPath.trim(),
      capabilityId: capabilityId.trim(),
      finishedAt: finishedAt,
      fingerprint: fingerprint is String ? fingerprint : '',
      fingerprintVersion: version is int ? version : 0,
      buildSignature: signature is String ? signature : '',
      commit: commit is String ? commit : '',
      tree: tree is String ? tree : '',
      dirty: raw['dirty'] == true,
      artifacts: artifacts,
      remote: remote,
    );
  }
}
