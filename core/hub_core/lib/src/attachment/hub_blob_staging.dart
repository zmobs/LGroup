import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:lgroup_chat_core/lgroup_chat_core.dart'
    show kHubBlobChunkSize, kHubBlobMaxChunkBytes;

import 'hub_attachment_store.dart';

/// R2 临时加密投递（方案 A）客户端业务错误。
class HubBlobStagingException implements Exception {
  const HubBlobStagingException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'HubBlobStagingException($code${statusCode != null ? '/$statusCode' : ''}): '
      '$message';
}

/// 默认仅在附件达到该阈值时考虑走 R2 临时投递（小文件仍走 LAN/relay 分块）。
const int kHubBlobStagingDefaultThresholdBytes = 4 * 1024 * 1024;

/// 云端签发的短时一次性 ticket（绑定 hubId/attachmentId/sha256/大小/方向）。
class HubBlobStagingTicket {
  const HubBlobStagingTicket({
    required this.ticket,
    required this.hubId,
    required this.attachmentId,
    required this.sha256,
    required this.size,
    required this.direction,
    required this.expiresAtMs,
    this.cipherSize = 0,
    this.url = '',
  });

  final String ticket;
  final String hubId;
  final String attachmentId;
  final String sha256;
  final int size;
  final int cipherSize;
  final String direction;
  final int expiresAtMs;
  final String url;

  bool isExpired(DateTime now) => now.millisecondsSinceEpoch >= expiresAtMs;

  factory HubBlobStagingTicket.fromJson(Map<String, dynamic> json) {
    final ticket = _stageText(json['ticket']);
    final hubId = _stageText(json['hubId']);
    final attachmentId = _stageText(json['attachmentId']);
    final sha256 = _stageText(json['sha256']).toLowerCase();
    final direction = _stageText(json['direction']);
    final size = json['size'];
    final expiresAt = json['expiresAt'];
    if (ticket.isEmpty ||
        hubId.isEmpty ||
        attachmentId.isEmpty ||
        sha256.isEmpty ||
        (direction != 'put' && direction != 'get') ||
        size is! int ||
        expiresAt is! int) {
      throw const HubBlobStagingException('bad_response', '云端返回的 ticket 字段不完整');
    }
    final cipherRaw = json['cipherSize'];
    return HubBlobStagingTicket(
      ticket: ticket,
      hubId: hubId,
      attachmentId: attachmentId,
      sha256: sha256,
      size: size,
      cipherSize: cipherRaw is int ? cipherRaw : 0,
      direction: direction,
      expiresAtMs: expiresAt,
      url: _stageText(json['url']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ticket': ticket,
    'hubId': hubId,
    'attachmentId': attachmentId,
    'sha256': sha256,
    'size': size,
    'cipherSize': cipherSize,
    'direction': direction,
    'expiresAt': expiresAtMs,
    if (url.isNotEmpty) 'url': url,
  };
}

/// Hub → 接收端临时投递的产物：ticket 给接收端下载，[key] 必须经 HubLink
/// 会话帧（端到端加密）交给接收端，绝不经过云端。
class HubBlobStagingOffer {
  const HubBlobStagingOffer({
    required this.ticket,
    required this.key,
    required this.attachmentId,
    required this.sha256,
    required this.size,
    required this.cipherSize,
  });

  final HubBlobStagingTicket ticket;
  final List<int> key;
  final String attachmentId;
  final String sha256;
  final int size;
  final int cipherSize;

  String get keyBase64 => base64Encode(key);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ticket': ticket.toJson(),
    'key': keyBase64,
    'attachmentId': attachmentId,
    'sha256': sha256,
    'size': size,
    'cipherSize': cipherSize,
  };
}

/// R2 临时投递的端侧 AEAD 容器（AES-256-GCM，分块）。
///
/// 容器格式：`HUBBLOB1`（8 字节魔数）+ 若干帧；每帧为
/// `[4 字节大端帧长][12 字节随机 nonce][密文][16 字节 MAC]`，
/// 帧长 = 12 + 密文长度 + 16。每块 AAD 绑定序号，防乱序/跨块替换。
/// 密钥由调用方在端侧提供并只经 HubLink 会话传递，云端只接触密文。
abstract final class HubBlobStagingCrypto {
  static const List<int> magic = <int>[72, 85, 66, 66, 76, 79, 66, 49];
  static const int keyBytes = 32;
  static const int nonceBytes = 12;
  static const int macBytes = 16;
  static const int frameHeaderBytes = 4 + nonceBytes + macBytes;
  static final AesGcm _cipher = AesGcm.with256bits();
  static final Random _random = Random.secure();

