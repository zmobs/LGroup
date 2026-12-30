import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../core/app_logger.dart';

/// 一个由保险箱托管的文件夹。
///
/// `registry.json` 里只保存 [id] / [salt] / [createdAt]；用户可见的 [name]
/// 与决定稳定路径的 [slug] 放在加密的 manifest 中，避免随明文 registry
/// 原样备份到云端泄露。
class VaultFolder {
  VaultFolder({
    required this.id,
    required this.salt,
    required this.createdAt,
    this.name = '',
    this.slug = '',
  });

  final String id;

  /// 显示名，给人看的别名。与实际目录没有必然关系，随时可以改。
  final String name;

  /// 稳定路径标识，决定 `by-name/<slug>`。导入时定下后不再变化。
  final String slug;

  final Uint8List salt;
  final DateTime createdAt;

  String get workspaceRelativePath => id;

  VaultFolder copyWith({String? name, String? slug}) {
    return VaultFolder(
      id: id,
      name: name ?? this.name,
      slug: slug ?? this.slug,
      salt: salt,
      createdAt: createdAt,
    );
  }

  /// 只写入 registry 的最小信息，不含名称。
  Map<String, Object?> toRegistryJson() {
    return {
      'id': id,
      'salt': base64Encode(salt),
      'createdAt': createdAt.millisecondsSinceEpoch,
    };
  }

  static VaultFolder? fromRegistryJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = value.cast<String, Object?>();
    final id = map['id'];
    final salt = map['salt'];
    if (id is! String || !_safeId.hasMatch(id) || salt is! String) {
      return null;
    }
    try {
      final decodedSalt = base64Decode(salt);
      if (decodedSalt.length < 16) {
        return null;
      }
      return VaultFolder(
        id: id,
        salt: decodedSalt,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          map['createdAt'] is int ? map['createdAt'] as int : 0,
        ),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'VaultFolder',
        '解析文件夹 registry 记录失败：$id',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  /// 只允许目录名安全字符，避免被篡改的 registry 指到数据目录之外。
  static final RegExp _safeId = RegExp(r'^[A-Za-z0-9_-]{1,80}$');

  static String newId() {
    final random = Random.secure();
    final suffix = List<int>.generate(
      8,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return 'vf_${DateTime.now().microsecondsSinceEpoch}_$suffix';
  }

  static Uint8List newSalt() {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(16, (_) => random.nextInt(256)),
    );
  }
}
