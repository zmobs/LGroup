/// 一次站点登录签名请求的上下文，交给本地确认框展示。
class SiteSignRequest {
  const SiteSignRequest({
    required this.siteId,
    required this.siteName,
    required this.origin,
    required this.challenge,
    this.channel = 'web',
  });

  final String siteId;
  final String siteName;

  /// 站点来源；本机应用通道为空串。
  final String origin;

  final String challenge;

  /// `web`：浏览器通道；`app`：本机应用通道。
  final String channel;

  bool get isApp => channel == 'app';
}

/// 一次本机应用接入请求：用户在确认框里决定是否为其生成站点密钥。
class SiteRegisterRequest {
  const SiteRegisterRequest({required this.name, required this.clientLabel});

  /// 应用请求的站点名称。
  final String name;

  /// 应用自报的标识（名称/版本），只用于确认框与审计。
  final String clientLabel;
}
