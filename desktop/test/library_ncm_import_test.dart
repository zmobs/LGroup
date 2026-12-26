import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/ecb.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

Uint8List _buildNcm({required Uint8List audio, required String jsonText}) {
  final coreKey = utf8.encode('hzHRAmso5kInbaxW');
  final metaKey = utf8.encode('#14ljk_!\\]&0U<\'(');
  final rc4Key = utf8.encode('test-rc4-key!!!');
  final keyPlain = Uint8List.fromList([...utf8.encode(_keyPrefix), ...rc4Key]);
  final keyData = _aesEcbEncrypt(coreKey, keyPlain);
  for (var i = 0; i < keyData.length; i += 1) {
    keyData[i] ^= 0x64;
  }
  final jsonPlain = _padToBlock(utf8.encode('music:$jsonText'));
  final b64 = base64.encode(_aesEcbEncrypt(metaKey, jsonPlain));
  final metaData = utf8.encode('$_metaPrefix$b64');
  for (var i = 0; i < metaData.length; i += 1) {
    metaData[i] ^= 0x63;
  }
  final keybox = _buildKeybox(rc4Key);
  final encryptedAudio = Uint8List.fromList(audio);
  for (var i = 0; i < encryptedAudio.length; i += 1) {
    final j = (i + 1) & 0xff;
    encryptedAudio[i] ^=
        keybox[(keybox[j] + keybox[(keybox[j] + j) & 0xff]) & 0xff];
  }
  final out = <int>[...utf8.encode('CTENFDAM'), 0x01, 0x70];
  _writeUint32(out, keyData.length);
  out.addAll(keyData);
  _writeUint32(out, metaData.length);
  out.addAll(metaData);
  _writeUint32(out, 0);
  out.add(0);
  _writeUint32(out, 0);
  _writeUint32(out, 0);
  out.addAll(encryptedAudio);
  return Uint8List.fromList(out);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory tempDir;
  late Directory dataDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('library_ncm_test_');
    dataDir = Directory(p.join(tempDir.path, 'data'));
    await dataDir.create(recursive: true);
  });

  tearDown(() async {
    await LibraryService.sharedFor(dataDir).close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  PluginActionDispatcher dispatcher(String pluginId) {
    return PluginUiActionRegistry.builtin().dispatcherFor(
      pluginId: pluginId,
      dataDirectory: dataDir,
      permissions: const <String>{'library', 'files'},
    );
  }

  test('library.item.import 解密 ncm 并按音频入库', () async {
    final audio = Uint8List.fromList([
      ...utf8.encode('ID3'),
      ...List<int>.generate(512, (i) => i % 256),
    ]);
    final ncmFile = File(p.join(tempDir.path, 'source', 'cloud.ncm'));
    await ncmFile.parent.create(recursive: true);
    await ncmFile.writeAsBytes(
      _buildNcm(audio: audio, jsonText: '{"musicName":"测试歌曲"}'),
      flush: true,
    );

    final result = await dispatcher('com.dobuilder.music')
        .dispatch('library.item.import', <String, Object?>{
          'paths': <Object?>[ncmFile.path],
        });
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state['added'], 1);
    final item = ((result.state['items']! as List).single as Map);
    expect(item['fileName'], 'cloud.mp3');
    expect(item['mediaKind'], 'audio');
    expect(item['owned'], isTrue);

    final service = LibraryService.sharedFor(dataDir);
    final stored = await service.itemById('${item['id']}');
    expect(stored, isNotNull);
    final storedBytes = await File(service.absolutePathOf(stored!))
        .readAsBytes();
    expect(storedBytes, audio);
  });

  test('损坏的 ncm 返回明确错误且不落库', () async {
    final badFile = File(p.join(tempDir.path, 'source', 'broken.ncm'));
    await badFile.parent.create(recursive: true);
    await badFile.writeAsString('not-an-ncm');

    final result = await dispatcher('com.dobuilder.music')
        .dispatch('library.item.import', <String, Object?>{
          'paths': <Object?>[badFile.path],
        });
    expect(result.ok, isFalse);
    expect(result.code, 'library_error');
    expect(result.message, contains('无法解密'));
    expect(await LibraryService.sharedFor(dataDir).allItems(), isEmpty);
  });
}
