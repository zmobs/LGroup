import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/gcm.dart';
import 'package:win32/win32.dart';

import 'app_logger.dart';
import 'vault_key_guard.dart';

/// DPAPI 加解密失败。
///
/// 密钥类数据必须在失败时停止写入，绝不能静默退回明文或空串。
class SecretProtectorException implements Exception {
  const SecretProtectorException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? message : '$message（${cause.runtimeType}: $cause）';
}

/// 启动时主密钥的可能状态。
///
/// 关键是把「钥匙串里没有条目」和「条目在但读不出来」分开：
/// 只有前者才能安全生成新密钥，后者一旦覆盖就会让磁盘上用旧密钥加密的
/// 凭据永久解不开（换签名、系统弹窗未点允许、查询超时都会导致读不出）。
enum MasterKeyState {
  /// 读到了合法主密钥，直接用。
  available,

  /// 钥匙串里确实没有这个条目（首次启动），可以生成并写入新密钥。
  absent,

  /// 条目在但读不出来，或状态未知。绝不覆盖，保持降级。
  lockedOrUnknown,
}

/// 判断启动时该如何处理主密钥（纯函数，便于单测）。
///
/// [stored] 是从钥匙串读到的字节；[keyExists] 是原生报告的『条目是否存在』，
/// 查询本身失败时按 `true` 保守处理。只有读到合法长度、或明确不存在时才放行，
/// 其余情况一律 [MasterKeyState.lockedOrUnknown]，避免覆盖旧密钥锁死凭据。
MasterKeyState decideMasterKeyState({
  required Uint8List? stored,
  required bool keyExists,
  required int masterKeyLength,
}) {
  if (stored != null && stored.length == masterKeyLength) {
    return MasterKeyState.available;
  }
  if (!keyExists) {
    return MasterKeyState.absent;
  }
  return MasterKeyState.lockedOrUnknown;
}

/// 密钥类配置的保护层。
///
/// - Windows：DPAPI，密文前缀 `dpapi:v1:`；
/// - macOS：钥匙串里存一把 32 字节主密钥（原生通道 `dobuilder/secret`），
///   配置文件里只落 AES-GCM 密文，前缀 `mek:v1:`；
/// - 其他平台（单元测试）：原样返回。
///
/// 主密钥读取失败时 [protect] 直接抛错，绝不静默写明文。
class SecretProtector {
  SecretProtector._();

  static const String _dpapiPrefix = 'dpapi:v1:';
  static const String _localPrefix = 'mek:v1:';

  static const int _uiForbidden = 0x1;
  static const int _nonceLength = 12;
  static const int _tagLength = 16;
  static const int _masterKeyLength = 32;

  static final List<int> _entropy = utf8.encode('DoBuilder/secret/v1');

  static const MethodChannel _channel = MethodChannel('dobuilder/secret');

  static Uint8List? _masterKey;
  static bool _initialized = false;
  static DateTime? _initializeStartedAt;

  /// 主密钥是否已就绪。
  ///
  /// 钥匙串授权弹窗可能晚于启动超时才被用户点掉，主密钥在那之后才拿到；
  /// 界面监听这个值，拿到后自动撤掉「钥匙串不可用」提示，不需要重启。
  static final ValueNotifier<bool> masterKeyAvailable = ValueNotifier<bool>(
    false,
  );

