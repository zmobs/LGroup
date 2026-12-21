import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/ecb.dart';

/// 一次 .ncm 解密的结果。
class NcmDecodeResult {
  const NcmDecodeResult({required this.audio, required this.format, this.meta});

  /// 解密后的原始音频流。
  final Uint8List audio;

  /// 嗅探出的音频格式（'mp3' 或 'flac'）。
  final String format;

  /// ncm 内嵌的元数据 JSON（解析失败或缺失时为 null）。
  final Map<String, dynamic>? meta;
}

/// 网易云音乐 .ncm 加密音频的本地解密器。
///
/// ncm 是把原始 mp3/flac 用固定密钥体系加密后的私有容器格式，音频流本身
/// 未转码，解密后即为可播放的原始文件。整个流程不依赖网络。
abstract final class NcmDecoder {
  /// 容器魔数。
  static const List<int> _magic = [
    0x43, 0x54, 0x45, 0x4E, 0x46, 0x44, 0x41, 0x4D, // "CTENFDAM"
  ];

  /// key 段 AES-128-ECB 核心密钥。
  static final Uint8List _coreKey = utf8.encode('hzHRAmso5kInbaxW');

  /// meta 段 AES-128-ECB 元数据密钥。
  static final Uint8List _metaKey = utf8.encode('#14ljk_!\\]&0U<\'(');

  /// 解密后 key 的固定前缀，去掉后即 RC4 密钥。
  static const String _keyPrefix = 'neteasecloudmusic';

  /// meta 段混淆前缀（Base64 前需跳过的 22 字节）。
  static const String _metaPrefix = "163 key(Don't modify):";

  /// meta 段解密后 JSON 正文前的固定前缀。
  static const String _metaJsonPrefix = 'music:';

  /// 解密一段 .ncm 容器，格式非法或密钥异常时抛 [FormatException]。
  static NcmDecodeResult decode(Uint8List bytes) {
    final reader = _ByteReader(bytes);
    if (bytes.length < _magic.length ||
        !_listEquals(bytes.sublist(0, _magic.length), _magic)) {
      throw const FormatException('不是有效的 ncm 文件（魔数不符）');
    }
    reader.skip(_magic.length); // 魔数
    reader.skip(2); // 间隔 2 字节

    // key 段：XOR 0x64 → AES-ECB 解密 → 去掉固定前缀得到 RC4 密钥。
    final keyData = reader.readChunk();
    for (var i = 0; i < keyData.length; i++) {
      keyData[i] ^= 0x64;
    }
    final decryptedKey = _aesEcbDecrypt(_coreKey, keyData);
    final prefix = utf8.encode(_keyPrefix);
    if (decryptedKey.length <= prefix.length ||
        !_listEquals(decryptedKey.sublist(0, prefix.length), prefix)) {
      throw const FormatException('ncm key 段解密失败');
    }
    final rc4Key = decryptedKey.sublist(prefix.length);

    // meta 段：XOR 0x63 → 去 22 字节前缀 → Base64 → AES-ECB → JSON（可缺失）。
    final metaData = reader.readChunk();
    Map<String, dynamic>? meta;
    if (metaData.length > _metaPrefix.length) {
      meta = _tryParseMeta(metaData);
    }

    reader.skip(4); // CRC32
    reader.skip(1); // 封面间隔
    final coverFrameLength = reader.readUint32();
    final imageLength = reader.readUint32();
    reader.skip(imageLength);
    final rest = coverFrameLength - imageLength;
    if (rest > 0) {
      reader.skip(rest);
    }

    // 音频段：keybox 由 RC4 变体 KSA 生成，逐字节异或还原。
    final audio = Uint8List.sublistView(bytes, reader.offset);
    final keybox = _buildKeybox(rc4Key);
    for (var i = 0; i < audio.length; i++) {
      final j = (i + 1) & 0xff;
      audio[i] ^= keybox[(keybox[j] + keybox[(keybox[j] + j) & 0xff]) & 0xff];
    }

    return NcmDecodeResult(
      audio: audio,
      format: _sniffFormat(audio),
      meta: meta,
    );
  }

