import 'dart:convert';
import 'dart:io';

import 'package:fast_gbk/fast_gbk.dart';

import '../core/app_logger.dart';
import '../models/music_track.dart';

/// 一句歌词：出现时间与文本内容。
class LyricLine {
  const LyricLine(this.timestamp, this.text);

  final Duration timestamp;
  final String text;
}

/// 匹配 LRC 时间标签，如 [01:23] / [01:23.45] / [01:23.456]。
final RegExp _timestampTag = RegExp(
  r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]',
);

/// 解析 LRC 歌词文本。
///
/// 支持一行多个时间标签（拆成多条）、`[offset:±毫秒]` 全局偏移；
/// `[ti:]` 等元数据标签直接跳过。空文本行（含「纯音乐」标记前的空行）保留，
/// 便于歌词视图对齐时间轴。返回按时间升序的不可变列表；解析不出任何
/// 有效行时返回空列表。
List<LyricLine> parseLrc(String content) {
  final lines = <LyricLine>[];
  var offsetMs = 0;
  for (final rawLine in const LineSplitter().convert(content)) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    final tags = _timestampTag.allMatches(line);
    if (tags.isEmpty) {
      // 元数据标签（[ti:xxx] 等）与普通文本行都落在这里，跳过。
      final offsetMatch = RegExp(
        r'^\[offset:\s*([+-]?\d+)\s*\]$',
        caseSensitive: false,
      ).firstMatch(line);
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1)!) ?? 0;
      }
      continue;
    }
    final text = line.substring(tags.last.end).trim();
    for (final tag in tags) {
      final minutes = int.parse(tag.group(1)!);
      final seconds = int.parse(tag.group(2)!);
      final fraction = tag.group(3) ?? '0';
      // 两位小数是百分秒，三位是毫秒。
      final ms = fraction.length <= 2
          ? int.parse(fraction.padRight(2, '0')) * 10
          : int.parse(fraction.padRight(3, '0').substring(0, 3));
      final timestamp = Duration(
        milliseconds: minutes * 60000 + seconds * 1000 + ms + offsetMs,
      );
      lines.add(
        LyricLine(timestamp < Duration.zero ? Duration.zero : timestamp, text),
      );
    }
  }
  lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
  return List.unmodifiable(lines);
}

/// 按播放位置查找当前应显示的歌词行索引。
///
/// 返回最后一个时间戳不晚于 [position] 的行；位置在第一句之前时返回 -1。
int currentLyricIndex(List<LyricLine> lines, Duration position) {
  var low = 0;
  var high = lines.length - 1;
  var result = -1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (lines[mid].timestamp.compareTo(position) <= 0) {
      result = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return result;
}

/// 读取音频同目录下的同名 `.lrc` 歌词文件并解析。
///
/// `song.flac` 对应 `song.lrc`，文件名匹配不区分大小写。中文 Windows 下
/// 的 lrc 常见 ANSI（GBK）编码：先按 UTF-8 解码，出现替换字符时回退 GBK。
/// 找不到文件或解析失败时返回 null。
Future<List<LyricLine>?> loadLyricsForTrack(MusicTrack track) async {
  try {
    final audioFile = File(track.filePath);
    if (!await audioFile.exists()) {
      return null;
    }
    final stem = fileNameStem(audioFile.path).toLowerCase();
    final directory = audioFile.parent;
    File? lyricsFile;
    await for (final entity in directory.list()) {
      if (entity is! File) {
        continue;
      }
      if (fileNameStem(entity.path).toLowerCase() == stem &&
          entity.path.toLowerCase().endsWith('.lrc')) {
        lyricsFile = entity;
        break;
      }
    }
    if (lyricsFile == null) {
      return null;
    }
    final bytes = await lyricsFile.readAsBytes();
    var content = utf8.decode(bytes, allowMalformed: true);
    if (content.contains('\uFFFD')) {
      try {
        content = gbk.decode(bytes);
      } catch (_) {
        // GBK 解码失败时保留 UTF-8 结果。
      }
    }
    final parsed = parseLrc(content);
    if (parsed.isEmpty) {
      return null;
    }
    return parsed;
  } catch (error, stackTrace) {
    AppLogger.instance.warn(
      'Music',
      '加载歌词失败: ${track.filePath}',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  }
}

/// 去掉扩展名的文件名（不含最后一个点之后的部分）。
String fileNameStem(String path) {
  final name = path.replaceAll('\\', '/').split('/').last;
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}