  /// 生成一次性 32 字节随机密钥。
  static List<int> generateKey() {
    final key = Uint8List(keyBytes);
    for (var i = 0; i < key.length; i++) {
      key[i] = _random.nextInt(256);
    }
    return key;
  }

  /// 按 [chunkSize] 分块加密；空明文也会产出一帧（空密文 + MAC）。
  static Future<Uint8List> encrypt({
    required List<int> plaintext,
    required List<int> key,
    int chunkSize = kHubBlobChunkSize,
  }) async {
    _validateKey(key);
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubBlobStagingException('invalid_args', '分块大小超出范围');
    }
    final secretKey = SecretKey(key);
    final out = BytesBuilder(copy: false)..add(magic);
    var index = 0;

    Future<void> encryptChunk(List<int> chunk) async {
      final nonce = _randomNonce();
      final box = await _cipher.encrypt(
        chunk,
        secretKey: secretKey,
        nonce: nonce,
        aad: utf8.encode('hub-blob-staging-v1|$index'),
      );
      final frameLength =
          nonce.length + box.cipherText.length + box.mac.bytes.length;
      final lengthBytes = ByteData(4)..setUint32(0, frameLength, Endian.big);
      out.add(lengthBytes.buffer.asUint8List());
      out.add(nonce);
      out.add(box.cipherText);
      out.add(box.mac.bytes);
      index++;
    }

    if (plaintext.isEmpty) {
      await encryptChunk(const <int>[]);
    } else {
      for (var offset = 0; offset < plaintext.length; offset += chunkSize) {
        final end = offset + chunkSize < plaintext.length
            ? offset + chunkSize
            : plaintext.length;
        await encryptChunk(plaintext.sublist(offset, end));
      }
    }
    return out.takeBytes();
  }

  /// 重组解密；长度/魔数/认证失败都抛 [HubBlobStagingException]。
  static Future<Uint8List> decrypt({
    required List<int> ciphertext,
    required List<int> key,
  }) async {
    _validateKey(key);
    final Uint8List data = ciphertext is Uint8List
        ? ciphertext
        : Uint8List.fromList(ciphertext);
    if (data.length < magic.length + frameHeaderBytes) {
      throw const HubBlobStagingException('bad_container', '密文容器过短');
    }
    for (var i = 0; i < magic.length; i++) {
      if (data[i] != magic[i]) {
        throw const HubBlobStagingException('bad_container', '密文容器魔数不匹配');
      }
    }
    final secretKey = SecretKey(key);
    final out = BytesBuilder(copy: false);
    final view = ByteData.sublistView(data);
    var offset = magic.length;
    var index = 0;
    var frames = 0;
    while (offset < data.length) {
      if (data.length - offset < 4) {
        throw const HubBlobStagingException('bad_container', '密文帧头不完整');
      }
      final frameLength = view.getUint32(offset, Endian.big);
      if (frameLength < nonceBytes + macBytes) {
        throw const HubBlobStagingException('bad_container', '密文帧长度非法');
      }
      final frameStart = offset + 4;
      final frameEnd = frameStart + frameLength;
      if (frameEnd > data.length) {
        throw const HubBlobStagingException('bad_container', '密文帧被截断');
      }
      final nonce = data.sublist(frameStart, frameStart + nonceBytes);
      final cipherLength = frameLength - nonceBytes - macBytes;
      final cipherText = data.sublist(
        frameStart + nonceBytes,
        frameStart + nonceBytes + cipherLength,
      );
      final mac = data.sublist(
        frameStart + nonceBytes + cipherLength,
        frameEnd,
      );
      final List<int> clearText;
      try {
        clearText = await _cipher.decrypt(
          SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
          secretKey: secretKey,
          aad: utf8.encode('hub-blob-staging-v1|$index'),
        );
      } on Object {
        throw const HubBlobStagingException(
          'decrypt_failed',
          '密文认证失败（密钥错误或数据被篡改）',
        );
      }
      out.add(clearText);
      frames++;
      index++;
      offset = frameEnd;
    }
    if (frames == 0) {
      throw const HubBlobStagingException('bad_container', '密文容器没有数据帧');
    }
    return out.takeBytes();
  }

