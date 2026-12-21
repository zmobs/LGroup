import 'dart:convert';
import 'dart:typed_data';

import 'package:dobuilder_app_kit/services/ncm_decoder.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/ecb.dart';

const String _keyPrefix = 'neteasecloudmusic';
const String _metaPrefix = "163 key(Don't modify):";

Uint8List _aesEcbEncrypt(Uint8List key, Uint8List data) {
  final cipher = ECBBlockCipher(AESEngine())..init(true, KeyParameter(key));
  final output = Uint8List(data.length);
  final inBlock = Uint8List(16);
  final outBlock = Uint8List(16);
  for (var offset = 0; offset < data.length; offset += 16) {
    inBlock.setAll(0, data.sublist(offset, offset + 16));
    cipher.processBlock(inBlock, 0, outBlock, 0);
    output.setAll(offset, outBlock);
  }
  return output;
}

/// 与 NcmDecoder 相同的 RC4 变体 KSA。
Uint8List _buildKeybox(Uint8List key) {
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

/// PKCS7 填充（与真实 ncm meta 段一致）。
Uint8List _padToBlock(Uint8List data) {
  final pad = 16 - (data.length % 16);
  return Uint8List.fromList([...data, ...List.filled(pad, pad)]);
}

void _writeUint32(List<int> out, int value) {
  out
    ..add(value & 0xff)
    ..add((value >> 8) & 0xff)
    ..add((value >> 16) & 0xff)
    ..add((value >> 24) & 0xff);
}

/// 构造一个合成 .ncm 容器（与真实格式结构一致，密钥自选）。
Uint8List _buildNcm({
  required Uint8List audio,
  required String jsonText,
  String rc4KeyText = 'test-rc4-key!!!',
}) {
  final coreKey = utf8.encode('hzHRAmso5kInbaxW');
  final metaKey = utf8.encode('#14ljk_!\\]&0U<\'(');
  final rc4Key = utf8.encode(rc4KeyText);
  assert((_keyPrefix.length + rc4Key.length) % 16 == 0, 'key 段需为 16 倍长');

  // key 段：AES-ECB 加密（前缀 + rc4Key），逐字节 XOR 0x64。
  final keyPlain = Uint8List.fromList([...utf8.encode(_keyPrefix), ...rc4Key]);
  final keyData = _aesEcbEncrypt(coreKey, keyPlain);
  for (var i = 0; i < keyData.length; i++) {
    keyData[i] ^= 0x64;
  }

  // meta 段："music:" + JSON → PKCS7 → AES-ECB → Base64 → 前缀 → XOR 0x63。
  final jsonPlain = _padToBlock(utf8.encode('music:$jsonText'));
  final b64 = base64.encode(_aesEcbEncrypt(metaKey, jsonPlain));
  final metaData = utf8.encode('$_metaPrefix$b64');
  for (var i = 0; i < metaData.length; i++) {
    metaData[i] ^= 0x63;
  }

  // 音频段：keybox 密钥流逐字节异或（异或可逆，加密即解密）。
  final keybox = _buildKeybox(rc4Key);
  final encryptedAudio = Uint8List.fromList(audio);
  for (var i = 0; i < encryptedAudio.length; i++) {
    final j = (i + 1) & 0xff;
    encryptedAudio[i] ^=
        keybox[(keybox[j] + keybox[(keybox[j] + j) & 0xff]) & 0xff];
  }

  final out = <int>[...utf8.encode('CTENFDAM'), 0x01, 0x70];
  _writeUint32(out, keyData.length);
  out.addAll(keyData);
  _writeUint32(out, metaData.length);
  out.addAll(metaData);
  _writeUint32(out, 0); // CRC32
  out.add(0); // 封面间隔
  _writeUint32(out, 0); // 封面帧总长度
  _writeUint32(out, 0); // 封面数据长度
  out.addAll(encryptedAudio);
  return Uint8List.fromList(out);
}

void main() {
  test('解码合成 ncm：还原 mp3 音频流与 meta JSON', () {
    final original = Uint8List.fromList([
      ...utf8.encode('ID3'),
      ...List<int>.generate(500, (i) => i % 256),
    ]);
    const jsonText = '{"musicName":"测试歌曲","artist":["歌手甲","歌手乙"]}';

    final result = NcmDecoder.decode(
      _buildNcm(audio: original, jsonText: jsonText),
    );

    expect(result.format, 'mp3');
    expect(result.audio, original);
    expect(result.meta?['musicName'], '测试歌曲');
    expect(result.meta?['artist'], ['歌手甲', '歌手乙']);
  });

  test('解码合成 ncm：嗅探 fLaC 头返回 flac', () {
    final original = Uint8List.fromList([
      ...utf8.encode('fLaC'),
      ...List<int>.filled(100, 0x55),
    ]);

    final result = NcmDecoder.decode(
      _buildNcm(audio: original, jsonText: '{"musicName":"flac"}'),
    );

    expect(result.format, 'flac');
    expect(result.audio, original);
  });

  test('meta 段损坏时返回 null meta，音频仍可解出', () {
    final original = Uint8List.fromList([
      ...utf8.encode('ID3'),
      ...List<int>.filled(64, 0x11),
    ]);
    final container = _buildNcm(audio: original, jsonText: '{"a":1}');
    // 找到 meta 段并替换为非法内容：直接塞一段非 Base64 的 meta。
    final brokenMeta = utf8.encode('$_metaPrefix@@@@@@@@@@@@@@');
    for (var i = 0; i < brokenMeta.length; i++) {
      brokenMeta[i] ^= 0x63;
    }
    // meta 段位置：8(魔数)+2(间隔)+4+keyLen+4 之后的 metaLen 段。
    // key 段长度位置：8(魔数)+2(间隔) 后的 4 字节 LE。
    final keyLen =
        container[10] |
        (container[11] << 8) |
        (container[12] << 16) |
        (container[13] << 24);
    final metaStart = 8 + 2 + 4 + keyLen;
    final metaLen =
        container[metaStart] |
        (container[metaStart + 1] << 8) |
        (container[metaStart + 2] << 16) |
        (container[metaStart + 3] << 24);
    expect(metaLen, greaterThanOrEqualTo(brokenMeta.length));
    final patched = Uint8List.fromList(container);
    patched.setRange(
      metaStart + 4,
      metaStart + 4 + brokenMeta.length,
      brokenMeta,
    );

    final result = NcmDecoder.decode(patched);

    expect(result.meta, isNull);
    expect(result.audio, original);
  });

  test('魔数不符时抛 FormatException', () {
    final bad = Uint8List.fromList(utf8.encode('not-an-ncm-file-at-all'));
    expect(() => NcmDecoder.decode(bad), throwsFormatException);
  });

  test('key 前缀不符时抛 FormatException', () {
    // 构造 key 段前缀错误（不以 neteasecloudmusic 开头）的容器。
    final coreKey = utf8.encode('hzHRAmso5kInbaxW');
    final badKeyPlain = Uint8List.fromList(
      utf8.encode('wrong-prefix-xxx0123456789abcdef'),
    );
    final keyData = _aesEcbEncrypt(coreKey, badKeyPlain);
    for (var i = 0; i < keyData.length; i++) {
      keyData[i] ^= 0x64;
    }
    final out = <int>[...utf8.encode('CTENFDAM'), 0x01, 0x70];
    _writeUint32(out, keyData.length);
    out.addAll(keyData);
    _writeUint32(out, 0); // 空 meta
    _writeUint32(out, 0); // CRC32
    out.add(0);
    _writeUint32(out, 0); // 封面
    out.addAll(List<int>.filled(32, 0));

    expect(
      () => NcmDecoder.decode(Uint8List.fromList(out)),
      throwsFormatException,
    );
  });
}
