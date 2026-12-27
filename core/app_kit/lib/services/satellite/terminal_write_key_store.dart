import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/secret_protector.dart';

/// 主终端用于解密「分身写入」信封的 X25519 密钥对。
///
/// 私钥经 [SecretProtector] 保护后落盘到 `<数据目录>/chat/terminal_write_key.json`；
/// 公钥随设备档案上报给服务端，供独立分身加密载荷。
class TerminalWriteKeyStore {
  TerminalWriteKeyStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file =>
      File(p.join(dataDirectory.path, 'chat', 'terminal_write_key.json'));

  TerminalWriteKeyPair? _cached;

  Future<TerminalWriteKeyPair> loadOrCreate() async {
    final cached = _cached;
    if (cached != null) {
      return cached;
    }
    final existing = await _read();
    if (existing != null) {
      _cached = existing;
      return existing;
    }
    final created = await generateTerminalWriteKeyPair();
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'publicKey': created.publicKey,
          'privateKey': SecretProtector.protect(created.privateKey),
        }),
        flush: true,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SatelliteWrite',
        '保存终端写入密钥失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _cached = created;
    return created;
  }

  Future<String?> publicKey() async {
    final pair = await loadOrCreate();
    return pair.publicKey;
  }

  /// 重置密钥；旧分身需重新查询公钥。
  Future<TerminalWriteKeyPair> reset() async {
    _cached = null;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
    return loadOrCreate();
  }

  Future<TerminalWriteKeyPair?> _read() async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final publicKey = decoded['publicKey'];
      final privateKey = decoded['privateKey'];
      if (publicKey is! String ||
          publicKey.isEmpty ||
          privateKey is! String ||
          privateKey.isEmpty) {
        return null;
      }
      final clearPrivate = SecretProtector.unprotect(privateKey);
      if (clearPrivate.isEmpty || SecretProtector.isProtected(clearPrivate)) {
        return null;
      }
      return TerminalWriteKeyPair(
        publicKey: publicKey,
        privateKey: clearPrivate,
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SatelliteWrite',
        '读取终端写入密钥失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
}
