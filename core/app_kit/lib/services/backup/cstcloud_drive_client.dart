import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 's3_signer.dart';

class _S3Object {
  const _S3Object({
    required this.key,
    required this.size,
    required this.modifiedAt,
  });

  final String key;
  final int size;
  final DateTime modifiedAt;
}

class _S3ListPage {
  const _S3ListPage({
    required this.objects,
    required this.prefixes,
    required this.isTruncated,
    required this.nextToken,
  });

  final List<_S3Object> objects;
  final List<String> prefixes;
  final bool isTruncated;
  final String nextToken;
}

/// CSTCloud 数据胶囊 S3 兼容备份 Provider。
///
/// 使用数据胶囊「客户端管理」提供的官方 S3 接入点（默认 s3.cstcloud.cn）、
/// AccessKey ID / AccessKey Secret 与桶名，通过 S3 Signature Version 4
/// 完成 ListObjectsV2、PutObject、GetObject、CopyObject、DeleteObject。
class CstCloudDriveClient implements BackupProvider {
  CstCloudDriveClient({
    required this.destination,
    http.Client? client,
    Uri? baseUri,
  }) : _client = client ?? http.Client(),
       _baseUri = baseUri ?? Uri.parse(defaultBaseUrl);

  static const String defaultBaseUrl = 'https://s3.cstcloud.cn';
  static const String defaultRegion = 'us-east-1';
  static const int _maxPages = 1000;

  final BackupDestinationConfig destination;
  final http.Client _client;
  final Uri _baseUri;

  String get _endpoint => destination.field('endpoint').trim();

  String get _bucket =>
      destination.field('bucket').trim().replaceAll(RegExp(r'^/+|/+$'), '');

  String get _region {
    final value = destination.field('region').trim();
    return value.isNotEmpty ? value : defaultRegion;
  }

  String get _accessKeyId => destination.field('accessKeyId').trim();

  String get _accessKeySecret {
    final value = destination.secrets['accessKeySecret'];
    return value is String ? value.trim() : '';
  }

