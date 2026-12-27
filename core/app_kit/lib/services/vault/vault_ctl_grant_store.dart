import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

class VaultCtlGrantException implements Exception {
  const VaultCtlGrantException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一条敏感 CLI（vault.*）授权：明文令牌只在签发时出现并落入本机 0600 文件，
/// 存储里只保留 SHA-256 与元数据。
class VaultCtlGrant {
  const VaultCtlGrant({
    required this.id,
    required this.label,
    required this.tokenHash,
    required this.scopes,
    required this.createdAt,
    required this.expiresAt,
    this.revokedAt,
  });

  final String id;
  final String label;
  final String tokenHash;
  final Set<String> scopes;
  final DateTime createdAt;
  final DateTime expiresAt;
  final DateTime? revokedAt;

  bool get canWrite => scopes.contains('write');
  bool get isRevoked => revokedAt != null;
  bool isExpired(DateTime now) => !expiresAt.isAfter(now);
  bool isActive(DateTime now) => !isRevoked && !isExpired(now);

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'label': label,
      'tokenHash': tokenHash,
      'scopes': scopes.toList()..sort(),
      'createdAt': createdAt.millisecondsSinceEpoch,
      'expiresAt': expiresAt.millisecondsSinceEpoch,
      if (revokedAt != null) 'revokedAt': revokedAt!.millisecondsSinceEpoch,
    };
  }

  factory VaultCtlGrant.fromJson(Map<String, Object?> json) {
    DateTime? time(Object? value) =>
        value is int ? DateTime.fromMillisecondsSinceEpoch(value) : null;
    return VaultCtlGrant(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      tokenHash: json['tokenHash'] as String? ?? '',
      scopes: <String>{
        if (json['scopes'] is List)
          for (final item in json['scopes']! as List)
            if (item is String) item,
      },
      createdAt:
          time(json['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      expiresAt:
          time(json['expiresAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      revokedAt: time(json['revokedAt']),
    );
  }

  VaultCtlGrant copyWith({DateTime? revokedAt}) {
    return VaultCtlGrant(
      id: id,
      label: label,
      tokenHash: tokenHash,
      scopes: scopes,
      createdAt: createdAt,
      expiresAt: expiresAt,
      revokedAt: revokedAt ?? this.revokedAt,
    );
  }
}

class IssuedVaultCtlGrant {
  const IssuedVaultCtlGrant({
    required this.record,
    required this.plaintext,
    required this.file,
  });

  final VaultCtlGrant record;
  final String plaintext;
  final File file;
}

class VaultCtlGrantStore extends ChangeNotifier {
  VaultCtlGrantStore();

  static final VaultCtlGrantStore instance = VaultCtlGrantStore();

  static const String tokenPrefix = 'lgvg_';
  static const String _fileName = 'ctl_grants.json';
  static const String _dirName = 'ctl_grants';
  static const Duration maxTtl = Duration(days: 7);
  static const Duration minTtl = Duration(minutes: 1);

  Directory? _dataDirectory;
  List<VaultCtlGrant> _grants = const <VaultCtlGrant>[];
  bool _loaded = false;

  bool get isReady => _loaded && _dataDirectory != null;
  Directory? get dataDirectory => _dataDirectory;
  List<VaultCtlGrant> get grants => List<VaultCtlGrant>.unmodifiable(_grants);
  File? get storeFile => _dataDirectory == null
      ? null
      : File(p.join(_dataDirectory!.path, 'vault', _fileName));
  Directory? get tokenDirectory => _dataDirectory == null
      ? null
      : Directory(p.join(_dataDirectory!.path, 'vault', _dirName));

  File tokenFileFor(String id) {
    final directory = tokenDirectory;
    if (directory == null) {
      throw const VaultCtlGrantException('授权存储尚未初始化');
    }
    return File(p.join(directory.path, '$id.token'));
  }

  static bool isGrantTokenFormat(String value) =>
      RegExp(r'^lgvg_[A-Za-z0-9_-]{43}$').hasMatch(value);

  static String generateToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final body = base64UrlEncode(bytes).replaceAll('=', '');
    return '$tokenPrefix$body';
  }

  static String hashToken(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  /// 绑定数据目录并读取授权文件；目录变化时重新加载。
  Future<void> ensure(Directory dataDirectory) async {
    if (_loaded && _dataDirectory?.path == dataDirectory.path) {
      return;
    }
    _dataDirectory = dataDirectory;
    _grants = const <VaultCtlGrant>[];
    _loaded = false;
    try {
      final file = storeFile!;
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final raw = decoded['grants'];
          if (raw is List) {
            _grants = <VaultCtlGrant>[
              for (final item in raw)
                if (item is Map)
                  VaultCtlGrant.fromJson(item.cast<String, Object?>()),
            ];
          }
        }
      }
      _loaded = true;
    } on Object catch (error, stackTrace) {
      _loaded = true;
      AppLogger.instance.warn(
        'VaultCtlGrant',
        '读取敏感 CLI 授权失败，按无授权处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    final file = storeFile;
    if (file == null) {
      throw const VaultCtlGrantException('授权存储尚未初始化');
    }
    await file.parent.create(recursive: true);
    final encoded = jsonEncode(<String, Object?>{
      'version': 1,
      'grants': <Object?>[for (final grant in _grants) grant.toJson()],
    });
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(encoded, flush: true);
    await tmp.rename(file.path);
  }

  Future<void> _restrictFile(File file) async {
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', <String>['600', file.path]);
      } on Object {
        // 权限收紧失败不阻断授权生成。
      }
    }
  }

  Future<IssuedVaultCtlGrant> issue({
    required String label,
    required bool allowWrite,
    required Duration ttl,
    String? accountLabel,
  }) async {
    if (!_loaded || _dataDirectory == null) {
      throw const VaultCtlGrantException('授权存储尚未初始化');
    }
    final normalizedLabel = label.trim();
    if (normalizedLabel.isEmpty) {
      throw const VaultCtlGrantException('请填写授权名称');
    }
    if (normalizedLabel.length > 80) {
      throw const VaultCtlGrantException('授权名称不能超过 80 个字符');
    }
    var effectiveTtl = ttl;
    if (effectiveTtl < minTtl) {
      effectiveTtl = minTtl;
    }
    if (effectiveTtl > maxTtl) {
      effectiveTtl = maxTtl;
    }
    final plaintext = generateToken();
    final hash = hashToken(plaintext);
    final now = DateTime.now();
    final record = VaultCtlGrant(
      id: hash.substring(0, 12),
      label: normalizedLabel,
      tokenHash: hash,
      scopes: <String>{'read', if (allowWrite) 'write'},
      createdAt: now,
      expiresAt: now.add(effectiveTtl),
    );
    final directory = tokenDirectory!;
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, '${record.id}.token'));
    await file.writeAsString(plaintext, flush: true);
    await _restrictFile(file);
    final previous = _grants;
    _grants = <VaultCtlGrant>[record, ...previous];
    try {
      await _persist();
    } on Object {
      _grants = previous;
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } on Object {
        // 回滚清理失败仅记日志。
      }
      rethrow;
    }
    notifyListeners();
    AppLogger.instance.info(
      'VaultCtlGrant',
      '已生成敏感 CLI 授权 ${record.id}（名称=$normalizedLabel，'
          '权限=${allowWrite ? '读写' : '只读'}，账号=$accountLabel）',
    );
    return IssuedVaultCtlGrant(
      record: record,
      plaintext: plaintext,
      file: file,
    );
  }

  Future<void> revoke(String id) async {
    final now = DateTime.now();
    var found = false;
    _grants = <VaultCtlGrant>[
      for (final grant in _grants)
        if (grant.id == id && !grant.isRevoked)
          () {
            found = true;
            return grant.copyWith(revokedAt: now);
          }()
        else
          grant,
    ];
    if (!found) {
      return;
    }
    await _persist();
    final directory = tokenDirectory;
    if (directory != null) {
      final file = File(p.join(directory.path, '$id.token'));
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } on Object catch (error, stackTrace) {
        AppLogger.instance.warn(
          'VaultCtlGrant',
          '删除授权令牌文件失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    notifyListeners();
    AppLogger.instance.info('VaultCtlGrant', '已撤销敏感 CLI 授权 $id');
  }

  Future<void> revokeAll() async {
    final now = DateTime.now();
    final changed = _grants.any((grant) => !grant.isRevoked);
    if (!changed) {
      return;
    }
    _grants = <VaultCtlGrant>[
      for (final grant in _grants)
        grant.isRevoked ? grant : grant.copyWith(revokedAt: now),
    ];
    await _persist();
    final directory = tokenDirectory;
    if (directory != null && await directory.exists()) {
      try {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is File && entity.path.endsWith('.token')) {
            await entity.delete();
          }
        }
      } on Object {
        // 清理失败仅忽略。
      }
    }
    notifyListeners();
  }

  /// 校验令牌；失败抛出带稳定错误码的 [CtlException]。
  VaultCtlGrant validateToken(
    String? token, {
    required bool requireWrite,
    DateTime? now,
  }) {
    if (!_loaded) {
      throw const CtlException(CtlErrorCodes.notReady, '敏感 CLI 授权存储尚未初始化');
    }
    if (token == null || token.trim().isEmpty) {
      throw const CtlException(
        CtlErrorCodes.grantRequired,
        '该命令属于敏感保险箱 CLI，需要用户先手动授权',
        hint: '请在 LGroup「个人数据 → 授权管理」生成授权，再带 --grant-file 调用',
      );
    }
    final normalized = token.trim();
    if (!isGrantTokenFormat(normalized)) {
      throw const CtlException(CtlErrorCodes.grantInvalid, '授权令牌格式不正确');
    }
    final hash = hashToken(normalized);
    VaultCtlGrant? matched;
    for (final grant in _grants) {
      if (ctlConstantTimeEquals(grant.tokenHash, hash)) {
        matched = grant;
        break;
      }
    }
    if (matched == null) {
      throw const CtlException(CtlErrorCodes.grantInvalid, '授权令牌不存在或已失效');
    }
    final clock = now ?? DateTime.now();
    if (matched.isRevoked) {
      throw const CtlException(CtlErrorCodes.grantRevoked, '授权已被撤销');
    }
    if (matched.isExpired(clock)) {
      throw const CtlException(CtlErrorCodes.grantExpired, '授权已过期');
    }
    if (requireWrite && !matched.canWrite) {
      throw const CtlException(
        CtlErrorCodes.grantScopeDenied,
        '当前授权仅允许只读，写入命令需要「读写」授权',
      );
    }
    return matched;
  }
}
