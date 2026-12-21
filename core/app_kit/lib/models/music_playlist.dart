import 'dart:math';

/// 音乐分组（歌单）。
///
/// 一个分组是有序的曲目集合，同一首曲目可以同时属于多个分组。
/// 分组本身只保存曲目的 id，曲目元数据仍然只在 tracks 表里维护。
class MusicPlaylist {
  const MusicPlaylist({
    required this.id,
    required this.name,
    required this.createdAt,
    this.trackCount = 0,
  });

  final String id;
  final String name;
  final int createdAt;

  /// 从 playlists 与 playlist_items 联表查询得到的曲目数量。
  final int trackCount;

  /// 分组 id 不需要全局唯一语义，只要在本机库里不碰撞即可。
  static String newId() {
    final random = Random();
    return 'pl_${DateTime.now().microsecondsSinceEpoch}_'
        '${random.nextInt(0x7fffffff).toRadixString(16)}';
  }

  Map<String, Object?> toMap() => {
    'id': id,
    'name': name,
    'created_at': createdAt,
  };

  static MusicPlaylist fromMap(Map<String, Object?> map) => MusicPlaylist(
    id: map['id'] as String,
    name: map['name'] as String? ?? '',
    createdAt: (map['created_at'] as num?)?.toInt() ?? 0,
    trackCount: (map['track_count'] as num?)?.toInt() ?? 0,
  );
}
