/// 插件权限的运行时策略。
///
/// `manifest.permissions` 是插件声明的能力面；这里是宿主执行前的一次统一判定。
/// 只做纯 Dart 判断，不发起任何 IO，方便 `plugin_core` 单测与宿主复用。
///
/// 约定：
/// - 未声明的权限一律拒绝；
/// - `network` 还要求目标主机命中 `manifest.networkHosts` 白名单，并拦截本机/
///   内网/CGNAT 等地址，避免把插件变成内网探针；
/// - `files` / `process` / `native` / `clipboard` 在脚本层没有开放执行 API，
///   脚本调用会被直接拒绝；其中 `files` 仅通过宿主动作 `ui.pick_file` /
///   `ui.save_file` 由用户显式选择路径（不授予任意读写）。
final class PluginPermissionPolicy {
  const PluginPermissionPolicy({
    required this.permissions,
    this.networkHosts = const <String>[],
  });

  /// 声明了但脚本层没有开放执行 API 的权限。
  static const Set<String> declaredOnlyPermissions = <String>{
    'files',
    'vault',
    'library',
    'process',
    'native',
    'clipboard',
    'input.keyboard',
    'audio.output',
    'component.media',
    'component.browser',
  };

  final Set<String> permissions;
  final List<String> networkHosts;

  bool has(String permission) => permissions.contains(permission);

  /// 已声明、但 v1 没有执行器的权限；用于文档/诊断，不阻止插件加载。
  List<String> get declaredOnly => <String>[
    for (final permission in permissions)
      if (declaredOnlyPermissions.contains(permission)) permission,
  ]..sort();

  /// 检查一次网络请求是否可以发出。
  ///
  /// 返回 `null` 表示放行，否则返回稳定的原因码（可直接展示或写日志）。
  String? checkNetworkUri(Uri uri) {
    if (!has('network')) {
      return 'permission_network_missing';
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return 'network_scheme';
    }
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty) {
      return 'network_host_missing';
    }
    if (isBlockedHost(host)) {
      return 'network_private_host';
    }
    if (!matchesNetworkHost(host)) {
      return 'network_host_not_allowed';
    }
    return null;
  }

  /// 主机是否命中 `networkHosts`。
  ///
  /// 支持精确匹配与 `*.example.com` 形式的子域匹配；后者不匹配
  /// `example.com` 本身，避免把主域和子域混为一谈。
  bool matchesNetworkHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) {
      return false;
    }
    for (final raw in networkHosts) {
      final pattern = raw.trim().toLowerCase();
      if (pattern.isEmpty) {
        continue;
      }
      if (pattern.startsWith('*.')) {
        final suffix = pattern.substring(1);
        if (normalized.length > suffix.length && normalized.endsWith(suffix)) {
          return true;
        }
        continue;
      }
      if (normalized == pattern) {
        return true;
      }
    }
    return false;
  }

  /// 是否为不应允许插件访问的地址（本机、内网、链路本地、CGNAT 等）。
  ///
  /// 只是字面量判断，不做 DNS 解析；防不住 DNS rebinding，但能挡住最常见的
  /// SSRF 目标。调用方仍应叠加宿主自己的网络策略。
  static bool isBlockedHost(String host) {
    final value = host.trim().toLowerCase();
    if (value.isEmpty) {
      return true;
    }
    if (value == 'localhost' || value.endsWith('.localhost')) {
      return true;
    }
    if (value.contains(':')) {
      // IPv6：未指定、回环、链路本地、唯一本地地址。
      if (value == '::' || value == '::1') {
        return true;
      }
      if (value.startsWith('fe80:') ||
          value.startsWith('fc') ||
          value.startsWith('fd')) {
        return true;
      }
      return false;
    }
    final parts = value.split('.');
    if (parts.length != 4) {
      return false;
    }
    final octets = <int>[];
    for (final part in parts) {
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) {
        return false;
      }
      octets.add(octet);
    }
    final first = octets[0];
    final second = octets[1];
    if (first == 0 || first == 10 || first == 127) {
      return true;
    }
    if (first == 169 && second == 254) {
      return true;
    }
    if (first == 172 && second >= 16 && second <= 31) {
      return true;
    }
    if (first == 192 && second == 168) {
      return true;
    }
    if (first == 100 && second >= 64 && second <= 127) {
      return true;
    }
    return false;
  }
}

/// `manifest.networkHosts` 里的单个主机模式是否合法。
///
/// 允许 `api.example.com` 与 `*.example.com`；不接受裸 `*`、带 scheme、端口或
/// 路径的值，避免白名单写得看似严格、实际放行过宽。
bool isValidNetworkHostPattern(String value) {
  final raw = value.trim();
  if (raw.isEmpty || raw.length > 253) {
    return false;
  }
  var host = raw.toLowerCase();
  if (host.startsWith('*.')) {
    host = host.substring(2);
  }
  if (host.isEmpty) {
    return false;
  }
  if (host.contains('*') ||
      host.contains('/') ||
      host.contains(':') ||
      host.startsWith('.') ||
      host.endsWith('.')) {
    return false;
  }
  const label = r'[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?';
  return RegExp('^${label}(\\.${label})+\$').hasMatch(host);
}
