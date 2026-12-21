import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 凭据解密失败。
class SecretUnprotectException implements Exception {
  const SecretUnprotectException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? message : '$message（${cause.runtimeType}: $cause）';
}

/// 与根包 `lib/core/secret_protector.dart` 严格一致的 DPAPI 包裹前缀。
const String dpapiPrefix = 'dpapi:v1:';

/// macOS 钥匙串主密钥包裹前缀；纯 Dart CLI 没有 MethodChannel，无法解开。
const String localMasterKeyPrefix = 'mek:v1:';

/// 与根包 `SecretProtector` 相同的 DPAPI entropy。
final List<int> _entropy = utf8.encode('DoBuilder/secret/v1');

/// `CRYPTPROTECT_UI_FORBIDDEN`：失败时不要弹系统窗口，后台命令拿不到交互桌面。
const int _uiForbidden = 0x1;

/// Windows DPAPI `DATA_BLOB`。
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> dataIn,
  Pointer<Pointer<Utf16>> description,
  Pointer<_DataBlob> entropy,
  Pointer<Void> reserved,
  Pointer<Void> prompt,
  Uint32 flags,
  Pointer<_DataBlob> dataOut,
);

typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> dataIn,
  Pointer<Pointer<Utf16>> description,
  Pointer<_DataBlob> entropy,
  Pointer<Void> reserved,
  Pointer<Void> prompt,
  int flags,
  Pointer<_DataBlob> dataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> memory);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> memory);

/// 解开一条受保护的配置值；未受保护时原样返回。
///
/// [isWindows] 可注入，便于在非 Windows 测试机覆盖错误分支。
String unprotectSecretValue(String value, {bool? isWindows}) {
  if (value.startsWith(dpapiPrefix)) {
    final windows = isWindows ?? Platform.isWindows;
    if (!windows) {
      throw const SecretUnprotectException('这台机器不是 Windows，无法解开 DPAPI 凭据');
    }
    final encoded = value.substring(dpapiPrefix.length);
    final Uint8List encrypted;
    try {
      encrypted = base64.decode(encoded);
    } on FormatException catch (error) {
      throw SecretUnprotectException('受保护凭据格式无效', error);
    }
    final clear = _dpapiUnprotect(encrypted);
    if (clear == null) {
      throw const SecretUnprotectException(
        '无法解开 DPAPI 凭据（可能不是同一 Windows 用户或凭据已损坏）',
      );
    }
    try {
      return utf8.decode(clear);
    } on FormatException catch (error) {
      throw SecretUnprotectException('解密后的凭据内容无效', error);
    }
  }
  if (value.startsWith(localMasterKeyPrefix)) {
    throw const SecretUnprotectException(
      'macOS 凭据用钥匙串主密钥加密，纯 Dart CLI 无法解开；'
      '请改用 --server-url / --terminal-id / --token 或环境变量',
    );
  }
  return value;
}

Uint8List? _dpapiUnprotect(Uint8List encrypted) {
  final crypt32 = DynamicLibrary.open('crypt32.dll');
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final unprotect = crypt32
      .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
        'CryptUnprotectData',
      );
  final localFree = kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
    'LocalFree',
  );

  final inputBytes = calloc<Uint8>(encrypted.length);
  final entropyBytes = calloc<Uint8>(_entropy.length);
  final input = calloc<_DataBlob>();
  final entropy = calloc<_DataBlob>();
  final output = calloc<_DataBlob>();
  try {
    inputBytes.asTypedList(encrypted.length).setAll(0, encrypted);
    entropyBytes.asTypedList(_entropy.length).setAll(0, _entropy);
    input.ref.cbData = encrypted.length;
    input.ref.pbData = inputBytes;
    entropy.ref.cbData = _entropy.length;
    entropy.ref.pbData = entropyBytes;

    final ok = unprotect(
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
    final outputPtr = output.ref.pbData;
    if (outputPtr == nullptr || output.ref.cbData == 0) {
      return Uint8List(0);
    }
    return Uint8List.fromList(outputPtr.asTypedList(output.ref.cbData));
  } finally {
    if (output.ref.pbData != nullptr) {
      localFree(output.ref.pbData.cast<Void>());
    }
    calloc.free(output);
    calloc.free(entropy);
    calloc.free(input);
    calloc.free(entropyBytes);
    calloc.free(inputBytes);
  }
}
