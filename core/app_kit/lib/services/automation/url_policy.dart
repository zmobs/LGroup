import 'dart:io';

/// URL 不在任务允许的范围内。
class UrlPolicyException implements Exception {
  const UrlPolicyException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

/// 任务级 URL 白名单与私网地址判定。
///
/// 只管「这个地址能不能访问」，不负责发请求；DNS 解析后的二次校验由
/// `TaskApiHost` 在真正请求前完成。
class UrlPolicy {
  UrlPolicy({
    required this.allowedHosts,
    this.allowSubdomains = true,
    this.maxUrlLength = 2048,
  });

  /// 允许的主机。支持精确主机 `example.com` 与通配 `*.example.com`。
  final Set<String> allowedHosts;

  /// 精确主机是否同时允许其子域。
  final bool allowSubdomains;

  final int maxUrlLength;

  /// 校验失败时返回可展示的原因；通过返回 null。
  String? validate(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return '只允许 http/https 地址';
    }
    if (uri.host.isEmpty) {
      return 'URL 缺少主机名';
    }
    if (uri.userInfo.isNotEmpty) {
      return '不允许在 URL 中携带凭据';
    }
    if (uri.toString().length > maxUrlLength) {
      return 'URL 超过 $maxUrlLength 个字符';
    }
    if (!allowsHost(uri.host)) {
      return '主机不在任务白名单内：${uri.host}';
    }
    final literal = InternetAddress.tryParse(uri.host);
    if (literal != null && isPrivateAddress(literal)) {
      return '不允许访问内网或回环地址';
    }
    return null;
  }

  /// 主机是否在白名单内（大小写不敏感，忽略末尾的点）。
  bool allowsHost(String host) {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) {
      return false;
    }
    for (final value in allowedHosts) {
      final entry = _normalizeHost(value);
      if (entry.isEmpty) {
        continue;
      }
      if (entry.startsWith('*.')) {
        final suffix = entry.substring(1);
        if (normalized.endsWith(suffix)) {
          return true;
        }
        continue;
      }
      if (normalized == entry) {
        return true;
      }
      if (allowSubdomains && normalized.endsWith('.$entry')) {
        return true;
      }
    }
    return false;
  }

  static String _normalizeHost(String host) {
    var value = host.trim().toLowerCase();
    while (value.endsWith('.')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// 常见的内网/回环/链路本地/CGNAT 地址。
  static bool isPrivateAddress(InternetAddress address) {
    if (address.isLoopback) {
      return true;
    }
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return _isPrivateIpv4(bytes);
    }
    if (bytes.length != 16) {
      return true;
    }
    // IPv4-mapped IPv6：::ffff:127.0.0.1
    final mapped =
        bytes[0] == 0 &&
        bytes[1] == 0 &&
        bytes[2] == 0 &&
        bytes[3] == 0 &&
        bytes[4] == 0 &&
        bytes[5] == 0 &&
        bytes[6] == 0 &&
        bytes[7] == 0 &&
        bytes[8] == 0 &&
        bytes[9] == 0 &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    if (mapped) {
      return _isPrivateIpv4(bytes.sublist(12));
    }
    // ::
    if (bytes.every((byte) => byte == 0)) {
      return true;
    }
    // ::1
    if (bytes.sublist(0, 15).every((byte) => byte == 0) && bytes[15] == 1) {
      return true;
    }
    // fc00::/7
    if ((bytes[0] & 0xfe) == 0xfc) {
      return true;
    }
    // fe80::/10
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
      return true;
    }
    return false;
  }

  static bool _isPrivateIpv4(List<int> bytes) {
    if (bytes.length != 4) {
      return true;
    }
    final first = bytes[0];
    final second = bytes[1];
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

  /// 常见本机主机名；解析前先挡一层，避免不必要的 DNS 查询。
  static bool isBlockedHostname(String host) {
    final value = _normalizeHost(host);
    return value == 'localhost' ||
        value.endsWith('.localhost') ||
        value == 'localhost.localdomain';
  }
}
