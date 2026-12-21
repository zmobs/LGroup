import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';

class HostsException implements Exception {
  const HostsException(this.message, {this.details});

  final String message;
  final String? details;

  @override
  String toString() => message;
}

/// hosts 文件内容快照。
class HostsSnapshot {
  const HostsSnapshot({required this.text, required this.exists});

  /// 已统一为 `\n` 换行，并去掉 BOM，可直接放进编辑器。
  final String text;
  final bool exists;
}

class HostsSaveResult {
  const HostsSaveResult({required this.elevated, this.backupPath});

  final bool elevated;
  final String? backupPath;
}

/// hosts 文件中的一条映射。
class HostsEntry {
  const HostsEntry({
    required this.lineIndex,
    required this.ip,
    required this.hostnames,
    required this.enabled,
    this.comment,
  });

  /// 在编辑器文本中的行号（从 0 开始）。
  final int lineIndex;
  final String ip;
  final List<String> hostnames;
  final bool enabled;
  final String? comment;

  String get hostnameText => hostnames.join(' ');
}

/// 读写系统 hosts 文件。
///
/// 普通权限下写入失败时，会通过 UAC 启动一个临时的管理员 PowerShell
/// 进程完成覆盖写入。保存前会把原文件复制到应用数据目录作为备份。
class HostsService {
  HostsService({String? filePath, this.backupDirectory})
    : filePath = filePath ?? defaultPath;

  final String filePath;
  final Directory? backupDirectory;

  static const int maxBackups = 20;

  static String get defaultPath {
    if (!Platform.isWindows) {
      return '/etc/hosts';
    }
    final root =
        Platform.environment['SystemRoot'] ??
        Platform.environment['windir'] ??
        r'C:\Windows';
    return p.join(root, 'System32', 'drivers', 'etc', 'hosts');
  }

  static const String _template = '''
# Hosts 文件由 DoBuilder 创建
# 每行一条映射：IP 主机名 [别名...]
127.0.0.1 localhost
::1 localhost
''';

  Future<HostsSnapshot> read() async {
    final file = File(filePath);
    try {
      if (!await file.exists()) {
        return const HostsSnapshot(text: _template, exists: false);
      }
      final bytes = await file.readAsBytes();
      final text = normalizeForEditor(
        const Utf8Decoder(allowMalformed: true).convert(bytes),
      );
      return HostsSnapshot(text: text, exists: true);
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hosts',
        '读取 hosts 文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      throw HostsException('读取 hosts 文件失败：${error.message}');
    }
  }

  Future<bool> isElevated() async {
    if (!Platform.isWindows) {
      return false;
    }
    const script =
        r'$principal = New-Object Security.Principal.WindowsPrincipal'
        r'([Security.Principal.WindowsIdentity]::GetCurrent());'
        r'$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)';
    try {
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ], runInShell: false);
      return result.stdout.toString().trim().toLowerCase() == 'true';
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hosts',
        '检查管理员权限失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 写入 hosts 文件；没有权限时自动请求管理员授权。
  Future<HostsSaveResult> save(String text) async {
    final file = File(filePath);
    final backupPath = await _backup(file);
    final bytes = Uint8List.fromList(utf8.encode(normalizeForDisk(text)));
    var elevated = false;

    try {
      await file.writeAsBytes(bytes, flush: true);
    } on FileSystemException catch (error, stackTrace) {
      if (!_isAccessDenied(error)) {
        AppLogger.instance.error(
          'Hosts',
          '写入 hosts 文件失败',
          error: error,
          stackTrace: stackTrace,
        );
        throw HostsException(
          '写入 hosts 文件失败：${error.message}',
          details: '$error\n$stackTrace',
        );
      }
      if (!Platform.isWindows) {
        throw HostsException('没有权限写入 hosts 文件：${error.message}');
      }
      await _writeElevated(bytes);
      elevated = true;
    }

    AppLogger.instance.info(
      'Hosts',
      'hosts 文件已保存${elevated ? '（管理员权限）' : ''}'
          '${backupPath == null ? '' : '，备份：$backupPath'}',
    );
    return HostsSaveResult(elevated: elevated, backupPath: backupPath);
  }

