import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';

/// 把抓到的原始图片字节转成统一规格的 PNG；测试里注入替身免得依赖图片解码器。
typedef BookmarkIconEncoder = Future<Uint8List?> Function(Uint8List raw);

/// 站点图标的抓取与解码。
///
/// 流程：先请求网页本身，从 `<link rel="icon">` / `apple-touch-icon` 里拿候选地址，
/// 再回退到站点根目录的 `favicon.ico` / `favicon.png` / `apple-touch-icon.png`。
/// 拿到的字节统一交给引擎解码（PNG、JPEG、GIF、BMP、WebP、ICO 都支持，
/// ICO 里多尺寸时会自己挑最合适的那张），再按 64px 宽重新编码成 PNG，
/// 这样磁盘上只有一种格式、体积可控，界面也不用关心来源格式。
class BookmarkIconService {
  BookmarkIconService({http.Client? client, BookmarkIconEncoder? encoder})
    : _client = client ?? http.Client(),
      _encoder = encoder ?? encodeBookmarkIcon;

  /// 本地图标的边长上限（像素）：列表里按 20~28 逻辑像素展示，64px 足够清晰。
  static const int iconSize = 64;

  /// 页面 HTML 只读前面这么多个字节，够解析 `<head>` 里的图标声明。
  static const int maxPageBytes = 256 * 1024;

  /// 单张图标原始文件的大小上限，挡住误抓到的整站图片或压缩炸弹。
  static const int maxIconBytes = 1024 * 1024;

  /// 单次请求超时。
  static const Duration requestTimeout = Duration(seconds: 8);

  /// 连续这么多次「连不上」就放弃，避免离线时把每个候选地址都等到超时。
  static const int maxTransportFailures = 2;

  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) LGroup/1.0';

  final http.Client _client;
  final BookmarkIconEncoder _encoder;

  /// 抓取 [pageUri] 站点的图标，成功返回 PNG 字节，抓不到返回 null。
  Future<Uint8List?> fetchPng(Uri pageUri) async {
    return (await fetchSite(pageUri)).png;
  }

  /// 一次请求同时拿到页面标题与站点图标。
  ///
  /// 标题取 `og:title` / `twitter:title`，没有时退回 `<title>`；图标流程同
  /// [fetchPng]。两项互不依赖：标题拿到但图标没抓到时也会返回标题。
  Future<({String? title, Uint8List? png})> fetchSite(Uri pageUri) async {
    if (pageUri.scheme != 'http' && pageUri.scheme != 'https') {
      return (title: null, png: null);
    }
    final discovery = await _discoverFromPage(pageUri);
    final title = discovery.title;
    var transportFailures = discovery.transportFailures;
    final candidates = <Uri>[
      ...discovery.links,
      ..._defaultCandidates(pageUri),
    ];

    final seen = <String>{};
    for (final candidate in candidates) {
      if (transportFailures >= maxTransportFailures) {
        return (title: title, png: null);
      }
      if (!seen.add(candidate.toString())) {
        continue;
      }
      final download = await _download(candidate);
      if (download.bytes == null) {
        transportFailures += download.transportFailures;
        continue;
      }
      transportFailures = 0;
      final png = await _encoder(download.bytes!);
      if (png != null && png.isNotEmpty) {
        return (title: title, png: png);
      }
    }
    return (title: title, png: null);
  }

  /// 读网页 HTML，解析标题与图标地址；顺带报告网络层失败次数。
  Future<({String? title, List<Uri> links, int transportFailures})>
  _discoverFromPage(Uri pageUri) async {
    try {
      final response = await _client
          .get(
            pageUri,
            headers: const <String, String>{
              'Accept': 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8',
              'User-Agent': _userAgent,
            },
          )
          .timeout(requestTimeout);
      if (response.statusCode < 200 || response.statusCode > 299) {
        return (title: null, links: const <Uri>[], transportFailures: 0);
      }
      final contentType = (response.headers['content-type'] ?? '')
          .toLowerCase();
      if (contentType.isNotEmpty && !contentType.contains('html')) {
        return (title: null, links: const <Uri>[], transportFailures: 0);
      }
      final bytes = response.bodyBytes;
      if (bytes.isEmpty) {
        return (title: null, links: const <Uri>[], transportFailures: 0);
      }
      final slice = bytes.length > maxPageBytes
          ? Uint8List.sublistView(bytes, 0, maxPageBytes)
          : bytes;
      final html = utf8.decode(slice, allowMalformed: true);
      return (
        title: parseBookmarkPageTitle(html),
        links: parseBookmarkIconLinks(html, pageUri),
        transportFailures: 0,
      );
    } catch (error) {
      AppLogger.instance.debug('Bookmark', '读取网页图标声明失败：$pageUri（$error）');
      return (title: null, links: const <Uri>[], transportFailures: 1);
    }
  }

  /// 下载一张候选图标；网络层失败时报告一次「连不上」。
  Future<({Uint8List? bytes, int transportFailures})> _download(Uri uri) async {
    try {
      final response = await _client
          .get(
            uri,
            headers: const <String, String>{
              'Accept': 'image/*,*/*;q=0.8',
              'User-Agent': _userAgent,
            },
          )
          .timeout(requestTimeout);
      if (response.statusCode != 200) {
        return (bytes: null, transportFailures: 0);
      }
      final bytes = response.bodyBytes;
      if (bytes.isEmpty ||
          bytes.length > maxIconBytes ||
          !looksLikeSupportedImage(bytes)) {
        return (bytes: null, transportFailures: 0);
      }
      return (bytes: bytes, transportFailures: 0);
    } catch (error) {
      AppLogger.instance.debug('Bookmark', '下载图标失败：$uri（$error）');
      return (bytes: null, transportFailures: 1);
    }
  }

  /// 站点根目录的经典图标位置，作为 HTML 里没声明图标时的兜底。
  static List<Uri> _defaultCandidates(Uri pageUri) {
    final host = pageUri.host;
    if (host.isEmpty) {
      return const <Uri>[];
    }
    final hosts = <String>[host];
    // 主站与 www 子域互相兜底：有的站点只在一侧放了图标文件。
    if (host.startsWith('www.')) {
      if (host.length > 4) {
        hosts.add(host.substring(4));
      }
    } else {
      hosts.add('www.$host');
    }
    const paths = <String>[
      '/favicon.ico',
      '/favicon.png',
      '/apple-touch-icon.png',
    ];
    return <Uri>[
      for (final candidateHost in hosts)
        for (final path in paths)
          Uri(scheme: pageUri.scheme, host: candidateHost, path: path),
    ];
  }
}

