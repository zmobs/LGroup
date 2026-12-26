/// 内置浏览器地址策略：只放行 http/https，拒绝 file/javascript/data 等本地或脚本协议。
final class BrowserUrlPolicy {
  const BrowserUrlPolicy._();

  static const Set<String> allowedSchemes = <String>{'http', 'https'};

  /// 规范化插件传入的地址；不合法时返回 null。
  static Uri? normalize(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    final Uri parsed;
    try {
      parsed = Uri.parse(text);
    } catch (_) {
      return null;
    }
    final scheme = parsed.scheme.toLowerCase();
    if (!allowedSchemes.contains(scheme)) {
      return null;
    }
    if (parsed.host.trim().isEmpty) {
      return null;
    }
    if (parsed.userInfo.isNotEmpty) {
      return null;
    }
    return parsed;
  }

  /// 页面内导航是否允许继续；只放行 http/https 与 about:blank。
  static bool allowsNavigation(Uri? uri) {
    if (uri == null) {
      return false;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'about') {
      return uri.toString() == 'about:blank';
    }
    return allowedSchemes.contains(scheme) && uri.host.trim().isNotEmpty;
  }
}
