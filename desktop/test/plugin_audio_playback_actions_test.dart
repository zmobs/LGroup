import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library_service.dart';
import 'package:lgroup_app_kit/services/plugins/audio_playback_actions.dart';
import 'package:lgroup_app_kit/services/plugins/library_actions.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final class _FakePlaybackEngine implements PluginAudioPlaybackEngine {
  @override
  bool initialized = false;

  @override
  bool playing = false;

  @override
  double volume = 1;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = const Duration(seconds: 120);

  @override
  String? currentFilePath;

  @override
  String playMode = 'loopAll';

  List<PluginAudioTrackSpec> queue = const <PluginAudioTrackSpec>[];

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> playQueue(
    List<PluginAudioTrackSpec> tracks, {
    required int startIndex,
  }) async {
    queue = tracks;
    currentFilePath = tracks[startIndex].filePath;
    playing = true;
    position = Duration.zero;
  }

  @override
  Future<void> toggle() async {
    playing = !playing;
  }

  @override
  Future<void> stop() async {
    playing = false;
    position = Duration.zero;
    currentFilePath = null;
  }

  @override
  Future<void> seek(int positionMs) async {
    position = Duration(milliseconds: positionMs);
  }

  @override
  Future<void> setVolume(double next) async {
    volume = next;
  }

  @override
  Future<void> nextTrack() async {
    if (queue.isEmpty) {
      return;
    }
    var index = queue.indexWhere((track) => track.filePath == currentFilePath);
    if (index < 0 || index + 1 >= queue.length) {
      index = 0;
    } else {
      index += 1;
    }
    currentFilePath = queue[index].filePath;
  }

  @override
  Future<void> previousTrack() async {
    if (queue.isEmpty) {
      return;
    }
    var index = queue.indexWhere((track) => track.filePath == currentFilePath);
    if (index <= 0) {
      index = queue.length - 1;
    } else {
      index -= 1;
    }
    currentFilePath = queue[index].filePath;
  }

  @override
  Future<void> cyclePlayMode() async {
    playMode = switch (playMode) {
      'sequence' => 'loopAll',
      'loopAll' => 'loopOne',
      'loopOne' => 'shuffle',
      _ => 'sequence',
    };
  }

  @override
  void addListener(void Function() listener) {}

  @override
  void removeListener(void Function() listener) {}
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory tempDir;
  late Directory dataDir;
  late _FakePlaybackEngine engine;
  late PluginUiActionRegistry registry;

  const pluginId = 'com.dobuilder.music';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('audio_playback_test_');
    dataDir = Directory(p.join(tempDir.path, 'data'));
    await dataDir.create(recursive: true);
    engine = _FakePlaybackEngine();
    registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        AudioPlaybackPlayHandler(engineFactory: (_) => engine),
        AudioPlaybackStatusHandler(engineFactory: (_) => engine),
        AudioPlaybackToggleHandler(engineFactory: (_) => engine),
        AudioPlaybackStopHandler(engineFactory: (_) => engine),
        AudioPlaybackSeekHandler(engineFactory: (_) => engine),
        AudioPlaybackSetVolumeHandler(engineFactory: (_) => engine),
        AudioPlaybackNextHandler(engineFactory: (_) => engine),
        AudioPlaybackPreviousHandler(engineFactory: (_) => engine),
        AudioPlaybackCyclePlayModeHandler(engineFactory: (_) => engine),
      ],
    );
  });

  tearDown(() async {
    await LibraryService.sharedFor(dataDir).close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  PluginActionDispatcher dispatcher({
    Set<String> permissions = const <String>{'audio.output'},
    PluginTrust trust = PluginTrust.market,
    String publisher = 'com.dobuilder',
    String pluginId = pluginId,
  }) {
    return registry.dispatcherFor(
      pluginId: pluginId,
      dataDirectory: dataDir,
      permissions: permissions,
      principal: PluginPrincipal(
        pluginId: pluginId,
        trust: trust,
        publisherId: publisher,
        capabilities: permissions,
      ),
    );
  }

  Future<File> writeFile(String name, String content) async {
    final file = File(p.join(tempDir.path, 'src', name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file;
  }

  test('播放资料库音频并返回状态 / 切换 / 定位 / 音量', () async {
    final audio = await writeFile('song.mp3', 'audio-bytes');
    final service = LibraryService.sharedFor(dataDir);
    final imported = await service.importPaths(<String>[
      audio.path,
    ], sourceKind: libraryPluginSourceKind(pluginId));
    final id = imported.items.single.id;
    final uri = '$kLibraryUriPrefix$id';

    final play = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{
        'items': <Object?>[uri],
        'startIndex': 0,
      },
    );
    expect(play.ok, isTrue, reason: play.message);
    expect(play.state['playing'], isTrue);
    expect(play.state['currentItemId'], id);
    expect(play.state['currentUri'], uri);
    expect(play.state['queueLength'], 1);
    expect(engine.initialized, isTrue);
    expect(engine.playing, isTrue);

    engine.position = const Duration(seconds: 5);
    final status = await dispatcher().dispatch(
      'audio.playback.status',
      const <String, Object?>{},
    );
    expect(status.ok, isTrue);
    expect(status.state['playing'], isTrue);
    expect(status.state['positionMs'], 5000);
    expect(status.state['currentItemId'], id);

    final toggled = await dispatcher().dispatch(
      'audio.playback.toggle',
      const <String, Object?>{},
    );
    expect(toggled.ok, isTrue, reason: toggled.message);
    expect(toggled.state['playing'], isFalse);

    final sought = await dispatcher().dispatch(
      'audio.playback.seek',
      <String, Object?>{'positionMs': 12000},
    );
    expect(sought.ok, isTrue, reason: sought.message);
    expect(engine.position, const Duration(seconds: 12));

    final volume = await dispatcher().dispatch(
      'audio.playback.set_volume',
      <String, Object?>{'volume': 0.4},
    );
    expect(volume.ok, isTrue, reason: volume.message);
    expect(engine.volume, closeTo(0.4, 0.001));

    final stopped = await dispatcher().dispatch(
      'audio.playback.stop',
      const <String, Object?>{},
    );
    expect(stopped.ok, isTrue, reason: stopped.message);
    expect(stopped.state['playing'], isFalse);
  });

  test('未开始播放时设置音量会初始化播放器并生效', () async {
    expect(engine.initialized, isFalse);
    final volume = await dispatcher().dispatch(
      'audio.playback.set_volume',
      <String, Object?>{'volume': 0.35},
    );
    expect(volume.ok, isTrue, reason: volume.message);
    expect(engine.initialized, isTrue);
    expect(engine.volume, closeTo(0.35, 0.001));
    expect(volume.state['volume'], closeTo(0.35, 0.001));
  });

  test('下一首 / 上一首 / 播放模式与队列归属校验', () async {
    final first = await writeFile('one.mp3', 'one');
    final second = await writeFile('two.mp3', 'two');
    final service = LibraryService.sharedFor(dataDir);
    final imported = await service.importPaths(<String>[
      first.path,
      second.path,
    ], sourceKind: libraryPluginSourceKind(pluginId));
    final uris = <Object?>[
      for (final item in imported.items) '$kLibraryUriPrefix${item.id}',
    ];
    final play = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{'items': uris, 'positionMs': 4000},
    );
    expect(play.ok, isTrue, reason: play.message);
    expect(play.state['playMode'], 'loopAll');
    expect(play.state['positionMs'], 4000);

    final next = await dispatcher().dispatch(
      'audio.playback.next',
      const <String, Object?>{},
    );
    expect(next.ok, isTrue, reason: next.message);
    expect(next.state['currentItemId'], imported.items[1].id);

    final previous = await dispatcher().dispatch(
      'audio.playback.previous',
      const <String, Object?>{},
    );
    expect(previous.ok, isTrue, reason: previous.message);
    expect(previous.state['currentItemId'], imported.items[0].id);

    final mode = await dispatcher().dispatch(
      'audio.playback.cycle_play_mode',
      const <String, Object?>{},
    );
    expect(mode.ok, isTrue, reason: mode.message);
    expect(mode.state['playMode'], 'loopOne');

    final otherOfficial = await dispatcher(pluginId: 'com.dobuilder.other')
        .dispatch('audio.playback.toggle', const <String, Object?>{});
    expect(otherOfficial.ok, isFalse);
    expect(otherOfficial.code, 'forbidden');
  });

  test('拒绝未授权身份 / 权限 / 非法条目与参数', () async {
    final audio = await writeFile('song.mp3', 'audio-bytes');
    final pdf = await writeFile('doc.pdf', 'pdf-bytes');
    final service = LibraryService.sharedFor(dataDir);
    final audioItem = (await service.importPaths(<String>[
      audio.path,
    ], sourceKind: libraryPluginSourceKind(pluginId))).items.single;
    final pdfItem = (await service.importPaths(<String>[
      pdf.path,
    ], sourceKind: libraryPluginSourceKind(pluginId))).items.single;
    final otherFile = await writeFile('other.mp3', 'other-audio');
    final otherItem = (await service.importPaths(<String>[
      otherFile.path,
    ], sourceKind: libraryPluginSourceKind('com.example.other'))).items.single;

    final missingPermission = await dispatcher(permissions: const <String>{})
        .dispatch('audio.playback.status', const <String, Object?>{});
    expect(missingPermission.ok, isFalse);
    expect(missingPermission.code, 'permission_missing');

    final localTrust = await dispatcher(trust: PluginTrust.local)
        .dispatch('audio.playback.status', const <String, Object?>{});
    expect(localTrust.ok, isFalse);
    expect(localTrust.code, 'trust_too_low');

    final thirdParty = await dispatcher(
      pluginId: 'com.example.music',
      publisher: 'com.example',
    ).dispatch('audio.playback.status', const <String, Object?>{});
    expect(thirdParty.ok, isFalse);
    expect(thirdParty.code, 'forbidden');

    final emptyItems = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{'items': <Object?>[]},
    );
    expect(emptyItems.ok, isFalse);
    expect(emptyItems.code, 'bad_params');

    final notAudio = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{
        'items': <Object?>['$kLibraryUriPrefix${pdfItem.id}'],
      },
    );
    expect(notAudio.ok, isFalse);
    expect(notAudio.code, 'bad_params');

    final otherPluginItem = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{
        'items': <Object?>['$kLibraryUriPrefix${otherItem.id}'],
      },
    );
    expect(otherPluginItem.ok, isFalse);
    expect(otherPluginItem.code, 'not_found');

    final badStart = await dispatcher().dispatch(
      'audio.playback.play',
      <String, Object?>{
        'items': <Object?>['$kLibraryUriPrefix${audioItem.id}'],
        'startIndex': 3,
      },
    );
    expect(badStart.ok, isFalse);
    expect(badStart.code, 'bad_params');

    final badSeek = await dispatcher().dispatch(
      'audio.playback.seek',
      <String, Object?>{'positionMs': -1},
    );
    expect(badSeek.ok, isFalse);
    expect(badSeek.code, 'bad_params');

    final badVolume = await dispatcher().dispatch(
      'audio.playback.set_volume',
      <String, Object?>{'volume': 1.5},
    );
    expect(badVolume.ok, isFalse);
    expect(badVolume.code, 'bad_params');
  });
}