/// 从 HTML 里解析页面标题：`og:title` / `twitter:title` 优先，退回 `<title>`。
///
/// 只做最基本的 HTML 实体还原与空白折叠，解析失败返回 null。
String? parseBookmarkPageTitle(String html) {
  final metaTag = RegExp(r'<meta\b[^>]*>', caseSensitive: false);
  final attribute = RegExp(
    r'''([a-zA-Z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))''',
  );
  String? ogTitle;
  String? twitterTitle;
  for (final tag in metaTag.allMatches(html)) {
    final attributes = <String, String>{};
    for (final match in attribute.allMatches(tag.group(0)!)) {
      final key = match.group(1)!.toLowerCase();
      final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
      attributes[key] = value;
    }
    final property = (attributes['property'] ?? attributes['name'] ?? '')
        .toLowerCase();
    final content = attributes['content'];
    if (content == null || content.trim().isEmpty) {
      continue;
    }
    if (property == 'og:title' && ogTitle == null) {
      ogTitle = content;
    } else if (property == 'twitter:title' && twitterTitle == null) {
      twitterTitle = content;
    }
  }
  final titleTag = RegExp(
    r'<title[^>]*>([\s\S]*?)</title>',
    caseSensitive: false,
  ).firstMatch(html);
  final candidates = <String?>[ogTitle, twitterTitle, titleTag?.group(1)];
  for (final candidate in candidates) {
    final normalized = _normalizeTitle(candidate);
    if (normalized != null) {
      return normalized;
    }
  }
  return null;
}

String? _normalizeTitle(String? raw) {
  if (raw == null) {
    return null;
  }
  var text = raw
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#x27;', "'");
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) {
    return null;
  }
  final runes = text.runes.toList(growable: false);
  if (runes.length > 120) {
    text = String.fromCharCodes(runes.take(120));
  }
  return text;
}

