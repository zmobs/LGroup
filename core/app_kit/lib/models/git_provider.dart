/// Git 服务商标识：按工程远程地址的域名匹配并在工程列表展示。
///
/// `kGitProviders` 是离线 / 未配对 / 旧服务端时的内置兜底目录；主终端在线时由
/// [GitProviderCatalog] 从服务端拉取管理台维护的目录（域名、启停与顺序）。
library;

class GitProvider {
  const GitProvider({
    required this.id,
    required this.label,
    this.hosts = const <String>[],
    this.enabled = true,
    this.sortOrder = 0,
  });

  final String id;
  final String label;

  /// 匹配域名列表（小写）；兜底标识 `other` 为空。
  final List<String> hosts;
  final bool enabled;
  final int sortOrder;

  bool get isFallback => id == 'other';
}

const GitProvider kFallbackGitProvider = GitProvider(
  id: 'other',
  label: '其他',
  sortOrder: 3,
);

const List<GitProvider> kGitProviders = <GitProvider>[
  GitProvider(id: 'github', label: 'GitHub', hosts: <String>['github.com']),
  GitProvider(id: 'gitee', label: 'Gitee', hosts: <String>['gitee.com']),
  GitProvider(id: 'gitlab', label: 'GitLab', hosts: <String>['gitlab.com']),
  GitProvider(id: 'other', label: '其他', sortOrder: 3),
];

/// 从远程地址里取出小写主机名，支持 https / ssh / scp 形式；无法识别返回空串。
String gitHostFromRemoteUrl(String remoteUrl) {
  var value = remoteUrl.trim();
  if (value.isEmpty) {
    return '';
  }
  if (value.contains('://')) {
    final uri = Uri.tryParse(value);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host.toLowerCase();
    }
    value = value.replaceFirst(RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://'), '');
  }
  // scp 风格：git@github.com:group/repo.git
  final at = value.lastIndexOf('@');
  if (at >= 0) {
    value = value.substring(at + 1);
  }
  final slash = value.indexOf('/');
  if (slash >= 0) {
    value = value.substring(0, slash);
  }
  final colon = value.indexOf(':');
  if (colon >= 0) {
    value = value.substring(0, colon);
  }
  final host = value.trim().toLowerCase();
  if (host.isEmpty || host.contains(' ')) {
    return '';
  }
  return host;
}

/// 解析工程使用的服务商标识；没有可识别远程地址时返回 null。
///
/// 命中规则：启用且配置了域名的服务商按顺序匹配，域名完全相同或为其子域名；
/// 都未命中时回退到 `other`（即使它被停用也保留兜底名称）。
GitProvider? resolveGitProviderForRemote(
  List<GitProvider> providers,
  String remoteUrl,
) {
  final host = gitHostFromRemoteUrl(remoteUrl);
  if (host.isEmpty) {
    return null;
  }
  for (final provider in providers) {
    if (!provider.enabled || provider.isFallback) {
      continue;
    }
    for (final rawPattern in provider.hosts) {
      final pattern = rawPattern.trim().toLowerCase();
      if (pattern.isEmpty) {
        continue;
      }
      if (host == pattern || host.endsWith('.$pattern')) {
        return provider;
      }
    }
  }
  for (final provider in providers) {
    if (provider.isFallback) {
      return provider;
    }
  }
  return kFallbackGitProvider;
}
