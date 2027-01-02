/// Hub 云端中继默认地址派生。
///
/// Hub 与分身跨网（或首次 join）都需要经云端 `/api/hub/relay` 中继；未在
/// `config.json` 显式配置 `hub.relay` 时，用主终端凭据里的服务器地址推导，
/// 令牌复用主终端终端令牌（服务端 `authenticateRelay` 接受终端 token）。
String? hubRelayUrlForServerUrl(String rawServerUrl) {
  final trimmed = rawServerUrl.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) {
    return null;
  }
  final scheme = switch (uri.scheme.toLowerCase()) {
    'http' => 'ws',
    'https' => 'wss',
    'ws' => 'ws',
    'wss' => 'wss',
    _ => '',
  };
  if (scheme.isEmpty) {
    return null;
  }
  return uri
      .replace(
        scheme: scheme,
        path: '/api/hub/relay',
        query: null,
        fragment: null,
      )
      .toString();
}
