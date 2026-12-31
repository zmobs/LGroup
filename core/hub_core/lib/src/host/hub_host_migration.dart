import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../backup/hub_backup_crypto.dart';
import '../daemon/hub_logger.dart';
import '../daemon/single_instance_lock.dart';
import '../hub_paths.dart';
import '../hub_version.dart';
import '../link/hub_keys.dart';
import '../storage/hub_database.dart';
import '../storage/schema.dart';

/// Host 迁移/交接业务错误（控制命令层转成 `HubControlException`）。
class HubHostMigrationException implements Exception {
  const HubHostMigrationException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubHostMigrationException($code): $message';
}

/// 旧主机只读交接状态（持久化在 `hub_meta` 的 `handoff_*` 键）。
abstract final class HubHostHandoff {
  static const String stateKey = 'handoff_state';
  static const String atKey = 'handoff_at';
  static const String migratedToKey = 'handoff_migrated_to';
  static const String noteKey = 'handoff_note';
  static const String readonlyState = 'readonly';

  static bool isReadOnly(HubDatabase db) =>
      (db.readMeta(stateKey) ?? '').trim() == readonlyState;

  static Map<String, dynamic> snapshot(HubDatabase? db) {
    final readOnly = db != null && isReadOnly(db);
    final atRaw = db?.readMeta(atKey) ?? '';
    return <String, dynamic>{
      'readOnly': readOnly,
      'state': readOnly ? readonlyState : 'active',
      'migratedTo': db?.readMeta(migratedToKey) ?? '',
      'at': int.tryParse(atRaw),
      'note': db?.readMeta(noteKey) ?? '',
    };
  }

  static Map<String, dynamic> enter(
    HubDatabase db, {
    required int nowMs,
    String migratedTo = '',
    String note = '',
  }) {
    db.transaction(() {
      db.writeMeta(stateKey, readonlyState);
      db.writeMeta(atKey, '$nowMs');
      db.writeMeta(migratedToKey, migratedTo.trim());
      db.writeMeta(noteKey, note.trim());
    });
    return snapshot(db);
  }

  static Map<String, dynamic> cancel(HubDatabase db) {
    db.transaction(() {
      db.raw.execute("DELETE FROM hub_meta WHERE key LIKE 'handoff_%'");
    });
    return snapshot(db);
  }
}

/// Host 迁移包格式（`LGHUBMIG1` 二进制信封）。
///
/// 布局：`magic(10) || headerLen(4, big-endian) || headerJson || ciphertext`。
/// - header 明文只放版本/身份/清单/校验和与 KDF 参数，不含文件内容或密钥；
/// - ciphertext 是 `HubBackupCrypto.encryptItem` 输出（`nonce(12)||cipher||mac(16)`），
///   密钥由用户口令经 PBKDF2-HMAC-SHA256 派生，AAD 绑定 hubId/epoch/格式版本；
/// - 明文载荷是简单的条目归档：`pathLen(4)||path||size(8)||bytes`。
final class HubHostMigration {
  HubHostMigration._();

  static const String formatName = 'lgroup-hub-migration';
  static const int formatVersion = 1;
  static const int kdfIterations = 120000;
  static const int _maxKdfIterations = 2000000;
  static const List<int> _magic = <int>[
    0x4c,
    0x47,
    0x48,
    0x55,
    0x42,
    0x4d,
    0x49,
    0x47,
    0x31,
    0x0a,
  ];
  static final Random _random = Random.secure();
  static final RegExp _attachmentEntryPattern = RegExp(
    r'^attachments/([0-9a-f]{2})/([0-9a-f]{64})$',
  );
  static const Set<String> _allowedRootEntries = <String>{
    'hub.db',
    'identity.json',
    'backup.key.json',
    'llm.json',
  };

