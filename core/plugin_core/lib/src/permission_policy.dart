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
    'vault.store',
    'vault.key',
    'library',
    'library.shared',
    'process',
    'native',
    'clipboard',
    'input.keyboard',
    'audio.output',
    'component.media',
    'component.browser',
    'satellite',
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

/// 权限对用户展示时的风险分级。
enum PluginPermissionTier { standard, sensitive }

/// 权限的展示元数据：安装/更新确认框、市场详情与诊断共用。
final class PluginPermissionInfo {
  const PluginPermissionInfo({
    required this.id,
    required this.label,
    required this.description,
    this.tier = PluginPermissionTier.standard,
  });

  final String id;
  final String label;
  final String description;
  final PluginPermissionTier tier;

  bool get sensitive => tier == PluginPermissionTier.sensitive;
}

/// 每个声明权限的中文说明；新增权限时同步维护。
const Map<String, PluginPermissionInfo> kPluginPermissionCatalog =
    <String, PluginPermissionInfo>{
      'storage': PluginPermissionInfo(
        id: 'storage',
        label: '插件数据存储',
        description: '在本机保存插件自己的数据，按插件隔离，不读取其他插件或宿主数据。',
      ),
      'vault': PluginPermissionInfo(
        id: 'vault',
        label: '保险箱条目',
        description: '读写当前插件名下的保险箱条目；读取密钥项需要用户先解锁保险箱。',
        tier: PluginPermissionTier.sensitive,
      ),
      'vault.store': PluginPermissionInfo(
        id: 'vault.store',
        label: '插件保险箱存储',
        description: '在当前插件专属的保险箱加密空间里读写 key-value 数据；锁箱后不可读。',
        tier: PluginPermissionTier.sensitive,
      ),
      'vault.key': PluginPermissionInfo(
        id: 'vault.key',
        label: '身份依据与签名',
        description: '在当前插件名下生成、列出、删除身份依据并请求宿主签名；私钥永不返回插件。',
        tier: PluginPermissionTier.sensitive,
      ),
      'library': PluginPermissionInfo(
        id: 'library',
        label: '插件私有文件空间',
        description: '宿主编排的资料库存储能力：为当前插件创建唯一沙盒目录，读取、导入、分享、收回和删除本插件自己的条目；私有数据不出现在资料库默认视图。',
      ),
      'library.shared': PluginPermissionInfo(
        id: 'library.shared',
        label: '用户共享的资料库',
        description: '只读访问用户共享的资料库条目与文件夹；其他插件私有沙盒里的条目仍不可见。',
        tier: PluginPermissionTier.sensitive,
      ),
      'network': PluginPermissionInfo(
        id: 'network',
        label: '网络访问',
        description: '发起网络请求；脚本请求只允许 manifest.networkHosts 白名单域名，且拦截本机与内网地址。',
        tier: PluginPermissionTier.sensitive,
      ),
      'clipboard': PluginPermissionInfo(
        id: 'clipboard',
        label: '剪贴板',
        description: '读取或写入系统剪贴板。',
        tier: PluginPermissionTier.sensitive,
      ),
      'process': PluginPermissionInfo(
        id: 'process',
        label: '进程管理',
        description: '查询或结束本机进程。',
        tier: PluginPermissionTier.sensitive,
      ),
      'notifications': PluginPermissionInfo(
        id: 'notifications',
        label: '系统通知',
        description: '通过宿主发送系统通知。',
      ),
      'files': PluginPermissionInfo(
        id: 'files',
        label: '本地文件',
        description: '仅访问用户在文件选择器中明确指定的路径，不授予任意磁盘读写。',
        tier: PluginPermissionTier.sensitive,
      ),
      'native': PluginPermissionInfo(
        id: 'native',
        label: '原生组件',
        description: '运行插件包内的原生 sidecar 进程。',
        tier: PluginPermissionTier.sensitive,
      ),
      'input.keyboard': PluginPermissionInfo(
        id: 'input.keyboard',
        label: '全局键盘输入',
        description: '在插件页打开时读取你在所有程序中输入的按键（包括密码）。',
        tier: PluginPermissionTier.sensitive,
      ),
      'audio.output': PluginPermissionInfo(
        id: 'audio.output',
        label: '音频输出',
        description: '占用本机音频播放输出并播放资料库中的音频条目。',
      ),
      'component.media': PluginPermissionInfo(
        id: 'component.media',
        label: '媒体组件',
        description: '在插件页面中播放音视频或展示媒体。',
      ),
      'component.browser': PluginPermissionInfo(
        id: 'component.browser',
        label: '内置浏览器',
        description: '在插件页面中嵌入内置浏览器访问网页。',
        tier: PluginPermissionTier.sensitive,
      ),
      'satellite': PluginPermissionInfo(
        id: 'satellite',
        label: '分身运行',
        description: '在指定平台的分身上安装受信能力模块；需用户按分身明确同意，root 权限风险更高。',
        tier: PluginPermissionTier.sensitive,
      ),
    };

/// 取权限展示信息；未知权限回退为原始 id，避免界面空白。
PluginPermissionInfo pluginPermissionInfo(String id) {
  final known = kPluginPermissionCatalog[id];
  if (known != null) {
    return known;
  }
  return PluginPermissionInfo(id: id, label: id, description: '未登记的权限声明');
}

/// 脚本桥（不经过宿主动作）直接使用、且只在有 runtime 时生效的权限。
const Set<String> kPluginScriptBridgePermissions = <String>{
  'storage',
  'network',
  'notifications',
};

/// 按调用参数动态触发的权限：仅在 uses 里出现这些动作时，声明才算被使用。
const Map<String, Set<String>> kPluginDynamicPermissionActions =
    <String, Set<String>>{
      'library.shared': <String>{
        'library.status',
        'library.items.list',
        'library.item.get',
        'library.item.import',
        'library.item.resolve',
        'library.folders.list',
        'library.item.metadata',
        'audio.playback.play',
      },
    };