  Future<String?> _backup(File target) async {
    final directory = backupDirectory;
    if (directory == null) {
      return null;
    }
    try {
      if (!await target.exists()) {
        return null;
      }
      await directory.create(recursive: true);
      final stamp = _stamp(DateTime.now());
      var backup = File(p.join(directory.path, 'hosts-$stamp.bak'));
      var suffix = 1;
      while (await backup.exists()) {
        backup = File(p.join(directory.path, 'hosts-$stamp-${suffix++}.bak'));
      }
      await target.copy(backup.path);
      await _pruneBackups(directory);
      return backup.path;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Hosts',
        '备份 hosts 文件失败',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _pruneBackups(Directory directory) async {
    try {
      final backups = <File>[];
      await for (final entity in directory.list()) {
        if (entity is File &&
            p.basename(entity.path).startsWith('hosts-') &&
            entity.path.toLowerCase().endsWith('.bak')) {
          backups.add(entity);
        }
      }
      backups.sort((a, b) => b.path.compareTo(a.path));
      for (final file in backups.skip(maxBackups)) {
        try {
          await file.delete();
        } catch (_) {
          // 单个备份删除失败不影响保存。
        }
      }
    } catch (_) {
      // 清理备份失败不影响保存。
    }
  }

  Future<void> _writeElevated(Uint8List bytes) async {
    final temp = await Directory.systemTemp.createTemp('dobuilder-hosts-');
    try {
      final source = File(p.join(temp.path, 'hosts.new'));
      await source.writeAsBytes(bytes, flush: true);
      final status = File(p.join(temp.path, 'status.txt'));

      final targetPath = _escapePowerShell(filePath);
      final sourcePath = _escapePowerShell(source.path);
      final statusPath = _escapePowerShell(status.path);

      final inner =
          '''
\$ErrorActionPreference = 'Stop'
try {
  if (Test-Path -LiteralPath '$targetPath') {
    Set-ItemProperty -LiteralPath '$targetPath' -Name IsReadOnly -Value \$false -ErrorAction SilentlyContinue
  }
  Copy-Item -LiteralPath '$sourcePath' -Destination '$targetPath' -Force
  Set-Content -LiteralPath '$statusPath' -Value 'OK' -Encoding UTF8
} catch {
  Set-Content -LiteralPath '$statusPath' -Value ('ERR|' + \$_.Exception.Message) -Encoding UTF8
}
''';

      final outer =
          '''
\$ErrorActionPreference = 'Stop'
try {
  \$process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -Wait -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-EncodedCommand','${_encodePowerShell(inner)}')
  exit \$process.ExitCode
} catch {
  exit 1
}
''';

      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-EncodedCommand',
        _encodePowerShell(outer),
      ], runInShell: false);

      if (!await status.exists()) {
        AppLogger.instance.warn(
          'Hosts',
          '管理员写入未完成，退出码 ${result.exitCode}：${result.stderr}',
        );
        throw const HostsException('未获得管理员授权，hosts 文件未修改');
      }

      final statusText = const Utf8Decoder(allowMalformed: true)
          .convert(await status.readAsBytes())
          .replaceFirst('\uFEFF', '')
          .trim();
      if (statusText == 'OK') {
        return;
      }
      final detail = statusText.startsWith('ERR|')
          ? statusText.substring(4)
          : statusText;
      throw HostsException('写入 hosts 文件失败：${detail.isEmpty ? '未知错误' : detail}');
    } on ProcessException catch (error, stackTrace) {
      throw HostsException(
        '无法启动管理员权限进程：${error.message}',
        details: '$error\n$stackTrace',
      );
    } finally {
      try {
        await temp.delete(recursive: true);
      } catch (_) {
        // 临时目录清理失败可以忽略。
      }
    }
  }

  bool _isAccessDenied(FileSystemException error) {
    final code = error.osError?.errorCode;
    if (code == 5 || code == 19) {
      return true;
    }
    final message = error.message.toLowerCase();
    return message.contains('access is denied') ||
        message.contains('拒绝访问') ||
        message.contains('permission denied');
  }

