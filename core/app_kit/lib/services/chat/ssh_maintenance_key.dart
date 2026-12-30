import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../../core/atomic_file.dart';

/// 主终端的 SSH 维护密钥。
///
/// 私钥只保存在主终端本机（`chat/ssh_maintenance_key`，OpenSSH 私钥格式），
/// 服务端只拿到公钥；分身登记时脚本把公钥写进 `authorized_keys`，主终端
/// 之后可以直接 `ssh -i <privateKeyPath> <user>@<host>` 连过去做维护。
class SshMaintenanceKey {
  const SshMaintenanceKey({
    required this.privateKeyPath,
    required this.publicKeyPath,
    required this.publicKeyOpenSsh,
    required this.fingerprint,
  });

  /// OpenSSH 私钥文件路径（`ssh -i` 直接用）。
  final String privateKeyPath;

  /// OpenSSH 公钥文件路径（`.pub`）。
  final String publicKeyPath;

  /// 单行 OpenSSH 公钥，随邀请下发给目标机。
  final String publicKeyOpenSsh;

  /// `SHA256:...` 指纹，用于界面核对。
  final String fingerprint;
}

/// 生成 / 读取主终端 SSH 维护密钥。
class SshMaintenanceKeyStore {
  const SshMaintenanceKeyStore._();

  static const String _comment = 'lgroup-maintenance';

  static File _privateFile(Directory dataDirectory) =>
      File(p.join(dataDirectory.path, 'chat', 'ssh_maintenance_key'));

  static File _publicFile(Directory dataDirectory) =>
      File(p.join(dataDirectory.path, 'chat', 'ssh_maintenance_key.pub'));

  static File _seedFile(Directory dataDirectory) =>
      File(p.join(dataDirectory.path, 'chat', 'ssh_maintenance_key.json'));

  /// 读取已有密钥；没有或损坏时重新生成一套。
  static Future<SshMaintenanceKey> loadOrCreate(Directory dataDirectory) async {
    final privateFile = _privateFile(dataDirectory);
    final publicFile = _publicFile(dataDirectory);
    final seedFile = _seedFile(dataDirectory);
    try {
      // 这两个文件只有几百字节：同步读取，避免已有密钥时还要等异步 IO 往返。
      if (privateFile.existsSync() && publicFile.existsSync()) {
        final pub = publicFile.readAsStringSync().trim();
        if (pub.startsWith('ssh-ed25519 ')) {
          return SshMaintenanceKey(
            privateKeyPath: privateFile.path,
            publicKeyPath: publicFile.path,
            publicKeyOpenSsh: pub,
            fingerprint: openSshFingerprint(pub),
          );
        }
      }
      if (seedFile.existsSync()) {
        final decoded = jsonDecode(seedFile.readAsStringSync());
        if (decoded is Map) {
          final seed = base64.decode('${decoded['seed'] ?? ''}');
          if (seed.length == 32) {
            final key = await _materialize(dataDirectory, seed);
            await _writeFiles(dataDirectory, key, seed);
            return key;
          }
        }
      }
    } catch (_) {
      // 损坏或半写入：回退到重新生成。
    }
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPair();
    final seed = await keyPair.extractPrivateKeyBytes();
    final key = await _materialize(dataDirectory, seed);
    await _writeFiles(dataDirectory, key, seed);
    return key;
  }

  static Future<SshMaintenanceKey> _materialize(
    Directory dataDirectory,
    List<int> seed,
  ) async {
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPairFromSeed(seed);
    final publicKey = (await keyPair.extractPublicKey()).bytes;
    final publicLine = encodeOpenSshPublicKey(publicKey, comment: _comment);
    return SshMaintenanceKey(
      privateKeyPath: _privateFile(dataDirectory).path,
      publicKeyPath: _publicFile(dataDirectory).path,
      publicKeyOpenSsh: publicLine,
      fingerprint: openSshFingerprint(publicLine),
    );
  }