  /// 应用启动时调用一次（macOS 从钥匙串读取主密钥，确认条目不存在才生成并写入）。
  ///
  /// 读不到密钥不等于「没有密钥」：换签名后系统弹窗未点允许、钥匙串查询超时、
  /// 条目 ACL 变化都会让读取失败。此时若直接生成新密钥覆盖，磁盘上用旧密钥加密的
  /// 凭据（含 `chat/credentials.json`）将永久解不开。因此先查条目是否存在，
  /// 只有确认不存在才生成；其余情况保持降级，等用户授权后再重启。
  ///
  /// 其他平台无需初始化；重复调用安全。
  static Future<void> initialize() async {
    if (_initialized || !Platform.isMacOS) {
      _initialized = true;
      return;
    }
    _initialized = true;
    _initializeStartedAt = DateTime.now();
    try {
      final stored = await _channel.invokeMethod<Uint8List>('readMasterKey');
      if (stored != null && stored.length == _masterKeyLength) {
        _adopt(stored);
        return;
      }

      // 读不到：必须确认条目是否真的不存在，才能决定是否生成新密钥。
      // 查询失败按「存在」保守处理，绝不因为查不清就去覆盖。
      var keyExists = true;
      try {
        keyExists =
            await _channel.invokeMethod<bool>('keychainItemExists') ?? true;
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'Secret',
          '查询钥匙串主密钥条目是否存在失败，按存在处理并拒绝覆盖',
          error: error,
          stackTrace: stackTrace,
        );
      }

      if (decideMasterKeyState(
            stored: stored,
            keyExists: keyExists,
            masterKeyLength: _masterKeyLength,
          ) ==
          MasterKeyState.lockedOrUnknown) {
        AppLogger.instance.warn(
          'Secret',
          '钥匙串主密钥条目在但读不出来，保留原条目不覆盖；'
              '请先在系统弹窗点「允许」再重启',
        );
        return;
      }

      final generated = _randomBytes(_masterKeyLength);
      final saved = await _channel.invokeMethod<bool>(
        'writeMasterKey',
        generated,
      );
      if (saved != true) {
        throw const SecretProtectorException('无法把主密钥写入钥匙串');
      }
      _adopt(generated);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Secret',
        '初始化 macOS 主密钥失败，密钥类配置将拒绝写入',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 采纳主密钥。
  ///
  /// 授权弹窗常常晚于调用方的启动超时：用户点了「始终允许」后，迟到的结果
  /// 也要收下并广播，否则界面会一直显示降级提示，凭据直到重启都用不了。
  static void _adopt(Uint8List key) {
    _masterKey = key;
    masterKeyAvailable.value = true;
    final startedAt = _initializeStartedAt;
    if (startedAt != null &&
        DateTime.now().difference(startedAt) > const Duration(seconds: 8)) {
      AppLogger.instance.info('Secret', '钥匙串主密钥在启动超时后才返回，已采纳，凭据可正常解密');
    }
  }

  @visibleForTesting
  static void resetForTesting() {
    _masterKey = null;
    _initialized = false;
    _initializeStartedAt = null;
    masterKeyAvailable.value = false;
  }

  static bool isProtected(String value) =>
      value.startsWith(_dpapiPrefix) ||
      value.startsWith(_localPrefix) ||
      VaultKeyGuard.isVaultValue(value);

  /// 读取配置用：解密失败时保留原始密文，避免被当成明文或空串回写。
  static String readOrKeep(String value) {
    try {
      return unprotect(value);
    } on SecretProtectorException {
      return value;
    }
  }

  /// 写入配置用：已加密的值原样保留，避免二次加密或明文落盘。
  static String protectIfNeeded(String value) {
    if (isProtected(value)) {
      return value;
    }
    return protect(value);
  }

  static String protect(String value) {
    if (value.isEmpty || isProtected(value)) {
      return value;
    }
    if (Platform.isWindows) {
      final encrypted = _crypt(
        Uint8List.fromList(utf8.encode(value)),
        protect: true,
      );
      if (encrypted == null) {
        throw const SecretProtectorException('保护密钥失败，已拒绝写入明文');
      }
      return '$_dpapiPrefix${base64.encode(encrypted)}';
    }
    if (Platform.isMacOS) {
      return '$_localPrefix${base64.encode(_encryptLocal(utf8.encode(value)))}';
    }
    // 非 Windows / macOS 只用于测试，不做加密处理。
    return value;
  }

  static String unprotect(String value) {
    if (value.startsWith(_dpapiPrefix)) {
      if (!Platform.isWindows) {
        // 不能解密时保留原始密文，交给调用方决定是否跳过，避免静默清空密钥。
        return value;
      }
      final encoded = value.substring(_dpapiPrefix.length);
      final Uint8List encrypted;
      try {
        encrypted = Uint8List.fromList(base64.decode(encoded));
      } on FormatException catch (error) {
        throw SecretProtectorException('受保护密钥格式无效', error);
      }
      final clear = _crypt(encrypted, protect: false);
      if (clear == null) {
        throw const SecretProtectorException('无法解密受保护密钥');
      }
      try {
        return utf8.decode(clear);
      } on FormatException catch (error) {
        throw SecretProtectorException('解密后的密钥内容无效', error);
      }
    }
    if (value.startsWith(_localPrefix)) {
      if (!Platform.isMacOS) {
        return value;
      }
      final Uint8List packed;
      try {
        packed = Uint8List.fromList(
          base64.decode(value.substring(_localPrefix.length)),
        );
      } on FormatException catch (error) {
        throw SecretProtectorException('受保护密钥格式无效', error);
      }
      try {
        return utf8.decode(_decryptLocal(packed));
      } on FormatException catch (error) {
        throw SecretProtectorException('解密后的密钥内容无效', error);
      }
    }
    return value;
  }

  static Uint8List _encryptLocal(List<int> clear) {
    final key = _requireMasterKey();
    final nonce = _randomBytes(_nonceLength);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)));
    final cipherText = cipher.process(Uint8List.fromList(clear));
    return Uint8List.fromList(<int>[...nonce, ...cipherText]);
  }

  static Uint8List _decryptLocal(Uint8List packed) {
    final key = _requireMasterKey();
    if (packed.length <= _nonceLength + _tagLength) {
      throw const SecretProtectorException('受保护密钥格式无效');
    }
    final nonce = packed.sublist(0, _nonceLength);
    final cipherText = packed.sublist(_nonceLength);
    try {
      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(KeyParameter(key), 128, nonce, Uint8List(0)),
        );
      return cipher.process(cipherText);
    } catch (error) {
      throw SecretProtectorException('无法解密受保护密钥', error);
    }
  }

  static Uint8List _requireMasterKey() {
    final key = _masterKey;
    if (key == null) {
      throw const SecretProtectorException('钥匙串主密钥不可用，已拒绝写入明文');
    }
    return key;
  }

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)),
    );
  }

  static Uint8List? _crypt(Uint8List data, {required bool protect}) {
    final dataPtr = calloc<Uint8>(data.length);
    final entropyPtr = calloc<Uint8>(_entropy.length);
    final input = calloc<CRYPT_INTEGER_BLOB>();
    final entropy = calloc<CRYPT_INTEGER_BLOB>();
    final output = calloc<CRYPT_INTEGER_BLOB>();
    try {
      dataPtr.asTypedList(data.length).setAll(0, data);
      entropyPtr.asTypedList(_entropy.length).setAll(0, _entropy);
      input.ref.cbData = data.length;
      input.ref.pbData = dataPtr;
      entropy.ref.cbData = _entropy.length;
      entropy.ref.pbData = entropyPtr;

      final ok = protect
          ? CryptProtectData(
              input,
              nullptr,
              entropy,
              nullptr,
              nullptr,
              _uiForbidden,
              output,
            )
          : CryptUnprotectData(
              input,
              nullptr,
              entropy,
              nullptr,
              nullptr,
              _uiForbidden,
              output,
            );
      if (ok == 0) {
        return null;
      }
      return Uint8List.fromList(
        output.ref.pbData.asTypedList(output.ref.cbData),
      );
    } finally {
      if (output.ref.pbData != nullptr) {
        LocalFree(output.ref.pbData.cast());
      }
      calloc.free(output);
      calloc.free(entropy);
      calloc.free(input);
      calloc.free(entropyPtr);
      calloc.free(dataPtr);
    }
  }
}