/// 从 HTML 里解析站点图标候选地址（触摸图标通常更大更清晰，排在前面）。
///
/// 只认 `rel` 里含 `icon` / `apple-touch-icon` 的链接；SVG（`mask-icon`、
/// `image/svg+xml`、`.svg`）跳过，因为 Flutter 不能直接解码 SVG。
List<Uri> parseBookmarkIconLinks(String html, Uri pageUri) {
  final touchIconLinks = <Uri>[];
  final plainIconLinks = <Uri>[];
  final linkTag = RegExp(r'<link\b[^>]*>', caseSensitive: false);
  final attribute = RegExp(
    r'''([a-zA-Z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>"']+))''',
  );

  for (final tag in linkTag.allMatches(html)) {
    final attributes = <String, String>{};
    for (final match in attribute.allMatches(tag.group(0)!)) {
      final key = match.group(1)!.toLowerCase();
      final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
      attributes[key] = value;
    }
    final rel = (attributes['rel'] ?? '').toLowerCase();
    if (rel.isEmpty) {
      continue;
    }
    final relTokens = rel.split(RegExp(r'\s+'));
    final isTouch =
        relTokens.contains('apple-touch-icon') ||
        relTokens.contains('apple-touch-icon-precomposed');
    if (!isTouch && !relTokens.contains('icon')) {
      continue;
    }
    if (relTokens.contains('mask-icon')) {
      continue;
    }
    final type = (attributes['type'] ?? '').toLowerCase();
    if (type.contains('svg')) {
      continue;
    }
    final href = (attributes['href'] ?? '').trim();
    if (href.isEmpty) {
      continue;
    }
    final lowerHref = href.toLowerCase();
    if (lowerHref.startsWith('data:')) {
      continue;
    }
    final beforeQuery = lowerHref.split('?').first.split('#').first;
    if (beforeQuery.endsWith('.svg')) {
      continue;
    }
    final resolved = pageUri.resolve(href);
    if (resolved.scheme != 'http' && resolved.scheme != 'https') {
      continue;
    }
    (isTouch ? touchIconLinks : plainIconLinks).add(resolved);
  }
  return <Uri>[...touchIconLinks, ...plainIconLinks];
}

/// 判断字节是否是我们能解码的图片（PNG / JPEG / GIF / BMP / WebP / ICO）。
bool looksLikeSupportedImage(Uint8List bytes) {
  bool startsWith(List<int> signature, {int offset = 0}) {
    if (bytes.length < offset + signature.length) {
      return false;
    }
    for (var i = 0; i < signature.length; i++) {
      if (bytes[offset + i] != signature[i]) {
        return false;
      }
    }
    return true;
  }

  // PNG
  if (startsWith(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return true;
  }
  // JPEG
  if (startsWith(const <int>[0xFF, 0xD8, 0xFF])) {
    return true;
  }
  // GIF87a / GIF89a
  if (startsWith(ascii.encode('GIF8'))) {
    return true;
  }
  // BMP
  if (startsWith(const <int>[0x42, 0x4D])) {
    return true;
  }
  // WebP（RIFF....WEBP）
  if (startsWith(ascii.encode('RIFF')) &&
      bytes.length >= 12 &&
      startsWith(ascii.encode('WEBP'), offset: 8)) {
    return true;
  }
  // ICO / CUR
  if (startsWith(const <int>[0x00, 0x00, 0x01, 0x00]) ||
      startsWith(const <int>[0x00, 0x00, 0x02, 0x00])) {
    return true;
  }
  return false;
}

/// 默认解码器：交给引擎解码，再按 [BookmarkIconService.iconSize] 宽编码成 PNG。
Future<Uint8List?> encodeBookmarkIcon(Uint8List raw) async {
  ui.Codec? codec;
  try {
    codec = await ui.instantiateImageCodec(
      raw,
      targetWidth: BookmarkIconService.iconSize,
      allowUpscaling: false,
    );
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } catch (error) {
    // 图标格式千奇百怪（AVIF、加密的 favicon 等），解不开就当作没抓到。
    AppLogger.instance.debug('Bookmark', '图标解码失败（${raw.length} 字节，$error）');
    return null;
  } finally {
    codec?.dispose();
  }
}
