import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'baidu_oauth.dart';

class BaiduApiException extends BackupException {
  const BaiduApiException(this.code, String message) : super(message);

  final int code;
}

class BaiduDriveClient implements BackupProvider {
  factory BaiduDriveClient({
    required BackupConfig config,
    required BaiduOAuth oauth,
    required Future<void> Function(BackupConfig config) onConfigChanged,
    http.Client? client,
  }) {
    return BaiduDriveClient._(
      config,
      oauth,
      onConfigChanged,
      client ?? http.Client(),
    );
  }

  BaiduDriveClient._(
    this._config,
    this._oauth,
    this._onConfigChanged,
    this._client,
  );

  static const String _userAgent = 'pan.baidu.com';
  static const int _appId = 250528;
  static const int _chunkSize = 4 * 1024 * 1024;
  static const int _contentSliceSize = 256 * 1024;

  final BaiduOAuth _oauth;
  final Future<void> Function(BackupConfig config) _onConfigChanged;
  final http.Client _client;

  BackupConfig _config;

  @override
  String get remoteRoot => '/apps/${_config.appName.trim()}/DoBuilder';

  @override
  String get diaryRoot => '$remoteRoot/diary';

  @override
  String get trashRoot => '$remoteRoot/trash';

  String get databaseRoot => '$remoteRoot/db';

  Future<String?> fetchUserName() async {
    final response = await _authorized(
      (token) => _client.get(
        Uri.https('pan.baidu.com', '/rest/2.0/xpan/nas', {
          'method': 'uinfo',
          'access_token': token,
        }),
      ),
    );
    return response['netdisk_name'] as String? ??
        response['baidu_name'] as String?;
  }

  @override
  Future<BaiduDriveQuota?> fetchQuota() async {
    final response = await _authorized(
      (token) => _client.get(
        Uri.https('pan.baidu.com', '/api/quota', {
          'access_token': token,
          'checkfree': '1',
          'checkexpire': '1',
        }),
        headers: {'User-Agent': _userAgent},
      ),
      errorKey: 'error_code',
      messageKey: 'error_msg',
    );

    final total = _readInt(response['total']);
    final used = _readInt(response['used']);
    final free = _readInt(response['free']);
    if (total <= 0) {
      throw const BackupException('百度网盘没有返回容量信息');
    }
    return BaiduDriveQuota(
      total: total,
      used: used,
      free: free,
      expireSoon: response['expire'] == true,
    );
  }

  @override
  Future<void> ensureFolders() async {
    for (final path in [
      '/apps/${_config.appName.trim()}',
      remoteRoot,
      diaryRoot,
      '$diaryRoot/attachments',
      databaseRoot,
      trashRoot,
    ]) {
      await _createDirectory(path);
    }
  }

  @override
  Future<void> ensureDirectory(String path) => _createDirectory(path);