  static String _sha256Hex(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString();

  static Uint8List _u32(int value) {
    final data = Uint8List(4);
    ByteData.sublistView(data).setUint32(0, value, Endian.big);
    return data;
  }

  static Uint8List _u64(int value) {
    final data = Uint8List(8);
    ByteData.sublistView(data).setUint64(0, value, Endian.big);
    return data;
  }

  static List<int> _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < out.length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  static String _generateTerminalId(int nowMs) {
    final suffix = _randomBytes(6)
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'term_host_${nowMs.toRadixString(36)}_$suffix';
  }

  static List<int> _aadFor({
    required String hubId,
    required int epoch,
    required int format,
  }) => utf8.encode(
    '${formatName.replaceAll('-', '-')}-v$format|$hubId|$epoch|$format',
  );

  /// 校验附件仓一致性：每条 `state=local` 的索引都必须有对应文件且 sha256/size 一致。
  static Future<List<String>> validateAttachments(
    HubDatabase db,
    HubPaths paths,
  ) async {
    final rows = db.raw.select(
      "SELECT id, sha256, size FROM attachments WHERE state = 'local'",
    );
    final missing = <String>[];
    final corrupt = <String>[];
    final shas = <String>[];
    for (final row in rows) {
      final sha = '${row['sha256'] ?? ''}'.trim().toLowerCase();
      final expectedSize = (row['size'] as int?) ?? 0;
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
        corrupt.add('${row['id']}: 非法 sha256=$sha');
        continue;
      }
      shas.add(sha);
      final file = paths.attachmentFile(sha);
      if (!await file.exists()) {
        missing.add(sha);
        continue;
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != expectedSize || _sha256Hex(bytes) != sha) {
        corrupt.add(sha);
      }
    }
    if (missing.isNotEmpty || corrupt.isNotEmpty) {
      final parts = <String>[];
      if (missing.isNotEmpty) {
        parts.add('缺失 ${missing.length} 个：${missing.take(5).join(', ')}');
      }
      if (corrupt.isNotEmpty) {
        parts.add('损坏 ${corrupt.length} 个：${corrupt.take(5).join(', ')}');
      }
      throw HubHostMigrationException(
        'attachment_missing',
        '附件仓一致性校验失败，已终止迁移（${parts.join('；')}）',
      );
    }
    shas.sort();
    return shas;
  }

