import 'package:url_launcher/url_launcher.dart';

/// 把用户填写的网址解析成可打开的 URI。
///
/// 没写协议时补 `https://`，只接受 http/https，避免把本地路径当成网址交给
/// 浏览器。解析不出来返回 null。
Uri? parseWebLink(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return null;
  }
  if (!value.contains('://')) {
    value = 'https://$value';
  }
  final uri = Uri.tryParse(value);
  if (uri == null) {
    return null;
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return null;
  }
  if (uri.host.isEmpty) {
    return null;
  }
  return uri;
}

/// 用系统默认浏览器打开网址，返回是否成功。
Future<bool> openWebLink(String raw) async {
  final uri = parseWebLink(raw);
  if (uri == null) {
    return false;
  }
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}
