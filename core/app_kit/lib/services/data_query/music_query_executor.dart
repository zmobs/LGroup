import '../../core/app_logger.dart';
import '../../data/music_database.dart';
import '../../models/music_playlist.dart';
import '../../models/music_track.dart';
import 'data_query_executor.dart';

/// 一次 list 最多返回的曲目 / 歌单条数。
const int kMusicQueryMaxEntries = 50;

/// 默认返回条数。
const int kMusicQueryDefaultEntries = 20;

/// get 时歌单内最多带出的曲目条数。
const int kMusicQueryMaxPlaylistTracks = 50;

final RegExp _trackIdPattern = RegExp(r'^[0-9a-f]{40}$');
final RegExp _playlistIdPattern = RegExp(r'^pl_[A-Za-z0-9_]+$');

/// 主终端侧「音乐」只读执行器。
///
/// 直接读纯 Dart 的 [MusicDatabase]（不经过带扫描/写操作的
/// MusicLibraryService），只做元数据投影：结果里没有 file_path、没有指纹，
/// 也不带任何本地绝对路径。授权由注入的 [authorize] 按 worker 注入的可信
/// requesterTerminalId 决定，与日记执行器同构。
class MusicQueryExecutor implements DataQueryExecutor {
  MusicQueryExecutor({
    required this.database,
    required this.authorize,
    this.maxEntries = kMusicQueryMaxEntries,
  });

  @override
  String get domain => 'music';

  @override
  Set<String> get ops => const <String>{'list', 'get'};

  final MusicDatabase database;

  /// 按发起方 terminalId 决定是否允许读曲库；由组合根接到配对名额授权器。
  final Future<bool> Function(String requesterTerminalId) authorize;

  final int maxEntries;

  @override
  Future<Map<String, Object?>> query({
    required String op,
    required String requesterTerminalId,
    Map<String, dynamic> args = const <String, dynamic>{},
  }) async {
    if (!await authorize(requesterTerminalId)) {
      return _audit(
        op,
        requesterTerminalId,
        _failure(DataQueryErrorCodes.denied),
      );
    }
    try {
      final result = switch (op) {
        'list' => await _list(args),
        'get' => await _get(args),
        _ => _failure(DataQueryErrorCodes.invalidOp),
      };
      return _audit(op, requesterTerminalId, result);
    } catch (_) {
      // 不回显异常文本：里面可能带本地路径或曲目元数据。
      return _audit(
        op,
        requesterTerminalId,
        _failure(DataQueryErrorCodes.unavailable),
      );
    }
  }

  Future<Map<String, Object?>> _list(Map<String, dynamic> args) async {
    final limit = _readLimit(args);
    final kind = args['kind'] ?? 'tracks';
    if (kind != 'tracks' && kind != 'playlists') {
      return _failure(DataQueryErrorCodes.invalidOp);
    }
    if (kind == 'playlists') {
      final playlists = await database.allPlaylists();
      final take = limit < playlists.length ? limit : playlists.length;
      final entries = <Map<String, Object?>>[
        for (final playlist in playlists.take(take)) _projectPlaylist(playlist),
      ];
      return <String, Object?>{
        'ok': true,
        'kind': 'playlists',
        'entries': entries,
        'count': entries.length,
        'truncated': take < playlists.length,
      };
    }
    final tracks = await database.allTracks();
    final take = limit < tracks.length ? limit : tracks.length;
    final entries = <Map<String, Object?>>[
      for (final track in tracks.take(take)) _projectTrack(track),
    ];
    return <String, Object?>{
      'ok': true,
      'kind': 'tracks',
      'entries': entries,
      'count': entries.length,
      'truncated': take < tracks.length,
    };
  }

  Future<Map<String, Object?>> _get(Map<String, dynamic> args) async {
    final id = args['id'];
    if (id is! String) {
      return _failure(DataQueryErrorCodes.notFound);
    }
    // 曲目 id 是 40 位 sha1 hex，歌单 id 以 pl_ 开头；先按格式区分，
    // 既挡住路径穿越，也避免把歌单 id 当曲目查（反之亦然）。
    if (_trackIdPattern.hasMatch(id)) {
      final track = await database.trackById(id);
      if (track == null) {
        return _failure(DataQueryErrorCodes.notFound);
      }
      return <String, Object?>{
        'ok': true,
        'kind': 'track',
        ..._projectTrack(track),
      };
    }
    if (_playlistIdPattern.hasMatch(id)) {
      final playlist = await database.playlistById(id);
      if (playlist == null) {
        return _failure(DataQueryErrorCodes.notFound);
      }
      final tracks = await database.playlistTracks(id);
      final take = tracks.length > kMusicQueryMaxPlaylistTracks
          ? kMusicQueryMaxPlaylistTracks
          : tracks.length;
      return <String, Object?>{
        'ok': true,
        'kind': 'playlist',
        ..._projectPlaylist(playlist),
        'tracks': [for (final track in tracks.take(take)) _projectTrack(track)],
        'truncated': take < tracks.length,
      };
    }
    return _failure(DataQueryErrorCodes.notFound);
  }

  int _readLimit(Map<String, dynamic> args) {
    final raw = args['limit'];
    final value = raw is num ? raw.round() : kMusicQueryDefaultEntries;
    if (value < 1) {
      return 1;
    }
    return value > maxEntries ? maxEntries : value;
  }

  /// 只投影公开元数据：不含 file_path（本地绝对路径）、不含指纹。
  static Map<String, Object?> _projectTrack(MusicTrack track) =>
      <String, Object?>{
        'id': track.id,
        'title': track.title,
        'artist': track.artist,
        'album': track.album,
        'durationMs': track.durationMs,
        'addedAt': track.addedAt,
      };

  static Map<String, Object?> _projectPlaylist(MusicPlaylist playlist) =>
      <String, Object?>{
        'id': playlist.id,
        'name': playlist.name,
        'trackCount': playlist.trackCount,
        'createdAt': playlist.createdAt,
      };

  Map<String, Object?> _failure(String code) => <String, Object?>{
    'ok': false,
    'code': code,
  };

  /// 审计只记操作、发起方、结果码与条数，不记曲名或本地路径。
  Map<String, Object?> _audit(
    String op,
    String requesterTerminalId,
    Map<String, Object?> result,
  ) {
    AppLogger.instance.info(
      'MusicQuery',
      'op=$op requester=$requesterTerminalId '
          'result=${result['code'] ?? 'ok'} count=${result['count'] ?? '-'}',
    );
    return result;
  }
}