  static Future<Map<String, List<int>>> _collectAttachmentFiles(
    HubPaths paths,
  ) async {
    final result = <String, List<int>>{};
    final dir = paths.attachmentsDirectory;
    if (!await dir.exists()) {
      return result;
    }
    final files = <File>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final name = p.basename(file.path);
      final parent = p.basename(file.parent.path);
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(name) ||
          parent != name.substring(0, 2)) {
        continue;
      }
      result['attachments/$parent/$name'] = await file.readAsBytes();
    }
    return result;
  }

  static Future<void> _addOptionalFile(
    Map<String, List<int>> entries,
    File file,
    String entryPath,
  ) async {
    if (await file.exists()) {
      entries[entryPath] = await file.readAsBytes();
    }
  }

  static List<int> _packArchive(Map<String, List<int>> entries) {
    final out = BytesBuilder(copy: false);
    final ordered = <String>[
      if (entries.containsKey('hub.db')) 'hub.db',
      ...(entries.keys.where((key) => key != 'hub.db').toList()..sort()),
    ];
    for (final path in ordered) {
      final data = entries[path]!;
      final nameBytes = utf8.encode(path);
      out.add(_u32(nameBytes.length));
      out.add(nameBytes);
      out.add(_u64(data.length));
      out.add(data);
    }
    return out.takeBytes();
  }

  static Map<String, List<int>> _unpackArchive(List<int> raw) {
    final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
    final entries = <String, List<int>>{};
    var offset = 0;
    while (offset < bytes.length) {
      if (offset + 4 > bytes.length) {
        throw const HubHostMigrationException('corrupt_package', '迁移包载荷归档截断');
      }
      final nameLength = ByteData.sublistView(
        bytes,
        offset,
        offset + 4,
      ).getUint32(0);
      offset += 4;
      if (nameLength == 0 ||
          nameLength > 512 ||
          offset + nameLength > bytes.length) {
        throw const HubHostMigrationException('corrupt_package', '迁移包条目路径长度非法');
      }
      final String name;
      try {
        name = utf8.decode(bytes.sublist(offset, offset + nameLength));
      } on FormatException {
        throw const HubHostMigrationException(
          'corrupt_package',
          '迁移包条目路径不是合法 UTF-8',
        );
      }
      offset += nameLength;
      if (offset + 8 > bytes.length) {
        throw const HubHostMigrationException('corrupt_package', '迁移包条目大小截断');
      }
      final size = ByteData.sublistView(bytes, offset, offset + 8).getUint64(0);
      offset += 8;
      if (size < 0 || size > bytes.length - offset) {
        throw const HubHostMigrationException('corrupt_package', '迁移包条目内容截断');
      }
      if (!_isSafeEntryPath(name)) {
        throw HubHostMigrationException('corrupt_package', '迁移包条目路径非法：$name');
      }
      if (entries.containsKey(name)) {
        throw HubHostMigrationException('corrupt_package', '迁移包条目重复：$name');
      }
      entries[name] = Uint8List.fromList(bytes.sublist(offset, offset + size));
      offset += size;
    }
    return entries;
  }

  static bool _isSafeEntryPath(String path) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains('\\') ||
        path.contains('..')) {
      return false;
    }
    if (_allowedRootEntries.contains(path)) {
      return true;
    }
    final match = _attachmentEntryPattern.firstMatch(path);
    if (match == null) {
      return false;
    }
    final prefix = match.group(1)!;
    final sha = match.group(2)!;
    return sha.startsWith(prefix);
  }

  static Map<String, dynamic> _encodeHeader(Map<String, dynamic> header) {
    return header;
  }

  static Map<String, dynamic> _parseHeader(List<int> bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on Object {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包头部不是合法 JSON',
      );
    }
    if (decoded is! Map) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包头部不是 JSON 对象',
      );
    }
    final map = Map<String, dynamic>.from(decoded);
    final format = map['format'];
    if (format != formatName) {
      throw HubHostMigrationException('corrupt_package', '迁移包格式标识不支持：$format');
    }
    final version = map['formatVersion'];
    if (version is! int) {
      throw const HubHostMigrationException('corrupt_package', '迁移包缺少格式版本');
    }
    if (version != formatVersion) {
      throw HubHostMigrationException(
        'unsupported_version',
        '迁移包格式版本不支持：$version（当前支持 $formatVersion）',
      );
    }
    final hubId = map['hubId'];
    final epoch = map['epoch'];
    if (hubId is! String ||
        hubId.trim().isEmpty ||
        epoch is! int ||
        epoch < 1) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包头部缺少 hubId/epoch',
      );
    }
    final schema = map['schemaVersion'];
    if (schema is! int || schema < 1) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包头部缺少 schemaVersion',
      );
    }
    final iterations = map['iterations'];
    if (iterations is! int ||
        iterations < 1 ||
        iterations > _maxKdfIterations) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包 KDF 迭代次数非法',
      );
    }
    final manifest = map['manifest'];
    if (manifest is! List) {
      throw const HubHostMigrationException('corrupt_package', '迁移包头部缺少清单');
    }
    return map;
  }

  static ({Map<String, dynamic> header, List<int> headerBytes, Uint8List blob})
  _readEnvelope(List<int> rawBytes) {
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : Uint8List.fromList(rawBytes);
    if (bytes.length < _magic.length + 4) {
      throw const HubHostMigrationException('corrupt_package', '迁移包过短');
    }
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) {
        throw const HubHostMigrationException('corrupt_package', '迁移包魔数不匹配');
      }
    }
    final headerLen = ByteData.sublistView(
      bytes,
      _magic.length,
      _magic.length + 4,
    ).getUint32(0);
    final headerStart = _magic.length + 4;
    final headerEnd = headerStart + headerLen;
    if (headerLen == 0 || headerEnd > bytes.length) {
      throw const HubHostMigrationException('corrupt_package', '迁移包头部长度非法');
    }
    final headerBytes = bytes.sublist(headerStart, headerEnd);
    final header = _parseHeader(headerBytes);
    final blob = Uint8List.fromList(bytes.sublist(headerEnd));
    final expectedSha = '${header['ciphertextSha256'] ?? ''}'.trim();
    if (expectedSha.isEmpty || _sha256Hex(blob) != expectedSha) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包密文校验和不匹配（包被篡改或损坏）',
      );
    }
    final cipher = '${header['cipher'] ?? ''}'.trim();
    if (cipher != 'aes-256-gcm') {
      throw HubHostMigrationException(
        'unsupported_version',
        '迁移包加密算法不支持：$cipher',
      );
    }
    final kdf = '${header['kdf'] ?? ''}'.trim();
    if (kdf != 'pbkdf2-hmac-sha256') {
      throw HubHostMigrationException(
        'unsupported_version',
        '迁移包 KDF 不支持：$kdf',
      );
    }
    return (header: header, headerBytes: headerBytes, blob: blob);
  }

  static Future<List<int>> _deriveKey({
    required String passphrase,
    required List<int> salt,
    required int iterations,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: HubBackupCrypto.keyBytes * 8,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  /// 读取迁移包头部元数据（不解密）；用于 `verify` 与导入前检查。
  static Future<Map<String, dynamic>> readMetadata(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw HubHostMigrationException('not_found', '迁移包不存在：$filePath');
    }
    final envelope = _readEnvelope(await file.readAsBytes());
    final header = envelope.header;
    return <String, dynamic>{
      'format': header['format'],
      'formatVersion': header['formatVersion'],
      'hubVersion': header['hubVersion'],
      'schemaVersion': header['schemaVersion'],
      'hubId': header['hubId'],
      'epoch': header['epoch'],
      'primaryTerminalId': header['primaryTerminalId'] ?? '',
      'createdAt': header['createdAt'],
      'identityIncluded': header['identityIncluded'] == true,
      'cipher': header['cipher'],
      'kdf': header['kdf'],
      'iterations': header['iterations'],
      'manifest': header['manifest'],
      'bytes': await file.length(),
    };
  }

  /// 导出离线加密迁移包（需要传入当前活动数据库；快照用 SQLite `VACUUM INTO` 保证一致）。
  static Future<Map<String, dynamic>> exportPackage({
    required HubDatabase db,
    required HubPaths paths,
    required String filePath,
    required String passphrase,
    bool includeIdentity = false,
    HubLogger? logger,
    DateTime Function()? clock,
  }) async {
    final target = filePath.trim();
    if (target.isEmpty) {
      throw const HubHostMigrationException('invalid_args', '缺少导出文件路径');
    }
    if (passphrase.isEmpty) {
      throw const HubHostMigrationException('invalid_args', '导出迁移包必须提供口令');
    }
    final identity = db.ensureIdentity(
      nowMs: (clock ?? DateTime.now)().millisecondsSinceEpoch,
    );
    final hubId = identity.hubId;
    final epoch = identity.epoch;
    final schemaVersion = db.schemaVersion;

    await validateAttachments(db, paths);

    final now = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final entries = <String, List<int>>{};
    final temp = await Directory.systemTemp.createTemp('hub_host_export_');
    try {
      final snapshot = File(p.join(temp.path, 'hub.db'));
      final escaped = snapshot.path.replaceAll("'", "''");
      db.raw.execute("VACUUM INTO '$escaped'");
      entries['hub.db'] = await snapshot.readAsBytes();
    } finally {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    }
    entries.addAll(await _collectAttachmentFiles(paths));
    await _addOptionalFile(entries, paths.backupKeyFile, 'backup.key.json');
    await _addOptionalFile(entries, paths.llmConfigFile, 'llm.json');
    if (includeIdentity) {
      await _addOptionalFile(entries, paths.identityFile, 'identity.json');
    }

    final manifest = <Map<String, dynamic>>[
      for (final path in entries.keys.toList()..sort())
        <String, dynamic>{
          'path': path,
          'size': entries[path]!.length,
          'sha256': _sha256Hex(entries[path]!),
        },
    ];
    final archive = _packArchive(entries);
    final salt = _randomBytes(16);
    final key = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: kdfIterations,
    );
    final aad = _aadFor(hubId: hubId, epoch: epoch, format: formatVersion);
    final Uint8List cipherBlob;
    try {
      cipherBlob = await HubBackupCrypto.encryptItem(
        plaintext: archive,
        key: key,
        aad: aad,
      );
    } on HubBackupException catch (error) {
      throw HubHostMigrationException(
        'export_failed',
        '加密迁移包失败：${error.message}',
      );
    }
    final header = _encodeHeader(<String, dynamic>{
      'format': formatName,
      'formatVersion': formatVersion,
      'hubVersion': kHubCoreVersion,
      'schemaVersion': schemaVersion,
      'hubId': hubId,
      'epoch': epoch,
      'primaryTerminalId': identity.primaryTerminalId,
      'createdAt': now,
      'identityIncluded': includeIdentity,
      'kdf': 'pbkdf2-hmac-sha256',
      'iterations': kdfIterations,
      'salt': base64Encode(salt),
      'cipher': 'aes-256-gcm',
      'ciphertextSha256': _sha256Hex(cipherBlob),
      'manifest': manifest,
    });
    final headerBytes = utf8.encode(jsonEncode(header));
    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(_u32(headerBytes.length))
      ..add(headerBytes)
      ..add(cipherBlob);
    final file = File(target);
    await file.parent.create(recursive: true);
    final tmp = File(
      p.join(
        file.parent.path,
        '.migration.${DateTime.now().microsecondsSinceEpoch}.tmp',
      ),
    );
    await tmp.writeAsBytes(out.takeBytes(), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', <String>['600', tmp.path]);
      } on Object {
        // 权限收紧失败不阻断导出，目录仍在用户数据目录下。
      }
    }
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
    logger?.info(
      'HubHost',
      '导出迁移包 file=$target hubId=$hubId epoch=$epoch '
          'files=${manifest.length} identity=$includeIdentity',
    );
    return <String, dynamic>{
      'ok': true,
      'filePath': file.path,
      'hubId': hubId,
      'epoch': epoch,
      'primaryTerminalId': identity.primaryTerminalId,
      'schemaVersion': schemaVersion,
      'hubVersion': kHubCoreVersion,
      'identityIncluded': includeIdentity,
      'files': manifest.length,
      'manifest': manifest,
      'bytes': await file.length(),
    };
  }

  static Future<({Map<String, dynamic> header, Map<String, List<int>> entries})>
  _decodePackage({required String filePath, required String passphrase}) async {
    if (passphrase.isEmpty) {
      throw const HubHostMigrationException('invalid_args', '必须提供迁移包口令');
    }
    final file = File(filePath);
    if (!await file.exists()) {
      throw HubHostMigrationException('not_found', '迁移包不存在：$filePath');
    }
    final envelope = _readEnvelope(await file.readAsBytes());
    final header = envelope.header;
    final List<int> salt;
    try {
      salt = base64Decode('${header['salt'] ?? ''}');
    } on Object {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包 salt 不是合法 base64',
      );
    }
    if (salt.length < 8) {
      throw const HubHostMigrationException('corrupt_package', '迁移包 salt 过短');
    }
    final iterations = header['iterations'] as int;
    final key = await _deriveKey(
      passphrase: passphrase,
      salt: salt,
      iterations: iterations,
    );
    final hubId = header['hubId'] as String;
    final epoch = header['epoch'] as int;
    final aad = _aadFor(hubId: hubId, epoch: epoch, format: formatVersion);
    final List<int> archive;
    try {
      archive = await HubBackupCrypto.decryptItem(
        ciphertext: envelope.blob,
        key: key,
        aad: aad,
      );
    } on HubBackupException {
      throw const HubHostMigrationException('bad_passphrase', '迁移包口令错误或数据被篡改');
    }
    final entries = _unpackArchive(archive);
    final rawManifest = header['manifest'] as List;
    final expectedPaths = <String>{};
    for (final item in rawManifest) {
      if (item is! Map) {
        throw const HubHostMigrationException('corrupt_package', '迁移包清单条目非法');
      }
      final map = Map<String, dynamic>.from(item);
      final path = '${map['path'] ?? ''}';
      final size = map['size'];
      final sha = '${map['sha256'] ?? ''}';
      if (!_isSafeEntryPath(path) ||
          size is! int ||
          size < 0 ||
          sha.length != 64) {
        throw HubHostMigrationException('corrupt_package', '迁移包清单字段非法：$path');
      }
      if (!expectedPaths.add(path)) {
        throw HubHostMigrationException('corrupt_package', '迁移包清单路径重复：$path');
      }
      final data = entries[path];
      if (data == null || data.length != size || _sha256Hex(data) != sha) {
        throw HubHostMigrationException('corrupt_package', '迁移包条目校验失败：$path');
      }
    }
    if (entries.length != expectedPaths.length ||
        !entries.containsKey('hub.db')) {
      throw const HubHostMigrationException(
        'corrupt_package',
        '迁移包清单与内容不一致或缺少 hub.db',
      );
    }
    return (header: header, entries: entries);
  }

  /// 校验迁移包完整性（可选口令：提供口令会完整解密校验每个文件）。
  static Future<Map<String, dynamic>> verifyPackage({
    required String filePath,
    String? passphrase,
  }) async {
    final metadata = await readMetadata(filePath);
    if (passphrase == null || passphrase.isEmpty) {
      return <String, dynamic>{'ok': true, 'decrypted': false, ...metadata};
    }
    final decoded = await _decodePackage(
      filePath: filePath,
      passphrase: passphrase,
    );
    return <String, dynamic>{
      'ok': true,
      'decrypted': true,
      'hubId': decoded.header['hubId'],
      'epoch': decoded.header['epoch'],
      'primaryTerminalId': decoded.header['primaryTerminalId'] ?? '',
      'schemaVersion': decoded.header['schemaVersion'],
      'hubVersion': decoded.header['hubVersion'],
      'identityIncluded': decoded.header['identityIncluded'] == true,
      'files': decoded.entries.length,
      'manifest': decoded.header['manifest'],
      'bytes': await File(filePath).length(),
    };
  }

  static Future<void> _backupIfExists(File file, String suffix) async {
    if (await file.exists()) {
      await file.copy('${file.path}.bak.$suffix');
    }
  }

  /// 导入迁移包到目标数据目录。
  ///
  /// - 默认新主机生成新设备身份密钥（不复制旧私钥），`epoch = 旧 epoch + 1`；
  /// - 目标已有 `hub.db` 时默认拒绝，`force=true` 先备份旧库再覆盖；
  /// - 先在临时目录校验/升级/改写元数据，最后再提交，失败不破坏已有目标。
  static Future<Map<String, dynamic>> importPackage({
    required String filePath,
    required String passphrase,
    required HubPaths targetPaths,
    bool force = false,
    String? primaryTerminalId,
    bool reuseIdentity = false,
    HubLogger? logger,
    DateTime Function()? clock,
  }) async {
    final nowMs = (clock ?? DateTime.now)().millisecondsSinceEpoch;
    final decoded = await _decodePackage(
      filePath: filePath,
      passphrase: passphrase,
    );
    final header = decoded.header;
    final entries = decoded.entries;
    final headerHubId = header['hubId'] as String;
    final headerEpoch = header['epoch'] as int;
    if (reuseIdentity && !entries.containsKey('identity.json')) {
      throw const HubHostMigrationException(
        'invalid_args',
        '请求复用旧身份密钥，但迁移包不含 identity.json（导出时需 --include-identity）',
      );
    }

    final dataDir = targetPaths.dataDirectory;
    await dataDir.create(recursive: true);
    final lock = SingleInstanceLock(targetPaths.lockFile);
    if (!lock.tryAcquire()) {
      throw const HubHostMigrationException(
        'target_in_use',
        '目标数据目录的主终端服务正在运行，请先停止后再导入',
      );
    }
    final staging = await Directory(
      p.join(
        dataDir.path,
        '.hub_import_${nowMs}_${_randomBytes(3).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}',
      ),
    ).create(recursive: true);
    try {
      final stagingDb = File(p.join(staging.path, 'hub.db'));
      await stagingDb.writeAsBytes(entries['hub.db']!, flush: true);
      HubDatabase? db;
      late final int oldEpoch;
      late final String oldPrimaryTerminalId;
      late final int newEpoch;
      late final String newPrimaryTerminalId;
      late final Map<String, String> meta;
      try {
        db = HubDatabase.open(stagingDb, migrations: kHubMigrations);
        meta = db.readAllMeta();
        if ((meta['hub_id'] ?? '').trim() != headerHubId) {
          throw const HubHostMigrationException(
            'invalid_package',
            '迁移包 hub.db 的 hub_id 与包头不一致',
          );
        }
        oldEpoch = int.tryParse(meta['epoch'] ?? '') ?? 1;
        if (oldEpoch != headerEpoch) {
          throw HubHostMigrationException(
            'invalid_package',
            '迁移包 hub.db 的 epoch（$oldEpoch）与包头（$headerEpoch）不一致',
          );
        }
        oldPrimaryTerminalId = meta['primary_terminal_id'] ?? '';
        newEpoch = oldEpoch + 1;
        final providedPrimary = primaryTerminalId?.trim() ?? '';
        newPrimaryTerminalId = providedPrimary.isNotEmpty
            ? providedPrimary
            : _generateTerminalId(nowMs);
        final writeDb = db;
        writeDb.transaction(() {
          writeDb.writeMeta('epoch', '$newEpoch');
          writeDb.writeMeta('primary_terminal_id', newPrimaryTerminalId);
          writeDb.writeMeta('migrated_at', '$nowMs');
          writeDb.writeMeta(
            'migrated_from_primary_terminal_id',
            oldPrimaryTerminalId,
          );
          writeDb.raw.execute(
            "DELETE FROM hub_meta WHERE key LIKE 'handoff_%'",
          );
        });
        if (writeDb.schemaVersion != kHubSchemaVersion) {
          throw HubHostMigrationException(
            'schema_mismatch',
            '导入后 schema 版本异常：${writeDb.schemaVersion}',
          );
        }
      } on HubHostMigrationException {
        rethrow;
      } on HubDatabaseException catch (error) {
        if (error.code == 'schema_too_new') {
          throw HubHostMigrationException('schema_too_new', error.message);
        }
        throw HubHostMigrationException('invalid_package', error.message);
      } finally {
        db?.close();
      }

      final targetDb = targetPaths.databaseFile;
      final targetHubDir = targetPaths.hubDirectory;
      final existed = await targetDb.exists();
      if (existed && !force) {
        throw const HubHostMigrationException(
          'target_exists',
          '目标数据目录已有 hub.db，拒绝覆盖；如确认覆盖请显式加 --force（会先备份旧库）',
        );
      }
      final suffix = '$nowMs';
      String backupPath = '';
      if (existed) {
        await targetHubDir.create(recursive: true);
        final backup = File('${targetDb.path}.bak.$suffix');
        await targetDb.copy(backup.path);
        backupPath = backup.path;
        for (final extra in <String>['-wal', '-shm']) {
          final sidecar = File('${targetDb.path}$extra');
          if (await sidecar.exists()) {
            await sidecar
                .copy('${backup.path}$extra')
                .catchError((Object _) => File(backup.path));
          }
        }
        await _backupIfExists(targetPaths.identityFile, suffix);
        await _backupIfExists(targetPaths.backupKeyFile, suffix);
        await _backupIfExists(targetPaths.llmConfigFile, suffix);
      }

      var committed = false;
      try {
        await targetHubDir.create(recursive: true);
        await targetPaths.attachmentsDirectory.create(recursive: true);
        for (final entry in entries.entries) {
          final path = entry.key;
          if (path == 'hub.db' ||
              path == 'identity.json' ||
              path == 'backup.key.json' ||
              path == 'llm.json') {
            continue;
          }
          final targetFile = File(
            p.joinAll(<String>[targetHubDir.path, ...path.split('/')]),
          );
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes(entry.value, flush: true);
        }
        if (entries.containsKey('backup.key.json')) {
          await targetPaths.backupKeyFile.writeAsBytes(
            entries['backup.key.json']!,
            flush: true,
          );
        }
        if (entries.containsKey('llm.json')) {
          await targetPaths.llmConfigFile.writeAsBytes(
            entries['llm.json']!,
            flush: true,
          );
        }
        if (reuseIdentity) {
          await targetPaths.identityFile.writeAsBytes(
            entries['identity.json']!,
            flush: true,
          );
        } else {
          if (await targetPaths.identityFile.exists()) {
            await targetPaths.identityFile.delete();
          }
        }
        for (final sidecar in <File>[
          File('${targetDb.path}-wal'),
          File('${targetDb.path}-shm'),
        ]) {
          if (await sidecar.exists()) {
            await sidecar.delete();
          }
        }
        if (await targetDb.exists()) {
          await targetDb.delete();
        }
        await stagingDb.rename(targetDb.path);
        committed = true;
      } on Object {
        if (!committed && backupPath.isNotEmpty) {
          try {
            final backup = File(backupPath);
            if (await backup.exists()) {
              await backup.copy(targetDb.path);
            }
          } on Object {
            // 回滚备份尽力而为；优先抛出原始异常。
          }
        }
        rethrow;
      }

      HubIdentityKeys identityKeys;
      if (reuseIdentity) {
        identityKeys = await HubKeyStore(targetPaths.identityFile)
            .loadOrCreate();
      } else {
        identityKeys = await HubKeyStore(targetPaths.identityFile)
            .loadOrCreate();
      }

      HubDatabase? verifyDb;
      try {
        verifyDb = HubDatabase.open(targetDb, migrations: kHubMigrations);
        final verified = verifyDb.ensureIdentity();
        if (verified.hubId != headerHubId ||
            verified.epoch != newEpoch ||
            verified.primaryTerminalId != newPrimaryTerminalId) {
          throw const HubHostMigrationException(
            'import_failed',
            '导入后 hub_meta 校验失败',
          );
        }
        if (verifyDb.schemaVersion != kHubSchemaVersion) {
          throw HubHostMigrationException(
            'schema_mismatch',
            '导入后 schema 版本异常：${verifyDb.schemaVersion}',
          );
        }
      } on HubHostMigrationException {
        rethrow;
      } on HubDatabaseException catch (error) {
        throw HubHostMigrationException('import_failed', error.message);
      } finally {
        verifyDb?.close();
      }

      final attachmentsRestored = entries.keys
          .where((path) => path.startsWith('attachments/'))
          .length;
      logger?.info(
        'HubHost',
        '导入迁移包 file=$filePath hubId=$headerHubId '
            'epoch=$oldEpoch->$newEpoch primary=$newPrimaryTerminalId '
            'attachments=$attachmentsRestored reuseIdentity=$reuseIdentity '
            'backup=${backupPath.isEmpty ? '-' : backupPath}',
      );
      return <String, dynamic>{
        'ok': true,
        'filePath': filePath,
        'hubId': headerHubId,
        'previousEpoch': oldEpoch,
        'epoch': newEpoch,
        'previousPrimaryTerminalId': oldPrimaryTerminalId,
        'primaryTerminalId': newPrimaryTerminalId,
        'hubKey': identityKeys.signingPublicKeyBase64,
        'hubKeyId': identityKeys.keyId,
        'schemaVersion': kHubSchemaVersion,
        'dataDirectory': dataDir.path,
        'dbPath': targetDb.path,
        'backupPath': backupPath,
        'reusedIdentity': reuseIdentity,
        'attachmentsRestored': attachmentsRestored,
        'files': entries.length,
        'force': force,
      };
    } finally {
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } on Object {
          // 临时目录清理失败不影响导入结果。
        }
      }
      lock.release();
    }
  }
}
