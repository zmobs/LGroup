import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:lgroup_app_core/app_core.dart';

/// 编译期配置的插件市场公钥（base64url，32 字节 raw）。
///
/// 发布构建通过 `--dart-define=DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY=...` 注入；
/// 为空时由服务端 `/api/market/public-key` 下发，但必须命中指纹 allowlist。
const String kPluginMarketPublicKey = String.fromEnvironment(
  'DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY',
);

/// 允许的公钥指纹（SHA256 hex），逗号分隔；用于轮换与防 MITM。
const String kPluginMarketKeyFingerprints = String.fromEnvironment(
  'DOBUILDER_PLUGIN_MARKET_KEY_FINGERPRINTS',
);

Set<String> get configuredPluginMarketFingerprints {
  return <String>{
    for (final item in kPluginMarketKeyFingerprints.split(','))
      if (item.trim().isNotEmpty) item.trim().toLowerCase(),
  };
}

/// 一次验签结果。
final class PluginSignatureCheck {
  const PluginSignatureCheck({required this.ok, this.message = ''});

  final bool ok;
  final String message;
}

/// 校验公钥指纹是否在 allowlist 内；allowlist 为空时只接受显式注入的公钥。
PluginSignatureCheck checkPluginMarketKey(String publicKey) {
  final bytes = _decodeBase64Url(publicKey);
  if (bytes == null || bytes.length != 32) {
    return const PluginSignatureCheck(ok: false, message: '插件市场公钥格式不正确');
  }
  final allowlist = configuredPluginMarketFingerprints;
  if (allowlist.isEmpty) {
    if (kPluginMarketPublicKey.isEmpty) {
      return const PluginSignatureCheck(
        ok: false,
        message: '未配置插件市场公钥指纹，无法安装原生插件',
      );
    }
    return const PluginSignatureCheck(ok: true);
  }
  final fingerprint = crypto.sha256.convert(bytes).toString().toLowerCase();
  if (!allowlist.contains(fingerprint)) {
    return PluginSignatureCheck(
      ok: false,
      message: '插件市场公钥指纹不匹配（$fingerprint）',
    );
  }
  return const PluginSignatureCheck(ok: true);
}

/// 验证服务端对原始 manifest 的 Ed25519 签名。
Future<PluginSignatureCheck> verifyPluginManifestSignature({
  required Map<String, Object?> manifest,
  required String signature,
  required String publicKey,
}) async {
  final keyBytes = _decodeBase64Url(publicKey);
  final signatureBytes = _decodeBase64Url(signature);
  if (keyBytes == null || keyBytes.length != 32) {
    return const PluginSignatureCheck(ok: false, message: '插件签名公钥不合法');
  }
  if (signatureBytes == null || signatureBytes.length != 64) {
    return const PluginSignatureCheck(ok: false, message: '插件 manifest 签名不合法');
  }
  final algorithm = Ed25519();
  final signer = SimplePublicKey(keyBytes, type: KeyPairType.ed25519);
  try {
    final ok = await algorithm.verify(
      utf8.encode(canonicalAppJson(manifest)),
      signature: Signature(signatureBytes, publicKey: signer),
    );
    return PluginSignatureCheck(
      ok: ok,
      message: ok ? '' : '插件 manifest 签名校验失败',
    );
  } catch (error) {
    return PluginSignatureCheck(ok: false, message: '插件 manifest 验签失败：$error');
  }
}

Uint8List? _decodeBase64Url(String value) {
  var raw = value.trim().replaceAll('-', '+').replaceAll('_', '/');
  final remainder = raw.length % 4;
  if (remainder == 1) {
    return null;
  }
  if (remainder != 0) {
    raw = raw.padRight(raw.length + (4 - remainder), '=');
  }
  try {
    return base64.decode(raw);
  } catch (_) {
    return null;
  }
}
