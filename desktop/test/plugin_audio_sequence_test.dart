import 'dart:io';

import 'package:dobuilder_app_kit/models/task_record.dart';
import 'package:dobuilder_app_kit/modules/task/records/task_center_service.dart';
import 'package:dobuilder_app_kit/services/plugins/audio_sequence_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/audio_sequence_service.dart';
import 'package:dobuilder_app_kit/services/plugins/audio_synth.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeSynth implements SynthAudioPort {
  final List<int> notes = <int>[];
  bool started = false;
  bool stopped = false;

  @override
  Future<bool> start({double? volume, String? instrument}) async {
    started = true;
    return true;
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  @override
  Future<void> noteOn({required int vk, int scan = 0, double? volume}) async {
    notes.add(vk);
  }

  @override
  Future<void> noteOff({required int vk}) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setInstrument(String instrument) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('音频序列播放完成后写任务中心成功记录', () async {
    final temp = await Directory.systemTemp.createTemp('dobuilder_seq_');
    final tasks = TaskCenterService(storageDirectory: temp);
    final audio = _FakeSynth();
    try {
      final handle = await AudioSequenceService.instance.start(
        pluginId: 'com.dobuilder.demo',
        request: const AudioSequenceRequest(
          label: '测试序列',
          notes: <AudioSequenceNote>[AudioSequenceNote(vk: 65, beats: 0.05)],
          bpm: 600,
        ),
        audio: audio,
        taskCenter: tasks,
        tick: const Duration(milliseconds: 5),
      );
      expect(handle, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(audio.notes, <int>[65]);
      expect(audio.stopped, isTrue);
      final record = tasks.records.firstWhere((item) => item.label == '测试序列');
      expect(record.status.isFinished, isTrue);
      expect(record.status.isSucceeded, isTrue);
      expect(record.source, TaskRecordSource.plugin);
      await tasks.idle;
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test('audio.sequence.stop 取消播放并写取消记录', () async {
    final temp = await Directory.systemTemp.createTemp('dobuilder_seq_stop_');
    final tasks = TaskCenterService(storageDirectory: temp);
    final audio = _FakeSynth();
    final registry = PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        AudioSequencePlayHandler(
          audioPort: audio,
          taskCenter: tasks,
          tick: const Duration(milliseconds: 5),
        ),
        AudioSequenceStopHandler(),
        AudioSequenceStatusHandler(),
      ],
    );
    final dispatcher = registry.dispatcherFor(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: temp,
      permissions: const <String>{'audio.output'},
    );
    try {
      final started = await dispatcher.dispatch('audio.sequence.play', {
        'label': '可取消序列',
        'bpm': 120,
        'notes': <Object?>[
          <String, Object?>{'vk': 65, 'beats': 4},
          <String, Object?>{'vk': 66, 'beats': 4},
        ],
      });
      expect(started.ok, isTrue, reason: started.message);
      final runId = started.state['runId'] as String;

      final status = await dispatcher.dispatch(
        'audio.sequence.status',
        const <String, Object?>{},
      );
      expect((status.state['count'] as int), 1);

      final stopped = await dispatcher.dispatch(
        'audio.sequence.stop',
        <String, Object?>{'runId': runId},
      );
      expect(stopped.ok, isTrue, reason: stopped.message);
      await tasks.idle;

      final record = tasks.records.firstWhere((item) => item.label == '可取消序列');
      expect(record.status, TaskStatus.cancelled);
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
