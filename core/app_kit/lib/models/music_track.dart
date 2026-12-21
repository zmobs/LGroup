import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 曲库中的一首曲目。
///
/// 曲库支持两种来源：`import`（文件已拷贝进 music_data）和 `link`
/// （只记录原位置路径，文件留在原处），当前用路径是否位于 music_data 判断。
class MusicTrack {
  const MusicTrack({
    required this.id,
    required this.filePath,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.fileSize,
    required this.addedAt,
    this.fingerprint = '',
  });

  final String id;
  final String filePath;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final int fileSize;
  final int addedAt;

  /// 内容指纹（文件大小 + 首尾内容哈希），与路径无关，用于「同一首歌」判定。
  /// 空字符串表示尚未计算。
  final String fingerprint;

  String get artistOrUnknown => artist.isEmpty ? '未知歌手' : artist;

  String get albumOrUnknown => album.isEmpty ? '未知专辑' : album;

  String get fileName => p.basename(filePath);

  /// 用规范化路径的 SHA-1 做主键，同一文件不会重复入库。
  /// Windows 路径大小写不敏感，归一化时统一转小写。
  static String idForPath(String path) {
    final normalized = p.normalize(path);
    final key = Platform.isWindows ? normalized.toLowerCase() : normalized;
    return sha1.convert(utf8.encode(key)).toString();
  }

  MusicTrack withFingerprint(String fingerprint) => MusicTrack(
    id: id,
    filePath: filePath,
    title: title,
    artist: artist,
    album: album,
    durationMs: durationMs,
    fileSize: fileSize,
    addedAt: addedAt,
    fingerprint: fingerprint,
  );

  Map<String, Object?> toMap() => {
    'id': id,
    'file_path': filePath,
    'title': title,
    'artist': artist,
    'album': album,
    'duration_ms': durationMs,
    'file_size': fileSize,
    'added_at': addedAt,
    'fingerprint': fingerprint,
  };

  static MusicTrack fromMap(Map<String, Object?> map) => MusicTrack(
    id: map['id'] as String,
    filePath: map['file_path'] as String,
    title: map['title'] as String? ?? '',
    artist: map['artist'] as String? ?? '',
    album: map['album'] as String? ?? '',
    durationMs: (map['duration_ms'] as num?)?.toInt() ?? 0,
    fileSize: (map['file_size'] as num?)?.toInt() ?? 0,
    addedAt: (map['added_at'] as num?)?.toInt() ?? 0,
    fingerprint: map['fingerprint'] as String? ?? '',
  );
}
