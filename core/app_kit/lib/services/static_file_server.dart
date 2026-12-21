import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 把一个本地目录作为静态站点托管在回环地址上。
///
/// 供工程能力的 `staticRoot` 使用：Flutter Web / Vue / React 这类构建产物
/// 必须经 HTTP 加载（`file://` 下绝对路径、Service Worker、CORS 都会失效），
/// 这里用 Dart 标准库直接提供，避免依赖 Python / Node 等外部运行时。
class StaticFileServer {
  StaticFileServer({
    required this.root,
    required this.port,
    this.spaFallback = true,
    this.address = '127.0.0.1',
  });

  /// 要托管的根目录（绝对路径）。
  final String root;
  final int port;
  final String address;

  /// 路径不存在且没有扩展名时回退到 index.html，支持前端 history 路由刷新。
  final bool spaFallback;

  HttpServer? _server;

  bool get isRunning => _server != null;

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final directory = Directory(root);
    if (!await directory.exists()) {
      throw StateError('静态目录不存在：$root');
    }
    final host = InternetAddress(address);
    final server = await HttpServer.bind(host, port);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error) {
        // 监听错误不应让整个服务崩掉；新请求仍可继续处理。
      },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    final server = _server;
    if (server == null) {
      return;
    }
    _server = null;
    try {
      await server.close(force: true);
    } on Object {
      // 关闭失败也要把句柄清掉，避免卡住「停止」按钮。
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final segments = _decodeSegments(request.uri.path);
      if (segments == null) {
        response
          ..statusCode = HttpStatus.forbidden
          ..write('Forbidden');
        await response.close();
        return;
      }
      final relative = segments.join('/');
      var filePath = p.normalize(p.joinAll([root, ...segments]));
      if (!_isInsideRoot(filePath)) {
        response
          ..statusCode = HttpStatus.forbidden
          ..write('Forbidden');
        await response.close();
        return;
      }

      var entity = await _stat(filePath);
      if (entity is Directory) {
        final index = p.join(filePath, 'index.html');
        final indexEntity = await _stat(index);
        if (indexEntity is File) {
          filePath = index;
          entity = indexEntity;
        }
      }
      if (entity is! File) {
        if (spaFallback && p.extension(filePath).isEmpty) {
          final index = p.join(root, 'index.html');
          final indexEntity = await _stat(index);
          if (indexEntity is File) {
            await _sendFile(index, request.method, response);
            return;
          }
        }
        response
          ..statusCode = HttpStatus.notFound
          ..write('Not found: $relative');
        await response.close();
        return;
      }

      await _sendFile(filePath, request.method, response);
    } on Object catch (error) {
      try {
        response
          ..statusCode = HttpStatus.internalServerError
          ..write('Server error: $error');
        await response.close();
      } on Object {
        // 连接可能已经断开，忽略。
      }
    }
  }

  /// 解码 URL 路径为根目录内的相对段列表；非法时返回 null。
  List<String>? _decodeSegments(String rawPath) {
    String decoded;
    try {
      decoded = Uri.decodeFull(rawPath);
    } on Object {
      decoded = rawPath;
    }
    final segments = decoded
        .split(RegExp(r'[\\/]+'))
        .where((segment) => segment.isNotEmpty && segment != '.')
        .toList();
    final safe = <String>[];
    for (final segment in segments) {
      if (segment == '..') {
        if (safe.isEmpty) {
          return null;
        }
        safe.removeLast();
        continue;
      }
      // 盘符（C:）或 UNC 前缀不允许出现在 URL 路径里。
      if (segment.contains(':') || p.isAbsolute(segment)) {
        return null;
      }
      safe.add(segment);
    }
    return safe;
  }

  bool _isInsideRoot(String path) {
    final normalizedRoot = p.normalize(root);
    return p.equals(path, normalizedRoot) || p.isWithin(normalizedRoot, path);
  }

  Future<FileSystemEntity?> _stat(String path) async {
    try {
      final entity = await FileSystemEntity.type(path, followLinks: false);
      return switch (entity) {
        FileSystemEntityType.file => File(path),
        FileSystemEntityType.directory => Directory(path),
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  Future<void> _sendFile(
    String path,
    String method,
    HttpResponse response,
  ) async {
    final length = await File(path).length();
    response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.parse(contentTypeFor(path))
      ..headers.contentLength = length;
    if (method == 'HEAD') {
      await response.close();
      return;
    }
    await File(path).openRead().pipe(response);
  }

  /// 常见 Web 资源的 MIME 映射；未知类型按二进制流处理。
  static String contentTypeFor(String path) {
    final extension = p.extension(path).toLowerCase();
    return switch (extension) {
      '.html' || '.htm' => 'text/html; charset=utf-8',
      '.js' || '.mjs' || '.cjs' => 'text/javascript; charset=utf-8',
      '.css' => 'text/css; charset=utf-8',
      '.json' || '.map' || '.webmanifest' => 'application/json; charset=utf-8',
      '.wasm' => 'application/wasm',
      '.svg' => 'image/svg+xml',
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.gif' => 'image/gif',
      '.webp' => 'image/webp',
      '.avif' => 'image/avif',
      '.ico' => 'image/x-icon',
      '.bmp' => 'image/bmp',
      '.txt' || '.md' => 'text/plain; charset=utf-8',
      '.xml' => 'application/xml; charset=utf-8',
      '.woff' => 'font/woff',
      '.woff2' => 'font/woff2',
      '.ttf' => 'font/ttf',
      '.otf' => 'font/otf',
      '.eot' => 'application/vnd.ms-fontobject',
      '.mp4' => 'video/mp4',
      '.webm' => 'video/webm',
      '.mp3' => 'audio/mpeg',
      '.zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }
}
