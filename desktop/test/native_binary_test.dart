import 'dart:io';
import 'dart:typed_data';

import 'package:lgroup_app_kit/services/plugins/native_binary.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _peBytes({required int machine}) {
  final bytes = Uint8List(512);
  bytes[0] = 0x4d;
  bytes[1] = 0x5a;
  // e_lfanew = 0x80
  bytes[0x3c] = 0x80;
  bytes[0x80] = 0x50;
  bytes[0x81] = 0x45;
  bytes[0x84] = machine & 0xff;
  bytes[0x85] = (machine >> 8) & 0xff;
  return bytes;
}

Uint8List _elfBytes({required int machine}) {
  final bytes = Uint8List(64);
  bytes[0] = 0x7f;
  bytes[1] = 0x45;
  bytes[2] = 0x4c;
  bytes[3] = 0x46;
  bytes[0x12] = machine & 0xff;
  bytes[0x13] = (machine >> 8) & 0xff;
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('读取 PE 架构', () async {
    final file = File(
      '${Directory.systemTemp.path}/dobuilder_pe_${DateTime.now().microsecondsSinceEpoch}.bin',
    );
    addTearDown(() {
      if (file.existsSync()) {
        file.deleteSync();
      }
    });
    await file.writeAsBytes(_peBytes(machine: 0x8664));
    expect(await readNativeBinaryArch(file), NativeBinaryArch.x64);
    await file.writeAsBytes(_peBytes(machine: 0xaa64));
    expect(await readNativeBinaryArch(file), NativeBinaryArch.arm64);
  });

  test('读取 ELF 架构', () async {
    final file = File(
      '${Directory.systemTemp.path}/dobuilder_elf_${DateTime.now().microsecondsSinceEpoch}.bin',
    );
    addTearDown(() {
      if (file.existsSync()) {
        file.deleteSync();
      }
    });
    await file.writeAsBytes(_elfBytes(machine: 0x3e));
    expect(await readNativeBinaryArch(file), NativeBinaryArch.x64);
    await file.writeAsBytes(_elfBytes(machine: 0xb7));
    expect(await readNativeBinaryArch(file), NativeBinaryArch.arm64);
  });

  test('架构不匹配时返回可读错误', () async {
    final file = File(
      '${Directory.systemTemp.path}/dobuilder_arch_${DateTime.now().microsecondsSinceEpoch}.bin',
    );
    addTearDown(() {
      if (file.existsSync()) {
        file.deleteSync();
      }
    });
    await file.writeAsBytes(_peBytes(machine: 0xaa64));
    final error = await verifyNativeBinaryArch(
      file: file,
      expectedArch: 'x64',
      platform: 'windows',
    );
    expect(error, contains('arm64'));
  });
}