  /// 不实际加密即可预算容器大小（用于签发 ticket 时绑定密文大小）。
  static int cipherSizeFor(
    int plaintextSize, {
    int chunkSize = kHubBlobChunkSize,
  }) {
    if (plaintextSize < 0) {
      throw const HubBlobStagingException('invalid_args', '明文大小不能为负');
    }
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubBlobStagingException('invalid_args', '分块大小超出范围');
    }
    final frames = plaintextSize == 0
        ? 1
        : (plaintextSize + chunkSize - 1) ~/ chunkSize;
    return magic.length + plaintextSize + frames * frameHeaderBytes;
  }

  static void _validateKey(List<int> key) {
    if (key.length != keyBytes) {
      throw HubBlobStagingException('invalid_args', '端侧加密密钥必须是 $keyBytes 字节');
    }
  }

  static Uint8List _randomNonce() {
    final nonce = Uint8List(nonceBytes);
    for (var i = 0; i < nonce.length; i++) {
      nonce[i] = _random.nextInt(256);
    }
    return nonce;
  }
}

/// 进程内已启用 R2 暂存的 Hub 侧客户端登记表。
///
/// daemon 构造 [HubBlobStagingClient] 时带 Hub 鉴权头会自动登记，现有
/// [HubBlobTransferService] 收到 peer 的暂存请求时据此懒加载协调器；
/// 未启用暂存（没有带鉴权头的客户端）时解析为 null，链路分块行为不变。
abstract final class HubBlobStagingHubRegistry {
  static final List<HubBlobStagingClient> _clients = <HubBlobStagingClient>[];

  static void _register(HubBlobStagingClient client) {
    _clients.remove(client);
    _clients.add(client);
  }

  static void _unregister(HubBlobStagingClient client) {
    _clients.remove(client);
  }

  /// 最近构造且未释放的 Hub 侧暂存客户端；无则返回 null。
  static HubBlobStagingClient? get activeHubClient {
    for (final client in _clients.reversed) {
      if (!client._disposed) {
        return client;
      }
    }
    return null;
  }
}

/// Hub R2 临时加密投递客户端（方案 A）。
///
/// 云端只做密文暂存：签发 ticket、接收/返回密文、按 TTL 清理；加解密、
/// 附件摘要与落本地仓都在端侧完成，并与 [HubAttachmentStore] 的
/// attachmentId / sha256 / size 契约对齐。
class HubBlobStagingClient {
  HubBlobStagingClient({
    required this.baseUri,
    Map<String, dynamic> headers = const <String, dynamic>{},
    http.Client? httpClient,
    DateTime Function()? clock,
    this.requestTimeout = const Duration(minutes: 5),
  }) : _client = httpClient ?? http.Client(),
       _ownsClient = httpClient == null,
       _headers = <String, String>{
         for (final entry in headers.entries)
           if ('${entry.value}'.isNotEmpty) entry.key: '${entry.value}',
       },
       _clock = clock ?? DateTime.now {
    if (_headers.isNotEmpty) {
      HubBlobStagingHubRegistry._register(this);
    }
  }

  final Uri baseUri;
  final Duration requestTimeout;
  final http.Client _client;
  final bool _ownsClient;
  final Map<String, String> _headers;
  final DateTime Function() _clock;

  int _pending = 0;
  bool _disposed = false;

  /// 当前进行中的临时投递操作数（daemon 诊断用）。
  int get pendingOperations => _pending;