  static Future<void> _writeFiles(
    Directory dataDirectory,
    SshMaintenanceKey key,
    List<int> seed,
  ) async {
    final privateFile = _privateFile(dataDirectory);
    final publicFile = _publicFile(dataDirectory);
    final seedFile = _seedFile(dataDirectory);
    final seedBytes = Uint8List.fromList(seed);
    final keyPair = await Ed25519().newKeyPairFromSeed(seedBytes);
    final publicKey = (await keyPair.extractPublicKey()).bytes;
    final pem = encodeOpenSshEd25519PrivateKey(
      seed: seedBytes,
      publicKey: publicKey,
      comment: _comment,
    );
    await writeStringAtomically(privateFile, pem);
    await writeStringAtomically(publicFile, '${key.publicKeyOpenSsh}\n');
    await writeStringAtomically(
      seedFile,
      const JsonEncoder.withIndent('  ').convert(<String, Object>{
        'seed': base64.encode(seedBytes),
        'comment': _comment,
        'createdAt': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    await _restrictPermissions(privateFile);
    await _restrictPermissions(seedFile);
  }

  /// POSIX 上尽量收紧权限；Windows 依赖用户目录 ACL，失败不影响功能。
  static Future<void> _restrictPermissions(File file) async {
    if (Platform.isWindows) {
      return;
    }
    try {
      await Process.run('chmod', <String>['600', file.path]);
    } catch (_) {
      // 忽略：某些精简系统没有 chmod。
    }
  }
}

List<int> _u32(int value) => <int>[
  (value >> 24) & 0xff,
  (value >> 16) & 0xff,
  (value >> 8) & 0xff,
  value & 0xff,
];

List<int> _sshString(List<int> bytes) => <int>[..._u32(bytes.length), ...bytes];

/// OpenSSH 公钥行：`ssh-ed25519 <base64(blob)> <comment>`。
String encodeOpenSshPublicKey(List<int> publicKey, {String comment = ''}) {
  final blob = <int>[
    ..._sshString(utf8.encode('ssh-ed25519')),
    ..._sshString(publicKey),
  ];
  final encoded = base64.encode(blob);
  return comment.isEmpty
      ? 'ssh-ed25519 $encoded'
      : 'ssh-ed25519 $encoded $comment';
}

/// `SHA256:<base64>` 指纹（与 `ssh-keygen -lf` 输出一致，去掉填充 `=`）。
String openSshFingerprint(String publicKeyOpenSsh) {
  final parts = publicKeyOpenSsh.trim().split(RegExp(r'\s+'));
  if (parts.length < 2) {
    return '';
  }
  try {
    final blob = base64.decode(parts[1]);
    final digest = crypto.sha256.convert(blob).bytes;
    return 'SHA256:${base64.encode(digest).replaceAll('=', '')}';
  } catch (_) {
    return '';
  }
}

/// 把 Ed25519 种子编码成 OpenSSH 私钥（`openssh-key-v1`，无口令）。
///
/// 格式见 OpenSSH `PROTOCOL.key`：未加密时 ciphername / kdfname 均为 `none`，
/// 私钥段 = 两个相同 checkint + keytype + pubkey + (seed || pubkey) + comment + 填充。
String encodeOpenSshEd25519PrivateKey({
  required List<int> seed,
  required List<int> publicKey,
  String comment = '',
}) {
  if (seed.length != 32 || publicKey.length != 32) {
    throw ArgumentError('Ed25519 种子与公钥都必须是 32 字节');
  }
  final random = Random.secure();
  final checkInt = random.nextInt(1 << 32);
  final publicBlob = <int>[
    ..._sshString(utf8.encode('ssh-ed25519')),
    ..._sshString(publicKey),
  ];
  final privateSection = <int>[
    ..._u32(checkInt),
    ..._u32(checkInt),
    ..._sshString(utf8.encode('ssh-ed25519')),
    ..._sshString(publicKey),
    ..._sshString(<int>[...seed, ...publicKey]),
    ..._sshString(utf8.encode(comment)),
  ];
  var pad = 1;
  while (privateSection.length % 8 != 0) {
    privateSection.add(pad & 0xff);
    pad += 1;
  }
  final blob = <int>[
    ...utf8.encode('openssh-key-v1'),
    0,
    ..._sshString(utf8.encode('none')),
    ..._sshString(utf8.encode('none')),
    ..._sshString(const <int>[]),
    ..._u32(1),
    ..._sshString(publicBlob),
    ..._sshString(privateSection),
  ];
  final encoded = base64.encode(blob);
  final wrapped = StringBuffer();
  for (var offset = 0; offset < encoded.length; offset += 70) {
    final end = offset + 70 < encoded.length ? offset + 70 : encoded.length;
    wrapped.writeln(encoded.substring(offset, end));
  }
  return '-----BEGIN OPENSSH PRIVATE KEY-----\n'
      '$wrapped'
      '-----END OPENSSH PRIVATE KEY-----\n';
}