  Uri get _requestBase {
    if (_endpoint.isEmpty) {
      return _baseUri.replace(path: '', query: null, fragment: '');
    }
    var raw = _endpoint;
    if (!raw.contains('://')) {
      raw = 'https://$raw';
    }
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.host.isEmpty) {
      throw const BackupException('CSTCloud S3 接入点格式无效');
    }
    return parsed.replace(path: '', query: null, fragment: '');
  }

  @override
  String get remoteRoot => '/LGroup';

  @override
  String get diaryRoot => '$remoteRoot/diary';

  @override
  String get trashRoot => '$remoteRoot/trash';

  String get databaseRoot => '$remoteRoot/db';

  @override
  Future<void> ensureFolders() async {
    for (final path in [
      remoteRoot,
      diaryRoot,
      '$diaryRoot/attachments',
      databaseRoot,
      trashRoot,
    ]) {
      await _createFolderMarker(path);
    }
  }

  @override
  Future<void> ensureDirectory(String path) async {
    await _createFolderMarker(path);
  }

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    final key = _keyForPath(remotePath);
    final response = await _send(
      method: 'PUT',
      key: key,
      body: bytes,
      headers: const {'content-type': 'application/octet-stream'},
      timeout: const Duration(minutes: 10),
    );
    _ensureOk(response, fallback: '上传 CSTCloud 备份文件失败');
    return remotePath;
  }

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async {
    final directory = _normalizePath(directoryPath);
    final prefix = directory == '/' ? '' : '${_keyForPath(directory)}/';
    final files = <RemoteBackupFile>[];
    var token = '';
    for (var pageIndex = 0; pageIndex < _maxPages; pageIndex++) {
      final page = await _listObjects(
        prefix: prefix,
        delimiter: '/',
        continuationToken: token.isEmpty ? null : token,
      );
      for (final folderPrefix in page.prefixes) {
        final trimmed = folderPrefix.endsWith('/')
            ? folderPrefix.substring(0, folderPrefix.length - 1)
            : folderPrefix;
        if (trimmed.isEmpty) {
          continue;
        }
        final segments = trimmed.split('/');
        final name = segments.last;
        if (name.isEmpty) {
          continue;
        }
        files.add(
          RemoteBackupFile(
            name: name,
            path: '/$trimmed',
            size: 0,
            modifiedAt: DateTime.now(),
            isDirectory: true,
          ),
        );
      }
      for (final object in page.objects) {
        if (object.key == prefix || object.key.endsWith('/')) {
          continue;
        }
        final name = object.key.startsWith(prefix)
            ? object.key.substring(prefix.length)
            : object.key;
        if (name.isEmpty || name.contains('/')) {
          continue;
        }
        files.add(
          RemoteBackupFile(
            name: name,
            path: '/${object.key}',
            size: object.size,
            modifiedAt: object.modifiedAt,
          ),
        );
      }
      if (!page.isTruncated || page.nextToken.isEmpty) {
        break;
      }
      token = page.nextToken;
    }
    return files;
  }

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async {
    final files = <RemoteBackupFile>[];
    final pending = <String>[_normalizePath(directoryPath)];
    while (pending.isNotEmpty) {
      final directory = pending.removeLast();
      for (final entry in await listFiles(directory)) {
        if (entry.isDirectory) {
          pending.add(entry.path);
        } else {
          files.add(entry);
        }
      }
    }
    return files;
  }

  @override
  Future<void> movePath({required String from, required String to}) async {
    final fromKey = _keyForPath(from);
    final toKey = _keyForPath(to);
    if (fromKey == toKey) {
      return;
    }
    final copyResponse = await _copyObject(fromKey, toKey);
    if (copyResponse.statusCode == 404 || _isNoSuchKey(copyResponse)) {
      // 兼容按目录整体移动：逐个复制前缀下的对象后再删除。
      final keys = await _listKeys('$fromKey/');
      if (keys.isEmpty) {
        throw BackupException('CSTCloud 上不存在要移动的文件：${_normalizePath(from)}');
      }
      for (final key in keys) {
        final targetKey = '$toKey${key.substring(fromKey.length)}';
        final response = await _copyObject(key, targetKey);
        _ensureOk(response, fallback: '移动 CSTCloud 备份文件失败');
        await _deleteObject(key, allowNotFound: true);
      }
      return;
    }
    _ensureOk(copyResponse, fallback: '移动 CSTCloud 备份文件失败');
    await _deleteObject(fromKey, allowNotFound: true);
  }

  @override
  Future<void> deletePaths(List<String> paths) async {
    for (final raw in paths) {
      final path = _normalizePath(raw);
      if (path == '/') {
        continue;
      }
      final key = _keyForPath(path);
      await _deleteObject(key, allowNotFound: true);
    }
  }

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async {
    final key = _keyForPath(file.path);
    final response = await _send(
      method: 'GET',
      key: key,
      timeout: const Duration(minutes: 5),
    );
    if (response.statusCode == 404 || _isNoSuchKey(response)) {
      throw BackupException('CSTCloud 备份文件不存在：${file.path}');
    }
    _ensureOk(response, fallback: '下载 CSTCloud 备份失败', checkBodyError: false);
    return response.bodyBytes;
  }

  @override
  Future<BackupQuota?> fetchQuota() async => null;

  Future<void> _createFolderMarker(String rawPath) async {
    final path = _normalizePath(rawPath);
    if (path == '/') {
      return;
    }
    final key = '${_keyForPath(path)}/';
    final response = await _send(method: 'PUT', key: key, body: Uint8List(0));
    _ensureOk(response, fallback: '创建 CSTCloud 目录失败');
  }

  Future<http.Response> _copyObject(String sourceKey, String targetKey) {
    final copySource = '/${s3UriEncode(_bucket)}/${s3EncodeKey(sourceKey)}';
    return _send(
      method: 'PUT',
      key: targetKey,
      headers: {'x-amz-copy-source': copySource},
      timeout: const Duration(minutes: 2),
    );
  }

  Future<void> _deleteObject(String key, {required bool allowNotFound}) async {
    final response = await _send(method: 'DELETE', key: key);
    if (allowNotFound &&
        (response.statusCode == 404 || _isNoSuchKey(response))) {
      return;
    }
    _ensureOk(response, fallback: '删除 CSTCloud 备份文件失败');
  }

  Future<List<String>> _listKeys(String prefix) async {
    final keys = <String>[];
    var token = '';
    for (var pageIndex = 0; pageIndex < _maxPages; pageIndex++) {
      final page = await _listObjects(
        prefix: prefix,
        continuationToken: token.isEmpty ? null : token,
      );
      for (final object in page.objects) {
        keys.add(object.key);
      }
      if (!page.isTruncated || page.nextToken.isEmpty) {
        break;
      }
      token = page.nextToken;
    }
    return keys;
  }

  Future<_S3ListPage> _listObjects({
    required String prefix,
    String? delimiter,
    String? continuationToken,
  }) async {
    final query = <String, String>{'list-type': '2', 'max-keys': '1000'};
    if (prefix.isNotEmpty) {
      query['prefix'] = prefix;
    }
    if (delimiter != null && delimiter.isNotEmpty) {
      query['delimiter'] = delimiter;
    }
    if (continuationToken != null && continuationToken.isNotEmpty) {
      query['continuation-token'] = continuationToken;
    }
    final response = await _send(
      method: 'GET',
      query: query,
      timeout: const Duration(minutes: 2),
    );
    _ensureOk(response, fallback: '读取 CSTCloud 文件列表失败');

    XmlDocument document;
    try {
      document = XmlDocument.parse(utf8.decode(response.bodyBytes));
    } catch (_) {
      throw const BackupException('读取 CSTCloud 文件列表失败：返回了无法识别的数据');
    }

    final objects = <_S3Object>[];
    for (final element in _elementsByLocal(document, 'Contents')) {
      final key = _childText(element, 'Key');
      if (key.isEmpty) {
        continue;
      }
      final size = int.tryParse(_childText(element, 'Size')) ?? 0;
      final modified = DateTime.tryParse(_childText(element, 'LastModified'));
      objects.add(
        _S3Object(
          key: key,
          size: size,
          modifiedAt: (modified ?? DateTime.now()).toLocal(),
        ),
      );
    }
    final prefixes = <String>[];
    for (final element in _elementsByLocal(document, 'CommonPrefixes')) {
      final prefixText = _childText(element, 'Prefix');
      if (prefixText.isNotEmpty) {
        prefixes.add(prefixText);
      }
    }
    final root = document.rootElement;
    final isTruncated = _childText(root, 'IsTruncated').toLowerCase() == 'true';
    final nextToken = _childText(root, 'NextContinuationToken');
    return _S3ListPage(
      objects: objects,
      prefixes: prefixes,
      isTruncated: isTruncated,
      nextToken: nextToken,
    );
  }

  Future<http.Response> _send({
    required String method,
    String key = '',
    Map<String, String> query = const {},
    Uint8List? body,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (_bucket.isEmpty || _accessKeyId.isEmpty || _accessKeySecret.isEmpty) {
      throw const BackupException(
        '请先完善 CSTCloud S3 配置（桶名、AccessKey ID、AccessKey Secret）',
      );
    }
    var response = await _attemptSend(
      method: method,
      key: key,
      query: query,
      body: body,
      headers: headers,
      timeout: timeout,
      region: _region,
    );
    if (response.statusCode == 400) {
      final suggested = _suggestedRegion(response);
      if (suggested != null && suggested != _region) {
        response = await _attemptSend(
          method: method,
          key: key,
          query: query,
          body: body,
          headers: headers,
          timeout: timeout,
          region: suggested,
        );
      }
    }
    return response;
  }

  Future<http.Response> _attemptSend({
    required String method,
    required String key,
    required Map<String, String> query,
    required Uint8List? body,
    required Map<String, String> headers,
    required Duration timeout,
    required String region,
  }) async {
    final base = _requestBase;
    final canonicalUri =
        '/${s3UriEncode(_bucket)}'
        '${key.isEmpty ? '' : '/${s3EncodeKey(key)}'}';
    final encodedQuery =
        query.entries
            .map(
              (entry) =>
                  MapEntry(s3UriEncode(entry.key), s3UriEncode(entry.value)),
            )
            .toList()
          ..sort((a, b) {
            final byKey = a.key.compareTo(b.key);
            return byKey != 0 ? byKey : a.value.compareTo(b.value);
          });
    final canonicalQuery = encodedQuery
        .map((entry) => '${entry.key}=${entry.value}')
        .join('&');

    final host = base.hasPort ? '${base.host}:${base.port}' : base.host;
    final signer = S3Signer(
      accessKey: _accessKeyId,
      secretKey: _accessKeySecret,
      region: region,
    );
    final signedHeaders = signer.sign(
      method: method,
      canonicalUri: canonicalUri,
      canonicalQuery: canonicalQuery,
      headers: {'host': host, ...headers},
      requestPayloadHash: signer.payloadHash(body),
    );

    final path = canonicalQuery.isEmpty
        ? canonicalUri
        : '$canonicalUri?$canonicalQuery';
    final uri = Uri.parse('${base.scheme}://${base.authority}$path');
    final request = http.Request(method, uri);
    signedHeaders.forEach((name, value) {
      if (name == 'host') {
        return;
      }
      request.headers[name] = value;
    });
    if (body != null) {
      request.bodyBytes = body;
    }
    final streamed = await _client.send(request).timeout(timeout);
    return http.Response.fromStream(streamed);
  }

  void _ensureOk(
    http.Response response, {
    required String fallback,
    bool checkBodyError = true,
  }) {
    final status = response.statusCode;
    final bodyText = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (status >= 200 && status < 300) {
      if (checkBodyError && bodyText.contains('<Error')) {
        throw _errorFromBody(bodyText, fallback: fallback);
      }
      return;
    }
    throw _errorFromBody(bodyText, fallback: fallback, statusCode: status);
  }

  BackupException _errorFromBody(
    String body, {
    required String fallback,
    int? statusCode,
  }) {
    var code = '';
    var message = '';
    try {
      final document = XmlDocument.parse(body);
      final errors = _elementsByLocal(document, 'Error');
      if (errors.isNotEmpty) {
        final error = errors.first;
        code = _childText(error, 'Code');
        message = _childText(error, 'Message');
      }
    } catch (_) {
      // 非 XML 响应按状态码提示。
    }
    if (const {
      'InvalidAccessKeyId',
      'SignatureDoesNotMatch',
      'AccessDenied',
      'RequestTimeTooSkewed',
      'InvalidToken',
    }.contains(code)) {
      return BackupException(
        message.isNotEmpty
            ? '$fallback：$message（$code）'
            : '$fallback：CSTCloud 凭证无效或没有权限（$code）',
      );
    }
    if (message.isNotEmpty || code.isNotEmpty) {
      final detail = [code, message].where((item) => item.isNotEmpty).join('：');
      return BackupException('$fallback：$detail');
    }
    if (statusCode != null) {
      return BackupException('$fallback（HTTP $statusCode）');
    }
    return BackupException(fallback);
  }

  bool _isNoSuchKey(http.Response response) {
    if (response.bodyBytes.isEmpty) {
      return false;
    }
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    return body.contains('<Code>NoSuchKey</Code>') ||
        body.contains('<Code>NoSuchBucket</Code>');
  }

  String? _suggestedRegion(http.Response response) {
    if (response.bodyBytes.isEmpty) {
      return null;
    }
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final match = RegExp(r'<Region>([^<]+)</Region>').firstMatch(body);
    return match?.group(1)?.trim();
  }

  Iterable<XmlElement> _elementsByLocal(XmlNode node, String local) {
    return node.descendants.whereType<XmlElement>().where(
      (element) => element.name.local == local,
    );
  }

  String _childText(XmlElement element, String local) {
    for (final child in element.childElements) {
      if (child.name.local == local) {
        return child.innerText.trim();
      }
    }
    return '';
  }

  String _keyForPath(String rawPath) {
    final normalized = _normalizePath(rawPath);
    return normalized == '/' ? '' : normalized.substring(1);
  }

  String _normalizePath(String raw) {
    final value = raw.trim().replaceAll('\\', '/');
    if (value.isEmpty) {
      return '/';
    }
    final segments = <String>[];
    for (final segment in value.split('/')) {
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        if (segments.isNotEmpty) {
          segments.removeLast();
        }
        continue;
      }
      segments.add(segment);
    }
    if (segments.isEmpty) {
      return '/';
    }
    return '/${segments.join('/')}';
  }
}
