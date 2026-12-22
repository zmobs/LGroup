import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 原生 sidecar 二进制的架构标识；读不出来时返回 null。
enum NativeBinaryArch { x64, arm64, x86, universal }

extension NativeBinaryArchWire on NativeBinaryArch {
  String get wire => switch (this) {
    NativeBinaryArch.x64 => 'x64',
    NativeBinaryArch.arm64 => 'arm64',
    NativeBinaryArch.x86 => 'x86',
    NativeBinaryArch.universal => 'universal',
  };
}

/// 计算文件 SHA256（小写十六进制）。
Future<String> sha256File(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

/// 读取 PE / ELF / Mach-O 头里的架构；不支持或损坏时返回 null。
Future<NativeBinaryArch?> readNativeBinaryArch(File file) async {
  final RandomAccessFile handle;
  try {
    handle = await file.open();
  } on FileSystemException {
    return null;
  }
  try {
    final header = await handle.read(64);
    if (header.length < 20) {
      return null;
    }
    // PE：MZ + e_lfanew + "PE\0\0" + machine。
    if (header[0] == 0x4d && header[1] == 0x5a) {
      final peOffset = _u32(header, 0x3c);
      if (peOffset <= 0 || peOffset > 0x10000000) {
        return null;
      }
      await handle.setPosition(peOffset);
      final pe = await handle.read(24);
      if (pe.length < 6 || pe[0] != 0x50 || pe[1] != 0x45) {
        return null;
      }
      final machine = _u16(pe, 4);
      return switch (machine) {
        0x8664 => NativeBinaryArch.x64,
        0xaa64 => NativeBinaryArch.arm64,
        0x014c => NativeBinaryArch.x86,
        _ => null,
      };
    }
    // ELF：0x7f 'ELF' + e_machine。
    if (header[0] == 0x7f &&
        header[1] == 0x45 &&
        header[2] == 0x4c &&
        header[3] == 0x46) {
      final machine = _u16(header, 0x12);
      return switch (machine) {
        0x3e => NativeBinaryArch.x64,
        0xb7 => NativeBinaryArch.arm64,
        0x03 => NativeBinaryArch.x86,
        _ => null,
      };
    }
    // Mach-O：0xFEEDFACF（64 位）或 0xCFFAEDFE（大小端）。
    final magic = _u32(header, 0);
    if (magic == 0xfeedfacf || magic == 0xcffaedfe) {
      final cpu = _u32(header, 4);
      return switch (cpu & 0x00ffffff) {
        0x00000007 => NativeBinaryArch.x64,
        0x0000000c => NativeBinaryArch.arm64,
        _ => null,
      };
    }
    // Fat binary：同时包含多架构。
    if (magic == 0xcafebabe || magic == 0xbebafeca) {
      return NativeBinaryArch.universal;
    }
    return null;
  } finally {
    await handle.close();
  }
}

int _u16(List<int> bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _u32(List<int> bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// 校验二进制架构与当前进程是否一致。
Future<String?> verifyNativeBinaryArch({
  required File file,
  required String expectedArch,
  required String platform,
}) async {
  final actual = await readNativeBinaryArch(file);
  if (actual == null) {
    // 读不出架构不直接拒绝（测试替身/非标准格式），交给启动失败兜底。
    return null;
  }
  if (actual == NativeBinaryArch.universal) {
    return null;
  }
  if (actual.wire != expectedArch) {
    return '原生产物架构为 ${actual.wire}，当前平台需要 $platform/$expectedArch';
  }
  return null;
}

/// 方便测试的字节级工具。
Uint8List readUint8List(List<int> bytes) => Uint8List.fromList(bytes);
