/// 发布流程里跨客户端共用的只读模型。
library;

/// GitHub 仓库元信息。
final class GitHubRepoInfo {
  const GitHubRepoInfo({
    required this.fullName,
    required this.htmlUrl,
    required this.defaultBranch,
    required this.private,
  });

  final String fullName;
  final String htmlUrl;
  final String defaultBranch;
  final bool private;

  Map<String, Object?> toJson() => <String, Object?>{
    'fullName': fullName,
    'htmlUrl': htmlUrl,
    'defaultBranch': defaultBranch,
    'private': private,
  };
}

/// 一次 Actions run 的可见状态。
final class WorkflowRunInfo {
  const WorkflowRunInfo({
    required this.id,
    required this.name,
    required this.status,
    required this.conclusion,
    required this.headBranch,
    required this.headSha,
    required this.htmlUrl,
    this.createdAt,
  });

  final int id;
  final String name;

  /// `queued` / `in_progress` / `completed`。
  final String status;

  /// `success` / `failure` / `cancelled` / `skipped` / null（未结束）。
  final String? conclusion;
  final String headBranch;
  final String headSha;
  final String htmlUrl;
  final DateTime? createdAt;

  bool get completed => status == 'completed';
  bool get succeeded => completed && conclusion == 'success';

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'status': status,
    'conclusion': conclusion,
    'headBranch': headBranch,
    'headSha': headSha,
    'htmlUrl': htmlUrl,
    'createdAt': createdAt?.toUtc().toIso8601String(),
  };
}

/// Release 里的一个资产。
final class ReleaseAssetInfo {
  const ReleaseAssetInfo({
    required this.name,
    required this.size,
    required this.apiUrl,
    required this.browserUrl,
  });

  final String name;
  final int size;

  /// API 下载地址（私有仓库必须走它，带 `Accept: application/octet-stream`）。
  final String apiUrl;
  final String browserUrl;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'size': size,
    'apiUrl': apiUrl,
    'browserUrl': browserUrl,
  };
}

/// 一个 tag 对应的 Release。
final class GitHubReleaseInfo {
  const GitHubReleaseInfo({
    required this.tagName,
    required this.htmlUrl,
    required this.assets,
  });

  final String tagName;
  final String htmlUrl;
  final List<ReleaseAssetInfo> assets;

  ReleaseAssetInfo? asset(String name) {
    for (final asset in assets) {
      if (asset.name == name) {
        return asset;
      }
    }
    return null;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'tagName': tagName,
    'htmlUrl': htmlUrl,
    'assets': <Object?>[for (final asset in assets) asset.toJson()],
  };
}

/// 市场列表项。
final class MarketPluginSummary {
  const MarketPluginSummary({
    required this.id,
    required this.name,
    required this.description,
    required this.repo,
    required this.version,
    this.changelog = '',
  });

  final String id;
  final String name;
  final String description;
  final String repo;
  final String version;
  final String changelog;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'description': description,
    'repo': repo,
    'version': version,
    if (changelog.isNotEmpty) 'changelog': changelog,
  };
}

/// 市场详情里当前 published 的版本。
final class MarketPluginDetail {
  const MarketPluginDetail({
    required this.id,
    required this.name,
    required this.repo,
    required this.version,
    required this.hostApiVersion,
    required this.uiSchemaVersion,
    required this.publishedAt,
    required this.artifacts,
  });

  final String id;
  final String name;
  final String repo;
  final String version;
  final int hostApiVersion;
  final int uiSchemaVersion;
  final int? publishedAt;
  final List<MarketArtifactInfo> artifacts;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'repo': repo,
    'version': version,
    'hostApiVersion': hostApiVersion,
    'uiSchemaVersion': uiSchemaVersion,
    'publishedAt': publishedAt,
    'artifacts': <Object?>[for (final artifact in artifacts) artifact.toJson()],
  };
}

/// 市场产物（平台 / 架构 / SHA256 / 大小）。
final class MarketArtifactInfo {
  const MarketArtifactInfo({
    required this.platform,
    required this.arch,
    required this.sha256,
    required this.size,
  });

  final String platform;
  final String arch;
  final String sha256;
  final int size;

  String get target => '$platform-$arch';

  Map<String, Object?> toJson() => <String, Object?>{
    'platform': platform,
    'arch': arch,
    'sha256': sha256,
    'size': size,
  };
}

/// `sync` 的结果：一个草稿版本与它的产物。
final class MarketSyncInfo {
  const MarketSyncInfo({
    required this.pluginId,
    required this.version,
    required this.tag,
    required this.status,
    required this.artifacts,
  });

  final String pluginId;
  final String version;
  final String tag;
  final String status;
  final List<MarketArtifactInfo> artifacts;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'tag': tag,
    'status': status,
    'artifacts': <Object?>[for (final artifact in artifacts) artifact.toJson()],
  };
}

/// `resolve` 的结果：当前平台唯一可用的版本与产物。
final class MarketResolveInfo {
  const MarketResolveInfo({
    required this.pluginId,
    required this.version,
    required this.artifact,
  });

  final String pluginId;
  final String version;
  final MarketArtifactInfo artifact;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'artifact': artifact.toJson(),
  };
}

/// Release 校验结论。
final class ReleaseVerification {
  const ReleaseVerification({
    required this.ok,
    required this.issues,
    required this.warnings,
    required this.targets,
    required this.digests,
    this.manifestId,
    this.manifestVersion,
    this.uiValid = false,
  });

  final bool ok;
  final List<String> issues;
  final List<String> warnings;
  final List<String> targets;
  final Map<String, String> digests;
  final String? manifestId;
  final String? manifestVersion;
  final bool uiValid;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    'issues': issues,
    'warnings': warnings,
    'targets': targets,
    'digests': digests,
    'manifestId': manifestId,
    'manifestVersion': manifestVersion,
    'uiValid': uiValid,
  };
}
