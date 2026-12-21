import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// 本机 CLI 访问协议版本。客户端和 App 都带这个数字，避免版本漂移后静默解析错误。
///
/// v2：读取按 `shareId` 进行，keypass 只绑定签发时选中的具体字段；不再暴露
/// `entryId` / 选项 key。
const int vaultAccessProtocolVersion = 2;

const String vaultAccessServiceName = 'dobuilder-vault-cli';
const String vaultKeypassPrefix = 'dbvk_';
const String vaultShareIdPrefix = 'vsh_';

/// 请求体上限；读取接口只接受一个 shareId。
const int vaultMaxRequestBytes = 8 * 1024;

/// 单个字段返回值上限，与密钥导入的 256 KiB 上限保持一致。
const int vaultMaxValueBytes = 256 * 1024;

/// secret keypass 最多允许读取多少次。
const int vaultSecretReadLimit = 20;

const Duration vaultDefaultKeypassTtl = Duration(minutes: 30);
const Duration vaultSecretKeypassTtl = Duration(minutes: 5);
const Duration vaultMaxKeypassTtl = Duration(days: 7);

const String vaultHealthPath = '/v1/health';
const String vaultStatusPath = '/v1/status';
const String vaultOptionsPath = '/v1/options';
const String vaultReadPath = '/v1/options/read';

const String vaultProtocolHeader = 'X-Vault-Protocol';
const String vaultAuthorizationHeader = 'Authorization';

/// 生成一个高熵 keypass（32 字节随机数，base64url 无填充）。
String generateVaultKeypass() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  final encoded = base64UrlEncode(bytes).replaceAll('=', '');
  return '$vaultKeypassPrefix$encoded';
}

/// 生成一个分享 id：随机、只绑定一个字段、短时有效、限次数、可撤销。
///
/// 安全语义：shareId 与本地 keypass 文件组合后就是完整的读取权限，
/// 必须按密钥对待——谁在同机上拿到 shareId 与 keypass 文件，谁就能在有效期内读。
/// 不要把它当成「无害编号」发到聊天/群/工单；真正进入对话的值一旦被模型读到，
/// 也会永久留在其上下文中，这一步无法靠协议设计消除。
String generateVaultShareId() {
  final random = Random.secure();
  final bytes = List<int>.generate(8, (_) => random.nextInt(256));
  final body = bytes
      .map((value) => value.toRadixString(16).padLeft(2, '0'))
      .join();
  return '$vaultShareIdPrefix$body';
}

/// keypass 明文格式校验。
bool isVaultKeypassFormat(String value) {
  if (!value.startsWith(vaultKeypassPrefix)) {
    return false;
  }
  final body = value.substring(vaultKeypassPrefix.length);
  if (body.length != 43) {
    return false;
  }
  return RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(body);
}

/// shareId 格式校验。
bool isVaultShareIdFormat(String value) {
  if (!value.startsWith(vaultShareIdPrefix)) {
    return false;
  }
  final body = value.substring(vaultShareIdPrefix.length);
  if (body.length != 16) {
    return false;
  }
  return RegExp(r'^[a-f0-9]{16}$').hasMatch(body);
}

/// 只用于落盘的哈希；明文永远不写文件。
String hashVaultKeypass(String value) {
  return sha256.convert(utf8.encode(value)).toString();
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

class VaultStatus {
  const VaultStatus({
    required this.unlocked,
    required this.keypassLabel,
    required this.allowSecret,
    required this.secretReadsRemaining,
    this.expiresAt,
  });

  final bool unlocked;
  final String keypassLabel;
  final bool allowSecret;
  final int secretReadsRemaining;
  final DateTime? expiresAt;

  factory VaultStatus.fromJson(Map<String, Object?> json) {
    return VaultStatus(
      unlocked: json['unlocked'] == true,
      keypassLabel: _string(json['keypassLabel']) ?? '',
      allowSecret: json['allowSecret'] == true,
      secretReadsRemaining: _int(json['secretReadsRemaining']) ?? 0,
      expiresAt: _dateTime(json['expiresAt']),
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'unlocked': unlocked,
      'keypassLabel': keypassLabel,
      'allowSecret': allowSecret,
      'secretReadsRemaining': secretReadsRemaining,
      if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    };
  }
}

/// keypass 签发时绑定的一个字段。
class VaultShare {
  const VaultShare({
    required this.id,
    required this.entryId,
    required this.key,
    required this.label,
    required this.secret,
  });

  final String id;
  final int entryId;
  final String key;
  final String label;
  final bool secret;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'entryId': entryId,
      'key': key,
      'label': label,
      'secret': secret,
    };
  }

  factory VaultShare.fromJson(Map<String, Object?> json) {
    return VaultShare(
      id: _string(json['id']) ?? '',
      entryId: _int(json['entryId']) ?? 0,
      key: _string(json['key']) ?? '',
      label: _string(json['label']) ?? '',
      secret: json['secret'] == true,
    );
  }
}

/// 对外列出的分享项：只有 shareId、显示标签和是否密钥项，
/// 不返回数据库 id（entryId）与真实字段名（key）。
class VaultPublicShare {
  const VaultPublicShare({
    required this.shareId,
    required this.label,
    required this.secret,
  });

  final String shareId;
  final String label;
  final bool secret;

  factory VaultPublicShare.fromJson(Map<String, Object?> json) {
    return VaultPublicShare(
      shareId: _string(json['shareId']) ?? '',
      label: _string(json['label']) ?? '',
      secret: json['secret'] == true,
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'shareId': shareId,
      'label': label,
      'secret': secret,
    };
  }
}

class VaultReadResult {
  const VaultReadResult({
    required this.shareId,
    required this.label,
    required this.secret,
    required this.value,
  });

  final String shareId;
  final String label;
  final bool secret;
  final String value;

  factory VaultReadResult.fromJson(Map<String, Object?> json) {
    return VaultReadResult(
      shareId: _string(json['shareId']) ?? '',
      label: _string(json['label']) ?? '',
      secret: json['secret'] == true,
      value: _string(json['value']) ?? '',
    );
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'shareId': shareId,
      'label': label,
      'secret': secret,
      'value': value,
    };
  }
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) => value is int ? value : null;

DateTime? _dateTime(Object? value) {
  if (value is! String || value.trim().isEmpty) {
    return null;
  }
  return DateTime.tryParse(value);
}
