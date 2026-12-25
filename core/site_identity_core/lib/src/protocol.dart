import 'dart:convert';
import 'dart:math';

/// 本机应用通道协议版本。应用与 LGroup 都带这个数字，避免版本漂移后静默解析错误。
const int siteIdentityAppProtocolVersion = 1;

const String siteIdentityAppServiceName = 'dobuilder-site-identity-app';

/// 本机应用令牌前缀；明文只出现在端点文件里，同用户可读即代表可签名。
const String siteIdentityAppTokenPrefix = 'dbsi_';

/// 请求体上限；注册与签名都只接受很小的 JSON。
const int siteIdentityAppMaxRequestBytes = 8 * 1024;

/// 挑战串上限，与网页通道一致。
const int siteIdentityAppMaxChallengeLength = 512;

/// 注册时的站点名称上限。
const int siteIdentityAppMaxNameLength = 60;

/// 注册时的应用标识（名称/版本）上限，只用于确认框与审计。
const int siteIdentityAppMaxClientLabelLength = 64;

const String siteIdentityAppHealthPath = '/v1/health';
const String siteIdentityAppSignPath = '/v1/sign';
const String siteIdentityAppRegisterPath = '/v1/sites/register';

const String siteIdentityAppProtocolHeader = 'X-Site-Identity-Protocol';
const String siteIdentityAppAuthorizationHeader = 'Authorization';

/// 生成一个高熵本机应用令牌（32 字节随机数，base64url 无填充）。
String generateSiteIdentityAppToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  final encoded = base64UrlEncode(bytes).replaceAll('=', '');
  return '$siteIdentityAppTokenPrefix$encoded';
}

/// 令牌明文格式校验。
bool isSiteIdentityAppTokenFormat(String value) {
  if (!value.startsWith(siteIdentityAppTokenPrefix)) {
    return false;
  }
  final body = value.substring(siteIdentityAppTokenPrefix.length);
  if (body.length != 43) {
    return false;
  }
  return RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(body);
}

/// 常量时间比较，避免按字符提前返回。
bool constantTimeEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var index = 0; index < a.length; index++) {
    diff |= a.codeUnitAt(index) ^ b.codeUnitAt(index);
  }
  return diff == 0;
}

/// 本机应用通道的错误：`code` 稳定、`message` 只给人和日志看。
class SiteIdentityException implements Exception {
  const SiteIdentityException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}