  static String _stamp(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}${two(time.month)}${two(time.day)}-'
        '${two(time.hour)}${two(time.minute)}${two(time.second)}'
        '${time.millisecond.toString().padLeft(3, '0')}';
  }

  static String _escapePowerShell(String value) => value.replaceAll("'", "''");

  /// PowerShell `-EncodedCommand` 需要 UTF-16LE + Base64。
  static String _encodePowerShell(String script) {
    final data = ByteData(script.length * 2);
    for (var index = 0; index < script.length; index++) {
      data.setUint16(index * 2, script.codeUnitAt(index), Endian.little);
    }
    return base64.encode(data.buffer.asUint8List());
  }

  /// 编辑器统一使用 `\n`，并去掉可能存在的 BOM。
  static String normalizeForEditor(String text) {
    var value = text;
    if (value.startsWith('\uFEFF')) {
      value = value.substring(1);
    }
    return value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }

  /// 写回磁盘时统一使用 Windows 的 `\r\n`。
  static String normalizeForDisk(String text) {
    final value = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return value.replaceAll('\n', '\r\n');
  }

  /// 解析出可编辑的映射条目，忽略纯注释与空行。
  static List<HostsEntry> parse(String text) {
    final entries = <HostsEntry>[];
    final lines = text.split('\n');
    for (var index = 0; index < lines.length; index++) {
      final trimmed = lines[index].trim();
      if (trimmed.isEmpty) {
        continue;
      }

      var enabled = true;
      var body = trimmed;
      if (body.startsWith('#')) {
        enabled = false;
        body = body.substring(1).trimLeft();
      }
      if (body.isEmpty) {
        continue;
      }

      String? comment;
      final commentIndex = body.indexOf('#');
      if (commentIndex >= 0) {
        comment = body.substring(commentIndex + 1).trim();
        body = body.substring(0, commentIndex);
      }

      final parts = body
          .trim()
          .split(RegExp(r'\s+'))
          .where((part) => part.isNotEmpty)
          .toList();
      if (parts.length < 2 || InternetAddress.tryParse(parts.first) == null) {
        continue;
      }

      entries.add(
        HostsEntry(
          lineIndex: index,
          ip: parts.first,
          hostnames: parts.sublist(1),
          enabled: enabled,
          comment: comment == null || comment.isEmpty ? null : comment,
        ),
      );
    }
    return entries;
  }

  static String setEntryEnabled(String text, HostsEntry entry, bool enabled) {
    final lines = text.split('\n');
    if (entry.lineIndex < 0 ||
        entry.lineIndex >= lines.length ||
        entry.enabled == enabled) {
      return text;
    }

    final raw = lines[entry.lineIndex];
    final indent = RegExp(r'^\s*').firstMatch(raw)?.group(0) ?? '';
    if (enabled) {
      final match = RegExp(r'^\s*#\s?(.*)$').firstMatch(raw);
      lines[entry.lineIndex] = '$indent${match?.group(1) ?? raw.trim()}';
    } else {
      lines[entry.lineIndex] = '$indent# ${raw.trim()}';
    }
    return lines.join('\n');
  }

  static String removeEntry(String text, HostsEntry entry) {
    final lines = text.split('\n');
    if (entry.lineIndex < 0 || entry.lineIndex >= lines.length) {
      return text;
    }
    lines.removeAt(entry.lineIndex);
    return lines.join('\n');
  }

  static String replaceEntry(
    String text,
    HostsEntry entry, {
    required String ip,
    required List<String> hostnames,
    String? comment,
  }) {
    final lines = text.split('\n');
    if (entry.lineIndex < 0 || entry.lineIndex >= lines.length) {
      return text;
    }
    final raw = lines[entry.lineIndex];
    final indent = RegExp(r'^\s*').firstMatch(raw)?.group(0) ?? '';
    lines[entry.lineIndex] = formatEntry(
      ip: ip,
      hostnames: hostnames,
      comment: comment,
      indent: indent,
      enabled: entry.enabled,
    );
    return lines.join('\n');
  }

  static String appendEntry(
    String text, {
    required String ip,
    required List<String> hostnames,
    String? comment,
  }) {
    final line = formatEntry(ip: ip, hostnames: hostnames, comment: comment);
    if (text.isEmpty) {
      return '$line\n';
    }
    final buffer = StringBuffer(text);
    if (!text.endsWith('\n')) {
      buffer.write('\n');
    }
    buffer
      ..write(line)
      ..write('\n');
    return buffer.toString();
  }

  static String formatEntry({
    required String ip,
    required List<String> hostnames,
    String? comment,
    String indent = '',
    bool enabled = true,
  }) {
    final buffer = StringBuffer()
      ..write(indent)
      ..write(enabled ? '' : '# ')
      ..write(ip)
      ..write(' ')
      ..write(hostnames.join(' '));
    final trimmed = comment?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      buffer
        ..write(' # ')
        ..write(trimmed);
    }
    return buffer.toString();
  }
}