  static Map<String, dynamic>? _tryParseMeta(Uint8List metaData) {
    try {
      for (var i = 0; i < metaData.length; i++) {
        metaData[i] ^= 0x63;
      }
      final b64 = base64.decode(
        utf8.decode(metaData.sublist(_metaPrefix.length)),
      );
      final decrypted = _aesEcbDecrypt(_metaKey, b64);
      if (decrypted.length <= _metaJsonPrefix.length) {
        return null;
      }
      final jsonText = utf8.decode(decrypted.sublist(_metaJsonPrefix.length));
      final decoded = jsonDecode(jsonText);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// RC4 变体 KSA：生成 256 字节 keybox。
  static Uint8List _buildKeybox(Uint8List key) {
    final keybox = Uint8List.fromList(List.generate(256, (i) => i));
    var c = 0;
    var lastByte = 0;
    var keyOffset = 0;
    for (var i = 0; i < 256; i++) {
      final swap = keybox[i];
      c = (swap + lastByte + key[keyOffset]) & 0xff;
      keyOffset = (keyOffset + 1) % key.length;
      keybox[i] = keybox[c];
      keybox[c] = swap;
      lastByte = c;
    }
    return keybox;
  }

  /// AES-128-ECB 解密（输入为 16 字节整数倍），解密后按参考实现剥掉
  /// PKCS7 填充（以末字节为填充长度，超过 16 视为无填充）。
  static Uint8List _aesEcbDecrypt(Uint8List key, Uint8List data) {
    if (data.isEmpty || data.length % 16 != 0) {
      throw const FormatException('AES-ECB 输入长度必须是 16 的整数倍');
    }
    final cipher = ECBBlockCipher(AESEngine())..init(false, KeyParameter(key));
    final output = Uint8List(data.length);
    final inBlock = Uint8List(16);
    final outBlock = Uint8List(16);
    for (var offset = 0; offset < data.length; offset += 16) {
      inBlock.setAll(0, data.sublist(offset, offset + 16));
      cipher.processBlock(inBlock, 0, outBlock, 0);
      output.setAll(offset, outBlock);
    }
    var pad = output.last;
    if (pad > 16 || pad > output.length) {
      pad = 0;
    }
    return Uint8List.sublistView(output, 0, output.length - pad);
  }

  static String _sniffFormat(Uint8List head) {
    if (head.length >= 4 &&
        head[0] == 0x66 && // f
        head[1] == 0x4C && // L
        head[2] == 0x61 && // a
        head[3] == 0x43) {
      return 'flac';
    }
    if (head.length >= 3 &&
        head[0] == 0x49 && // I
        head[1] == 0x44 && // D
        head[2] == 0x33) {
      return 'mp3';
    }
    if (head.isNotEmpty && (head[0] & 0xE0) == 0xE0) {
      return 'mp3';
    }
    throw const FormatException('解密结果不是 mp3 或 flac');
  }

  static bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

/// .ncm 容器的顺序读取游标。
final class _ByteReader {
  _ByteReader(this._bytes);

  final Uint8List _bytes;
  int offset = 0;

  int get remaining => _bytes.length - offset;

  void skip(int count) {
    if (offset + count > _bytes.length) {
      throw const FormatException('ncm 文件结构不完整');
    }
    offset += count;
  }

  /// 读一个 uint32 LE 长度头 + 对应长度的数据块。
  Uint8List readChunk() {
    final length = readUint32();
    if (length < 0 || offset + length > _bytes.length) {
      throw const FormatException('ncm 文件结构不完整');
    }
    final chunk = Uint8List.sublistView(_bytes, offset, offset + length);
    offset += length;
    return chunk;
  }

  int readUint32() {
    if (offset + 4 > _bytes.length) {
      throw const FormatException('ncm 文件结构不完整');
    }
    final value =
        _bytes[offset] |
        (_bytes[offset + 1] << 8) |
        (_bytes[offset + 2] << 16) |
        (_bytes[offset + 3] << 24);
    offset += 4;
    return value;
  }
}