  Future<T> _track<T>(Future<T> Function() action) async {
    _pending++;
    try {
      return await action();
    } finally {
      _pending--;
    }
  }

  Uri _stageUri([String? ticket]) {
    final basePath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    final path =
        '$basePath/api/hub/blobs/stage${ticket == null || ticket.isEmpty ? '' : '/$ticket'}';
    return baseUri.replace(path: path, query: '', fragment: '');
  }

  Map<String, String> _bindingHeaders(HubBlobStagingTicket ticket) =>
      <String, String>{
        'x-hub-id': ticket.hubId,
        'x-attachment-id': ticket.attachmentId,
        'x-blob-sha256': ticket.sha256,
        'x-blob-size': '${ticket.size}',
      };

  /// 签发短时一次性 `put` / `get` ticket（需 Hub 凭据）。
  Future<HubBlobStagingTicket> issueTicket({
    required String hubId,
    required String attachmentId,
    required String sha256,
    required int size,
    required String direction,
    int cipherSize = 0,
    int? ttlSeconds,
  }) async {
    if (direction != 'put' && direction != 'get') {
      throw HubBlobStagingException(
        'invalid_args',
        'direction 只能是 put 或 get：$direction',
      );
    }
    return _track(() async {
      final request = http.Request('POST', _stageUri())
        ..headers.addAll(_headers)
        ..headers['content-type'] = 'application/json; charset=utf-8'
        ..body = jsonEncode(<String, dynamic>{
          'hubId': hubId,
          'attachmentId': attachmentId,
          'sha256': sha256.trim().toLowerCase(),
          'size': size,
          'direction': direction,
          if (cipherSize > 0) 'cipherSize': cipherSize,
          if (ttlSeconds != null) 'ttlSeconds': ttlSeconds,
        });
      final response = await _send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _errorFromResponse(response);
      }
      final decoded = _decodeJsonObject(response.bodyBytes);
      return HubBlobStagingTicket.fromJson(decoded);
    });
  }

  Future<HubBlobStagingTicket> issuePutTicket({
    required String hubId,
    required String attachmentId,
    required String sha256,
    required int size,
    int cipherSize = 0,
    int? ttlSeconds,
  }) => issueTicket(
    hubId: hubId,
    attachmentId: attachmentId,
    sha256: sha256,
    size: size,
    direction: 'put',
    cipherSize: cipherSize,
    ttlSeconds: ttlSeconds,
  );

  Future<HubBlobStagingTicket> issueGetTicket({
    required String hubId,
    required String attachmentId,
    required String sha256,
    required int size,
    int cipherSize = 0,
    int? ttlSeconds,
  }) => issueTicket(
    hubId: hubId,
    attachmentId: attachmentId,
    sha256: sha256,
    size: size,
    direction: 'get',
    cipherSize: cipherSize,
    ttlSeconds: ttlSeconds,
  );

  /// 向 ticket 路由 PUT 密文；[put] ticket 由对端调用，[get] ticket 由 Hub
  /// 携带凭据调用（服务端按方向校验）。
  Future<void> uploadCiphertext(
    HubBlobStagingTicket ticket,
    List<int> ciphertext,
  ) {
    if (_clock().millisecondsSinceEpoch >= ticket.expiresAtMs) {
      return Future<void>.error(
        const HubBlobStagingException('expired', 'ticket 已过期'),
      );
    }
    return _track(() async {
      final request = http.Request('PUT', _stageUri(ticket.ticket))
        ..headers.addAll(_headers)
        ..headers.addAll(_bindingHeaders(ticket))
        ..headers['content-type'] = 'application/octet-stream'
        ..bodyBytes = ciphertext is Uint8List
            ? ciphertext
            : Uint8List.fromList(ciphertext);
      if (ticket.cipherSize > 0 &&
          ticket.cipherSize != request.bodyBytes.length) {
        throw HubBlobStagingException(
          'size_mismatch',
          '待上传密文大小 ${request.bodyBytes.length} 与 ticket 绑定 '
              '${ticket.cipherSize} 不一致',
        );
      }
      final response = await _send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _errorFromResponse(response);
      }
    });
  }

  /// GET 密文；[get] ticket 由接收端直接调用，[put] ticket 由 Hub 带凭据取回。
  Future<Uint8List> downloadCiphertext(HubBlobStagingTicket ticket) {
    if (_clock().millisecondsSinceEpoch >= ticket.expiresAtMs) {
      return Future<Uint8List>.error(
        const HubBlobStagingException('expired', 'ticket 已过期'),
      );
    }
    return _track(() async {
      final request = http.Request('GET', _stageUri(ticket.ticket))
        ..headers.addAll(_headers)
        ..headers.addAll(_bindingHeaders(ticket));
      final response = await _send(request);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _errorFromResponse(response);
      }
      return response.bodyBytes;
    });
  }

  /// 作废 ticket 并让云端删除暂存对象（幂等：404/410 视为已清理）。
  Future<void> abortTicket(String ticket) => _track(() async {
    final request = http.Request('DELETE', _stageUri(ticket))
      ..headers.addAll(_headers);
    final response = await _send(request);
    if ((response.statusCode >= 200 && response.statusCode < 300) ||
        response.statusCode == 404 ||
        response.statusCode == 410) {
      return;
    }
    throw _errorFromResponse(response);
  });

  /// 端侧加密后上传到 `put` ticket（发送端 → Hub 场景）。
  Future<int> uploadEncryptedToPutTicket({
    required HubBlobStagingTicket ticket,
    required List<int> plaintext,
    required List<int> key,
    int chunkSize = kHubBlobChunkSize,
  }) async {
    if (ticket.direction != 'put') {
      throw HubBlobStagingException(
        'invalid_args',
        '期望 put ticket，收到 ${ticket.direction}',
      );
    }
    final ciphertext = await HubBlobStagingCrypto.encrypt(
      plaintext: plaintext,
      key: key,
      chunkSize: chunkSize,
    );
    await uploadCiphertext(ticket, ciphertext);
    return ciphertext.length;
  }

  /// 下载并解密（对端接收 Hub 的 `get` ticket 场景）；校验摘要与大小。
  Future<Uint8List> downloadAndDecrypt({
    required HubBlobStagingTicket ticket,
    required List<int> key,
  }) async {
    if (_clock().millisecondsSinceEpoch >= ticket.expiresAtMs) {
      throw const HubBlobStagingException('expired', 'ticket 已过期');
    }
    if (ticket.direction != 'get') {
      throw HubBlobStagingException(
        'invalid_args',
        '期望 get ticket，收到 ${ticket.direction}',
      );
    }
    final ciphertext = await downloadCiphertext(ticket);
    final plaintext = await HubBlobStagingCrypto.decrypt(
      ciphertext: ciphertext,
      key: key,
    );
    _verifyPlaintext(
      plaintext: plaintext,
      expectedSha256: ticket.sha256,
      expectedSize: ticket.size,
    );
    return plaintext;
  }

  /// Hub 侧：把本地附件端侧加密并暂存到 R2，返回 ticket（给接收端）与密钥
  /// （调用方必须经 HubLink 会话帧另行传递，不能交给云端）。
  Future<HubBlobStagingOffer> stageAttachmentDownloadFromStore({
    required HubAttachmentStore store,
    required String attachmentId,
    required String hubId,
    List<int>? key,
    int chunkSize = kHubBlobChunkSize,
    int? ttlSeconds,
  }) async {
    final attachment = store.getById(attachmentId);
    if (attachment == null) {
      throw HubBlobStagingException('not_found', '附件不存在：$attachmentId');
    }
    final bytes = await store.readBytes(attachmentId);
    if (bytes.length != attachment.size) {
      throw HubBlobStagingException(
        'blob_digest_mismatch',
        '本地附件大小与索引不一致：${bytes.length} / ${attachment.size}',
      );
    }
    final actualDigest = crypto.sha256.convert(bytes).toString();
    if (actualDigest != attachment.sha256) {
      throw const HubBlobStagingException(
        'blob_digest_mismatch',
        '本地附件摘要与索引不一致',
      );
    }
    final encryptionKey = key ?? HubBlobStagingCrypto.generateKey();
    final ciphertext = await HubBlobStagingCrypto.encrypt(
      plaintext: bytes,
      key: encryptionKey,
      chunkSize: chunkSize,
    );
    final ticket = await issueGetTicket(
      hubId: hubId,
      attachmentId: attachment.id,
      sha256: attachment.sha256,
      size: attachment.size,
      cipherSize: ciphertext.length,
      ttlSeconds: ttlSeconds,
    );
    await uploadCiphertext(ticket, ciphertext);
    return HubBlobStagingOffer(
      ticket: ticket,
      key: encryptionKey,
      attachmentId: attachment.id,
      sha256: attachment.sha256,
      size: attachment.size,
      cipherSize: ciphertext.length,
    );
  }

  /// Hub 侧：取回对端上传到 `put` ticket 的密文，端侧解密并校验摘要、
  /// 写入本地内容寻址仓（对齐 [HubAttachmentStore] 的 attachmentId/sha256）。
  Future<HubAttachment> fetchStagedUploadToStore({
    required HubAttachmentStore store,
    required HubBlobStagingTicket ticket,
    required List<int> key,
    String mime = '',
    String name = '',
    String source = 'staging:r2',
  }) async {
    if (ticket.direction != 'put') {
      throw HubBlobStagingException(
        'invalid_args',
        '期望 put ticket，收到 ${ticket.direction}',
      );
    }
    final ciphertext = await downloadCiphertext(ticket);
    final plaintext = await HubBlobStagingCrypto.decrypt(
      ciphertext: ciphertext,
      key: key,
    );
    _verifyPlaintext(
      plaintext: plaintext,
      expectedSha256: ticket.sha256,
      expectedSize: ticket.size,
    );
    final attachment = await store.putBytes(
      plaintext,
      mime: mime,
      name: name,
      source: source,
    );
    if (attachment.sha256 != ticket.sha256) {
      throw const HubBlobStagingException(
        'blob_digest_mismatch',
        '落库后的附件摘要与 ticket 不一致',
      );
    }
    return attachment;
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    HubBlobStagingHubRegistry._unregister(this);
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<http.Response> _send(http.Request request) async {
    final streamed = await _client.send(request).timeout(requestTimeout);
    return http.Response.fromStream(streamed).timeout(requestTimeout);
  }

  HubBlobStagingException _errorFromResponse(http.Response response) {
    String code = 'http_${response.statusCode}';
    String message = '云端临时投递请求失败（HTTP ${response.statusCode}）';
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map) {
        final serverCode = decoded['code'];
        final serverMessage = decoded['error'];
        if (serverCode is String && serverCode.isNotEmpty) {
          code = serverCode;
        }
        if (serverMessage is String && serverMessage.isNotEmpty) {
          message = serverMessage;
        }
      }
    } on Object {
      // 非 JSON 错误体保留默认文案。
    }
    return HubBlobStagingException(
      code,
      message,
      statusCode: response.statusCode,
    );
  }

  static Map<String, dynamic> _decodeJsonObject(List<int> bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const HubBlobStagingException('bad_response', '云端响应不是合法 JSON');
    }
    if (decoded is! Map) {
      throw const HubBlobStagingException('bad_response', '云端响应不是 JSON 对象');
    }
    return Map<String, dynamic>.from(decoded);
  }

  static void _verifyPlaintext({
    required List<int> plaintext,
    required String expectedSha256,
    required int expectedSize,
  }) {
    if (plaintext.length != expectedSize) {
      throw HubBlobStagingException(
        'size_mismatch',
        '解密后大小 ${plaintext.length} 与声明 $expectedSize 不一致',
      );
    }
    final actual = crypto.sha256.convert(plaintext).toString();
    if (actual != expectedSha256) {
      throw HubBlobStagingException(
        'blob_digest_mismatch',
        '解密后摘要 $actual 与声明 $expectedSha256 不一致',
      );
    }
  }
}

String _stageText(Object? raw) => raw is String ? raw.trim() : '';
