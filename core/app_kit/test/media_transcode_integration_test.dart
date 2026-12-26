import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/components/host_component_service.dart';
import 'package:lgroup_app_kit/services/components/media_action_handlers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 用 `.bat` 替身跑通「探测编码器 → 起进程 → 解析进度 → job 收尾」全链路。
///
/// 只在 Windows 上跑：替身依赖 cmd 的 `if` 语法；真实平台由 P2 的制品接入。
const String _ffmpegStub = r'''
@echo off
if "%2"=="-encoders" (
  echo  V....D libopenh264          OpenH264 H.264
  echo  V....D h264_nvenc           NVIDIA NVENC H.264
  echo  A....D aac                  AAC
  exit /b 0
)
echo out_time_us=500000
echo speed=1.00x
echo progress=continue
echo out_time_us=1000000
echo progress=continue
echo out_time_us=2000000
echo progress=end
exit /b 0
''';

const String _ffprobeStub = r'''
@echo off
echo 2.0
exit /b 0
''';

List<int> _zipBytes(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

final class _FakeJob implements PluginJobHandle {
  final List<Map<String, Object?>> reports = <Map<String, Object?>>[];
  bool completed = false;
  String? failure;
  bool cancelRequested = false;
  void Function()? onCancel;

  @override
  String get id => 'job-1';

  @override
  String get name => 'transcode';

  @override
  bool get isCancelled => cancelRequested;

  @override
  void report({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    reports.add(state);
  }

  @override
  void complete({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    completed = true;
  }

  @override
  void fail(
    String message, {
    String? code,
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
  }) {
    failure = message;
  }
}

void main() {
  final isWindows = Platform.isWindows;
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('dobuilder_transcode_it_');
    AppCatalogRegistry.current = null;
  });

  tearDown(() {
    AppCatalogRegistry.current = null;
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('转码全链路：探测编码器、推进度、job 正常结束', () async {
    final bytes = _zipBytes(<String, String>{
      'bin/ffmpeg.bat': _ffmpegStub,
      'bin/ffprobe.bat': _ffprobeStub,
    });
    final digest = sha256.convert(bytes).toString();
    final definitionJson = <String, dynamic>{
      'id': 'ffmpeg',
      'version': '7.1.0',
      'name': 'FFmpeg',
      'description': 'test component',
      'instructions': 'test',
      'source': 'builtin',
      'launchable': false,
      'surfaces': <String>['component'],
      'artifacts': <Map<String, dynamic>>[
        <String, dynamic>{
          'platform': AppArtifactTargets.windows,
          'arch': AppArtifactTargets.x64,
          'source': 'external',
          'url': 'https://example.test/ffmpeg.zip',
          'sha256': digest,
          'size': bytes.length,
          'format': 'zip',
          'unpackRoot': '',
          'executable': 'bin/ffmpeg.bat',
        },
      ],
    };

    final store = AppCatalogStore(
      dataDirectory: temp,
      loadSnapshot: () async => jsonEncode(<String, dynamic>{
        'revision': 1,
        'apps': <Map<String, dynamic>>[definitionJson],
      }),
    );
    addTearDown(store.dispose);
    AppCatalogRegistry.current = store;
    await store.load();

    final definition = store.definitions.firstWhere(
      (item) => item.id == 'ffmpeg',
    );
    expect(definition.isComponent, isTrue);

    // 装到本机（用固定字节，避免真的联网）。
    final installer = PortableAppInstaller(
      storeRoot: p.join(temp.path, 'apps', 'store'),
      cacheRoot: p.join(temp.path, 'apps', 'cache'),
      fetcher: (_, {onProgress}) async => bytes,
    );
    final installerService = HostComponentService(
      installer: installer,
      platform: store.hostPlatform,
      arch: store.hostArch,
    );
    await installerService.install(definition);
    expect(installerService.status(definition).installed, isTrue);

    final input = File(p.join(temp.path, 'in.mp4'))..writeAsStringSync('x');
    final output = p.join(temp.path, 'out.mp4');
    final jobs = MediaTranscodeJobs();
    final job = _FakeJob();
    final handler = MediaTranscodeStartHandler(jobs: jobs);
    final context = PluginInvocationContext(
      pluginId: 'com.dobuilder.demo',
      dataDirectory: temp,
      permissions: const <String>{'component.media', 'files'},
      reporter: PluginActionReporter(
        action: 'media.transcode.start',
        onStartJob: (String name, {void Function()? onCancel}) {
          job.onCancel = onCancel;
          return job;
        },
      ),
    );

    final result = await handler.invoke(context, <String, Object?>{
      'input': input.path,
      'output': output,
      'videoCodec': 'h264',
      'audioCodec': 'aac',
    });
    expect(result.ok, isTrue, reason: result.message);
    expect(result.state['transcodeJobId'], 'job-1');
    expect(result.state['transcodeTotalMs'], 2000);

    // 等进程收尾（替身很快，给足余量）。
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!job.completed &&
        job.failure == null &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(job.failure, isNull, reason: job.failure);
    expect(job.completed, isTrue);
    expect(jobs.find('job-1')?.done, isTrue);

    final progresses = <int>[
      for (final report in job.reports)
        if (report['progress'] case final int value) value,
    ];
    expect(progresses, isNotEmpty);
    expect(progresses.last, greaterThanOrEqualTo(50));
  }, skip: !isWindows);
}