  @override
  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  }) async {
    final blockMd5s = _blockMd5s(bytes);
    final fullMd5 = crypto.md5.convert(bytes).toString();
    final sliceMd5 = crypto.md5
        .convert(bytes.take(_contentSliceSize).toList())
        .toString();
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final precreate = await _authorizedForm(
      method: 'precreate',
      fields: {
        'path': remotePath,
        'size': '${bytes.length}',
        'isdir': '0',
        'autoinit': '1',
        'rtype': '0',
        'block_list': jsonEncode(blockMd5s),
        'content-md5': fullMd5,
        'slice-md5': sliceMd5,
        'local_ctime': '$nowSeconds',
        'local_mtime': '$nowSeconds',
      },
    );

    if (precreate['return_type'] == 2) {
      return remotePath;
    }

    final uploadId = precreate['uploadid'] as String?;
    if (uploadId == null || uploadId.isEmpty) {
      throw const BackupException('百度网盘没有返回上传任务 ID');
    }

    final rawParts = precreate['block_list'];
    final parts = rawParts is List
        ? rawParts.map((value) => value as int).toList()
        : <int>[];
    final partsToUpload = parts.isEmpty ? <int>[0] : parts;

    final uploadServer = await _locateUploadServer(
      remotePath: remotePath,
      uploadId: uploadId,
    );

    for (final partSeq in partsToUpload) {
      final start = partSeq * _chunkSize;
      final end = start + _chunkSize > bytes.length
          ? bytes.length
          : start + _chunkSize;
      if (start >= end) {
        throw BackupException('百度网盘返回了无效的分片序号 $partSeq');
      }
      final partBytes = Uint8List.sublistView(bytes, start, end);
      final md5 = await _uploadPart(
        server: uploadServer,
        remotePath: remotePath,
        uploadId: uploadId,
        partSeq: partSeq,
        bytes: partBytes,
      );
      final expected = blockMd5s[partSeq];
      if (md5 != null && md5.isNotEmpty && md5 != expected) {
        throw const BackupException('上传分片校验失败，请重试');
      }
    }

    await _authorizedForm(
      method: 'create',
      fields: {
        'path': remotePath,
        'size': '${bytes.length}',
        'isdir': '0',
        'rtype': '0',
        'uploadid': uploadId,
        'block_list': jsonEncode(blockMd5s),
        'local_ctime': '$nowSeconds',
        'local_mtime': '$nowSeconds',
      },
    );
    return remotePath;
  }

  @override
  Future<List<RemoteBackupFile>> listFiles(String directoryPath) async {
    const limit = 100;
    var start = 0;
    final files = <RemoteBackupFile>[];

    while (true) {
      final response = await _authorized(
        (token) => _client.get(
          Uri.https('pan.baidu.com', '/rest/2.0/xpan/file', {
            'method': 'list',
            'access_token': token,
            'dir': directoryPath,
            'start': '$start',
            'limit': '$limit',
            'order': 'time',
            'desc': '1',
          }),
        ),
        allowedErrors: const {-9},
      );

      final list = response['list'];
      if (list is! List || list.isEmpty) {
        break;
      }
      for (final item in list) {
        if (item is! Map) {
          continue;
        }
        final map = item.cast<String, Object?>();
        final name = map['server_filename'] as String? ?? '';
        if (name.isEmpty) {
          continue;
        }
        final modifiedSeconds = _readInt(map['mtime']);
        files.add(
          RemoteBackupFile(
            name: name,
            path: map['path'] as String? ?? '$directoryPath/$name',
            size: _readInt(map['size']),
            modifiedAt: DateTime.fromMillisecondsSinceEpoch(
              modifiedSeconds * 1000,
              isUtc: true,
            ).toLocal(),
            id: _readInt(map['fs_id']),
            isDirectory: _readInt(map['isdir']) == 1,
          ),
        );
      }
      if (list.length < limit) {
        break;
      }
      start += limit;
    }

    return files;
  }

  @override
  Future<List<RemoteBackupFile>> listTree(String directoryPath) async {
    final files = <RemoteBackupFile>[];
    final pending = <String>[directoryPath];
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
    final index = to.lastIndexOf('/');
    final destination = index <= 0 ? '/' : to.substring(0, index);
    final name = to.substring(index + 1);
    // 移动要求目标目录已经存在；百度网盘的 create 会连缺失的父目录一起建好，
    // 所以一次 create 就够。不要从 / 逐级创建：/apps 是系统目录，
    // 对它发 create 会返回 errno 102。
    if (destination != '/') {
      await _createDirectory(destination);
    }
    // 移动和删除、复制一样属于文件管理接口，操作类型必须放在 URL 的
    // opera 参数里；直接请求 method=move 会返回 errno 20023（缺少路径参数）。
    await _authorizedForm(
      method: 'filemanager',
      query: {'opera': 'move'},
      fields: {
        'async': '0',
        'filelist': jsonEncode([
          {'path': from, 'dest': destination, 'newname': name},
        ]),
      },
    );
  }

  @override
  Future<void> deletePaths(List<String> paths) async {
    if (paths.isEmpty) {
      return;
    }
    await _authorizedForm(
      method: 'filemanager',
      // Baidu 的文件管理接口把操作类型放在 URL 上；放在表单里会返回 errno 2，
      // 表现为删除静默失败，随后上传同名文件时报「云端已存在同名文件」。
      query: {'opera': 'delete'},
      fields: {
        'async': '0',
        'filelist': jsonEncode([
          for (final path in paths) {'path': path},
        ]),
      },
    );
  }

  @override
  Future<Uint8List> downloadBackup(RemoteBackupFile file) async {
    final fileId = file.id;
    if (fileId == null) {
      throw const BackupException('无法获取云端备份文件 ID');
    }

    final meta = await _authorized(
      (token) => _client.get(
        Uri.https('pan.baidu.com', '/rest/2.0/xpan/multimedia', {
          'method': 'filemetas',
          'access_token': token,
          'dlink': '1',
          'fsids': jsonEncode([fileId]),
        }),
      ),
    );

    final list = meta['list'];
    String? dlink;
    if (list is List) {
      for (final item in list) {
        if (item is Map) {
          final value = item['dlink'];
          if (value is String && value.isNotEmpty) {
            dlink = value;
            break;
          }
        }
      }
    }
    if (dlink == null) {
      throw const BackupException('云端备份没有返回下载地址');
    }

    var uri = Uri.parse(dlink);
    if (uri.scheme == 'http') {
      uri = Uri.parse(uri.toString().replaceFirst('http://', 'https://'));
    }
    final token = _config.accessToken;
    if (token != null &&
        token.isNotEmpty &&
        !uri.queryParameters.containsKey('access_token')) {
      uri = uri.replace(
        queryParameters: {...uri.queryParameters, 'access_token': token},
      );
    }

    final response = await _client
        .get(uri, headers: {'User-Agent': _userAgent})
        .timeout(const Duration(minutes: 5));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BackupException('下载云端备份失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  int _readInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? 0;
    }
    return 0;
  }

  Future<void> _createDirectory(String path) async {
    await _authorizedForm(
      method: 'create',
      fields: {'path': path, 'isdir': '1', 'rtype': '0'},
      allowedErrors: const {-8},
    );
  }

  Future<String> _locateUploadServer({
    required String remotePath,
    required String uploadId,
  }) async {
    final response = await _authorized(
      (token) => _client.get(
        Uri.https('d.pcs.baidu.com', '/rest/2.0/pcs/file', {
          'method': 'locateupload',
          'appid': '$_appId',
          'access_token': token,
          'path': remotePath,
          'uploadid': uploadId,
          'upload_version': '2.0',
        }),
      ),
      errorKey: 'error_code',
      messageKey: 'error_msg',
    );

    final servers = response['servers'];
    if (servers is List) {
      for (final item in servers) {
        if (item is Map) {
          final server = item['server'];
          if (server is String && server.isNotEmpty) {
            return _normalizeServer(server);
          }
        }
      }
    }
    final host = response['host'];
    if (host is String && host.isNotEmpty) {
      return _normalizeServer(host);
    }
    throw const BackupException('没有获取到百度网盘上传域名');
  }

  String _normalizeServer(String server) {
    var trimmed = server.trim();
    if (trimmed.startsWith('http://')) {
      trimmed = 'https://${trimmed.substring('http://'.length)}';
    } else if (!trimmed.startsWith('https://')) {
      trimmed = 'https://$trimmed';
    }
    return trimmed.replaceFirst(RegExp(r'/+$'), '');
  }

  Future<String?> _uploadPart({
    required String server,
    required String remotePath,
    required String uploadId,
    required int partSeq,
    required Uint8List bytes,
  }) async {
    await _ensureToken();

    final uri = Uri.parse('$server/rest/2.0/pcs/superfile2').replace(
      queryParameters: {
        'method': 'upload',
        'access_token': _config.accessToken ?? '',
        'type': 'tmpfile',
        'path': remotePath,
        'uploadid': uploadId,
        'partseq': '$partSeq',
      },
    );

    final request = http.MultipartRequest('POST', uri)
      ..headers['User-Agent'] = _userAgent
      ..files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: 'blob'),
      );

    final streamed = await _client
        .send(request)
        .timeout(const Duration(minutes: 3));
    final response = await http.Response.fromStream(streamed);
    final json = _decodeJson(response);

    final code = _errorCode(json);
    if (code != null && code != 0) {
      if (_isTokenError(code)) {
        await _refreshTokens(force: true);
        return _uploadPart(
          server: server,
          remotePath: remotePath,
          uploadId: uploadId,
          partSeq: partSeq,
          bytes: bytes,
        );
      }
      throw _exceptionFor(code, json, '分片上传失败');
    }
    return json['md5'] as String?;
  }

  Future<Map<String, dynamic>> _authorizedForm({
    required String method,
    required Map<String, String> fields,
    Map<String, String> query = const {},
    Set<int> allowedErrors = const {},
  }) {
    return _authorized(
      (token) => _client.post(
        Uri.https('pan.baidu.com', '/rest/2.0/xpan/file', {
          'method': method,
          'access_token': token,
          ...query,
        }),
        headers: {
          'User-Agent': _userAgent,
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: fields,
      ),
      allowedErrors: allowedErrors,
    );
  }

  Future<Map<String, dynamic>> _authorized(
    Future<http.Response> Function(String token) send, {
    Set<int> allowedErrors = const {},
    String errorKey = 'errno',
    String messageKey = 'errmsg',
  }) async {
    await _ensureToken();

    var response = await send(_config.accessToken ?? '');
    var json = _decodeJson(response);
    var code = _errorCode(json, errorKey: errorKey);

    if (code != null && _isTokenError(code)) {
      await _refreshTokens(force: true);
      response = await send(_config.accessToken ?? '');
      json = _decodeJson(response);
      code = _errorCode(json, errorKey: errorKey);
    }

    if (code != null && code != 0 && !allowedErrors.contains(code)) {
      throw _exceptionFor(code, json, '百度网盘请求失败', messageKey: messageKey);
    }
    return json;
  }

  Future<void> _ensureToken() async {
    final token = _config.accessToken;
    final expiresAt = _config.expiresAt;
    if (token == null || token.isEmpty) {
      throw const BackupException('百度网盘登录已失效，请重新连接');
    }
    if (expiresAt != null &&
        expiresAt.isBefore(DateTime.now().add(const Duration(minutes: 5)))) {
      await _refreshTokens(force: false);
    }
  }

  Future<void> _refreshTokens({required bool force}) async {
    final expiresAt = _config.expiresAt;
    if (!force &&
        expiresAt != null &&
        expiresAt.isAfter(DateTime.now().add(const Duration(minutes: 5)))) {
      return;
    }

    final tokens = await _oauth.refresh(_config);
    _config = _config.copyWith(
      accessToken: tokens.accessToken,
      refreshToken: tokens.refreshToken,
      expiresAt: tokens.expiresAt,
    );
    await _onConfigChanged(_config);
  }

  Map<String, dynamic> _decodeJson(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {
      // Fall through to the status based error below.
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw BackupException('百度网盘接口异常（HTTP ${response.statusCode}）');
    }
    throw const BackupException('百度网盘返回了无法识别的数据');
  }

  int? _errorCode(Map<String, dynamic> json, {String errorKey = 'errno'}) {
    final value = json[errorKey] ?? json['errno'];
    if (value is int) {
      return value;
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  bool _isTokenError(int code) {
    return const {-6, 110, 111, 20016, 20017, 31045, 31058}.contains(code);
  }

  BackupException _exceptionFor(
    int code,
    Map<String, dynamic> json,
    String fallback, {
    String messageKey = 'errmsg',
  }) {
    final message =
        json[messageKey] as String? ??
        json['show_msg'] as String? ??
        json['error_description'] as String? ??
        json['error_msg'] as String?;
    final fileCode = _fileErrorCode(json);
    final detail = switch (code) {
      -6 => '登录已失效，请重新连接百度网盘',
      -7 => '云端路径无效或没有访问权限',
      -8 => '云端已存在同名文件',
      -9 => '云端文件或目录不存在',
      -10 => '百度网盘容量不足',
      2 => '请求参数错误',
      31024 => '应用尚未开通上传权限',
      31034 => '请求过于频繁，请稍后再试',
      31364 => '文件超出允许的分片大小',
      // 12 表示批量操作里部分文件失败，真正的原因在 info[].errno 里。
      12 => fileCode != null ? '部分文件操作失败（文件 errno $fileCode）' : '部分文件操作失败',
      _ =>
        message?.isNotEmpty == true
            ? '$fallback：$message'
            : '$fallback（errno $code）',
    };
    return BaiduApiException(code, detail);
  }

  int? _fileErrorCode(Map<String, dynamic> json) {
    final info = json['info'];
    if (info is! List) {
      return null;
    }
    for (final item in info) {
      if (item is Map) {
        final value = item['errno'];
        final code = value is int ? value : int.tryParse('$value');
        if (code != null && code != 0) {
          return code;
        }
      }
    }
    return null;
  }

  List<String> _blockMd5s(Uint8List bytes) {
    final result = <String>[];
    for (var start = 0; start < bytes.length; start += _chunkSize) {
      final end = start + _chunkSize > bytes.length
          ? bytes.length
          : start + _chunkSize;
      result.add(crypto.md5.convert(bytes.sublist(start, end)).toString());
    }
    return result;
  }
}
