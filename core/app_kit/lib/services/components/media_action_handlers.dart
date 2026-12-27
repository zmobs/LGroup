import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';

import '../apps/app_catalog_store.dart';
import '../plugins/plugin_action.dart';
import '../plugins/plugin_capability_providers.dart';
import 'host_component_service.dart';
import 'media_process.dart';
import 'media_provider_service.dart';

/// ffmpeg 组件的稳定 id（与应用目录里的定义 id 一致）。
const String kFfmpegComponentId = 'ffmpeg';

const String _mediaPermission = 'component.media';
const String _filesPermission = 'files';

/// 转码任务是页面级 job：页面关闭或 `ui.cancel` 时由宿主结束子进程。
final class MediaTranscodeJob {
  MediaTranscodeJob({
    required this.id,
    required this.pluginId,
    required this.input,
    required this.output,
    required this.totalDurationMs,
    this.videoEncoder = '',
    this.audioEncoder = '',
  });

  final String id;
  final String pluginId;
  final String input;
  final String output;
  final int totalDurationMs;

  /// 探测后实际选中的编码器名；只重封装时为空。
  final String videoEncoder;
  final String audioEncoder;

  final MediaProgress progress = MediaProgress();
  Process? process;
  bool done = false;
  bool cancelled = false;
  String? error;

  Map<String, Object?> toState() {
    return <String, Object?>{
      'found': true,
      'jobId': id,
      'input': input,
      'output': output,
      'cancelled': cancelled,
      if (videoEncoder.isNotEmpty) 'videoEncoder': videoEncoder,
      if (audioEncoder.isNotEmpty) 'audioEncoder': audioEncoder,
      if (error != null) 'error': error,
      ...progress.toState(totalDurationMs: totalDurationMs, done: done),
    };
  }
}

/// 运行中的转码任务表：`media.transcode.status/cancel` 按 job id 查这里。
final class MediaTranscodeJobs {
  MediaTranscodeJobs();

  final Map<String, MediaTranscodeJob> _jobs = <String, MediaTranscodeJob>{};

  /// 保留最近结束的任务数，避免页面轮询已经结束的任务时直接查不到。
  static const int _finishedKeep = 8;

  MediaTranscodeJob add(MediaTranscodeJob job) {
    _jobs[job.id] = job;
    _trim();
    return job;
  }

  MediaTranscodeJob? find(String id) => _jobs[id];

  /// 取消一个任务；返回是否真的发出了取消信号。
  bool cancel(String id) {
    final job = _jobs[id];
    if (job == null || job.done) {
      return false;
    }
    job.cancelled = true;
    final process = job.process;
    if (process != null) {
      process.kill();
    }
    return true;
  }

  /// 页面关闭时取消该插件的全部任务。
  int cancelForPlugin(String pluginId) {
    var count = 0;
    for (final job in _jobs.values.toList(growable: false)) {
      if (job.pluginId == pluginId && !job.done) {
        if (cancel(job.id)) {
          count++;
        }
      }
    }
    return count;
  }

  void _trim() {
    final finished = <String>[
      for (final entry in _jobs.entries)
        if (entry.value.done) entry.key,
    ];
    while (finished.length > _finishedKeep) {
      _jobs.remove(finished.removeAt(0));
    }
  }
}

/// 宿主侧的组件/可执行文件解析：只从应用目录里取签名定义。
final class MediaComponentLocator {
  const MediaComponentLocator();

  AppCatalogStore? get _store => AppCatalogRegistry.current;

  AppDefinition? definition() {
    final store = _store;
    if (store == null) {
      return null;
    }
    for (final definition in store.definitions) {
      if (definition.id == kFfmpegComponentId && definition.isComponent) {
        return definition;
      }
    }
    return null;
  }

  HostComponentService? service() {
    final store = _store;
    if (store == null) {
      return null;
    }
    return HostComponentService(
      installer: store.portableInstaller,
      platform: store.hostPlatform,
      arch: store.hostArch,
    );
  }

  HostComponentStatus? status() {
    final definition = this.definition();
    final service = this.service();
    if (definition == null || service == null) {
      return null;
    }
    return service.status(definition);
  }

  /// ffmpeg 入口；未安装时为 null。
  File? ffmpeg() => status()?.executable;

  /// ffprobe 与 ffmpeg 同目录：`ffmpeg.exe` → `ffprobe.exe`。
  File? ffprobe() {
    final ffmpegFile = ffmpeg();
    if (ffmpegFile == null) {
      return null;
    }
    final name = ffmpegFile.uri.pathSegments.last;
    final probeName = name.contains('ffmpeg')
        ? name.replaceFirst('ffmpeg', 'ffprobe')
        : 'ffprobe${Platform.isWindows ? '.exe' : ''}';
    final probe = File(
      '${ffmpegFile.parent.path}${Platform.pathSeparator}$probeName',
    );
    return probe.existsSync() ? probe : null;
  }
}

typedef MediaProviderInvoker = Future<PluginActionResult> Function(
  PluginCapabilityProvider provider,
  String actionId,
  Map<String, Object?> params,
);

/// 选中的不是内置组件提供者时执行插件提供者；返回 null 表示继续走内置实现。
Future<PluginActionResult?> _routeToPluginProvider({
  required String actionId,
  required PluginInvocationContext context,
  required Map<String, Object?> params,
  required MediaProviderChooser? chooser,
  required List<PluginCapabilityProvider> Function(String, String)?
  providerSource,
  required MediaProviderInvoker? providerInvoker,
}) async {
  final pick = await pickMediaProvider(
    actionId: actionId,
    context: context,
    chooser: chooser,
    providerSource: providerSource,
  );
  final failure = pick.failure;
  if (failure != null) {
    return failure;
  }
  if (pick.cancelled) {
    return const PluginActionResult(
      state: <String, Object?>{'cancelled': true, 'done': true},
    );
  }
  final provider = pick.provider;
  if (provider == null) {
    return null;
  }
  return invokeMediaProvider(
    provider: provider,
    actionId: actionId,
    params: params,
    context: context,
    invoker: providerInvoker,
  );
}

List<PluginCapabilityProvider> _mediaProviders(
  String actionId,
  String callerPluginId,
  List<PluginCapabilityProvider> Function(String, String)? providerSource,
) {
  return providerSource?.call(actionId, callerPluginId) ??
      kMediaProviderRegistry.providersFor(
        actionId,
        excludePluginId: callerPluginId,
      );
}

PluginActionResult _componentMissing() {
  return const PluginActionResult.failure(
    'ffmpeg 组件尚未安装：请先在「应用 → 可选组件」安装',
    code: 'component_missing',
  );
}

PluginActionResult _permissionDenied() {
  return const PluginActionResult.failure(
    '插件没有声明 component.media 权限',
    code: 'permission_denied',
  );
}

/// `media.ffmpeg.status`
final class MediaFfmpegStatusHandler implements PluginActionHandler {
  MediaFfmpegStatusHandler({
    this.locator = const MediaComponentLocator(),
    this.chooser,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaComponentLocator locator;
  final MediaProviderChooser? chooser;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  @override
  String get id => 'media.ffmpeg.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission)) {
      return _permissionDenied();
    }
    final routed = await _routeToPluginProvider(
      actionId: id,
      context: context,
      params: params,
      chooser: chooser,
      providerSource: providerSource,
      providerInvoker: providerInvoker,
    );
    if (routed != null) {
      return routed;
    }
    final status = locator.status();
    if (status == null) {
      return const PluginActionResult.failure(
        '应用目录未就绪，暂时无法查询组件状态',
        code: 'component_unavailable',
      );
    }
    return PluginActionResult(
      state: <String, Object?>{
        'componentId': status.id,
        'componentVersion': status.version,
        'installed': status.installed,
        'supported': status.supported,
        'sizeBytes': status.sizeBytes,
        'executable': status.executable?.uri.pathSegments.last ?? '',
        'message': status.statusLabel,
      },
    );
  }
}

/// `media.ffmpeg.install`
final class MediaFfmpegInstallHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  MediaFfmpegInstallHandler({
    this.locator = const MediaComponentLocator(),
    this.chooser,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaComponentLocator locator;
  final MediaProviderChooser? chooser;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  @override
  String get id => 'media.ffmpeg.install';

  @override
  Duration get timeout => const Duration(seconds: 600);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission)) {
      return _permissionDenied();
    }
    final routed = await _routeToPluginProvider(
      actionId: id,
      context: context,
      params: params,
      chooser: chooser,
      providerSource: providerSource,
      providerInvoker: providerInvoker,
    );
    if (routed != null) {
      return routed;
    }
    final definition = locator.definition();
    final service = locator.service();
    if (definition == null || service == null) {
      return const PluginActionResult.failure(
        '应用目录里没有 ffmpeg 组件定义',
        code: 'component_unavailable',
      );
    }
    try {
      final state = await service.install(
        definition,
        onProgress: (phase, done, total) {
          final percent = total <= 0 ? -1 : (done * 100 / total).round();
          context.report(
            state: <String, Object?>{
              'installPhase': phase,
              'installProgress': percent,
            },
          );
        },
      );
      return PluginActionResult(
        state: <String, Object?>{
          'installed': true,
          'componentVersion': state.version,
          'installDir': state.installDir,
          'installProgress': 100,
        },
      );
    } on Object catch (error) {
      return PluginActionResult.failure(
        '安装 ffmpeg 失败：$error',
        code: 'install_failed',
      );
    }
  }
}

/// `media.probe`
final class MediaProbeHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  MediaProbeHandler({
    this.locator = const MediaComponentLocator(),
    this.starter = startMediaProcess,
    this.chooser,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaComponentLocator locator;
  final MediaProcessStarter starter;
  final MediaProviderChooser? chooser;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  @override
  String get id => 'media.probe';

  @override
  Duration get timeout => const Duration(seconds: 60);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission) ||
        !context.hasPermission(_filesPermission)) {
      return _permissionDenied();
    }
    final raw = params['input'];
    if (raw is! String || raw.trim().isEmpty) {
      return const PluginActionResult.failure(
        'input 必须是绝对路径',
        code: 'invalid_input',
      );
    }
    final input = File(raw.trim());
    if (!input.isAbsolute || !input.existsSync()) {
      return const PluginActionResult.failure(
        '输入文件不存在或不是绝对路径',
        code: 'invalid_input',
      );
    }
    final routed = await _routeToPluginProvider(
      actionId: id,
      context: context,
      params: <String, Object?>{'input': input.path},
      chooser: chooser,
      providerSource: providerSource,
      providerInvoker: providerInvoker,
    );
    if (routed != null) {
      return routed;
    }
    final probe = locator.ffprobe();
    if (probe == null) {
      return _componentMissing();
    }
    try {
      final process = await starter(probe.path, <String>[
        '-hide_banner',
        '-v',
        'error',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        input.path,
      ]);
      final stdout = await process.stdout
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 30));
      final stderr = await process.stderr.transform(utf8.decoder).join();
      final code = await process.exitCode;
      if (code != 0) {
        return PluginActionResult.failure(
          'ffprobe 读取失败：${stderr.trim()}',
          code: 'probe_failed',
        );
      }
      final decoded = jsonDecode(stdout);
      if (decoded is! Map) {
        return const PluginActionResult.failure(
          'ffprobe 返回格式不正确',
          code: 'probe_failed',
        );
      }
      final format = decoded['format'];
      final durationSec = format is Map
          ? double.tryParse('${format['duration'] ?? ''}')
          : null;
      return PluginActionResult(
        state: <String, Object?>{
          'format': format is Map ? Map<String, Object?>.from(format) : null,
          'streams': decoded['streams'] is List
              ? <Object?>[
                  for (final stream in decoded['streams'] as List)
                    if (stream is Map) Map<String, Object?>.from(stream),
                ]
              : const <Object?>[],
          'durationSec': durationSec ?? 0,
        },
      );
    } on Object catch (error) {
      return PluginActionResult.failure(
        'ffprobe 执行失败：$error',
        code: 'probe_failed',
      );
    }
  }
}

/// `media.transcode.start`
final class MediaTranscodeStartHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  MediaTranscodeStartHandler({
    this.locator = const MediaComponentLocator(),
    this.jobs,
    this.starter = startMediaProcess,
    this.chooser,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaComponentLocator locator;
  final MediaTranscodeJobs? jobs;
  final MediaProcessStarter starter;
  final MediaProviderChooser? chooser;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  MediaTranscodeJobs get _jobs => jobs ?? MediaTranscodeJobsRegistry.instance;

  @override
  String get id => 'media.transcode.start';

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission) ||
        !context.hasPermission(_filesPermission)) {
      return _permissionDenied();
    }
    final MediaTranscodeRequest request;
    try {
      request = MediaTranscodeRequest.fromParams(params);
    } on MediaArgumentException catch (error) {
      return PluginActionResult.failure(error.message, code: error.code);
    }

    final input = File(request.input);
    if (!input.existsSync()) {
      return const PluginActionResult.failure('输入文件不存在', code: 'invalid_input');
    }
    final output = File(request.output);
    if (!output.parent.existsSync()) {
      return const PluginActionResult.failure(
        '输出目录不存在',
        code: 'invalid_output',
      );
    }

    final pick = await pickMediaProvider(
      actionId: id,
      context: context,
      chooser: chooser,
      providerSource: providerSource,
    );
    final pickFailure = pick.failure;
    if (pickFailure != null) {
      return pickFailure;
    }
    if (pick.cancelled) {
      return const PluginActionResult(
        state: <String, Object?>{'cancelled': true, 'done': true},
      );
    }
    final selectedProvider = pick.provider;
    if (selectedProvider != null) {
      final result = await invokeMediaProvider(
        provider: selectedProvider,
        actionId: id,
        params: request.toParams(),
        context: context,
        invoker: providerInvoker,
      );
      if (result.ok) {
        final rawJobId = result.state['transcodeJobId'];
        if (rawJobId is String && rawJobId.trim().isNotEmpty) {
          // 提供者自己持有 job；记下它，后续 status/cancel 回到同一提供者。
          MediaTranscodeProviderBindings.bind(
            rawJobId.trim(),
            selectedProvider.pluginId,
          );
        }
      }
      return result;
    }

    final ffmpeg = locator.ffmpeg();
    if (ffmpeg == null) {
      return _componentMissing();
    }

    // 先探测这个构建里实际有哪些编码器，再决定用哪个；探测失败时按链条首选尽力尝试。
    final encoders = request.copy ? null : await _encoders(ffmpeg);
    String videoEncoder = '';
    String audioEncoder = '';
    if (!request.copy) {
      final videoAlias = request.resolvedVideoAlias;
      if (videoAlias != 'none' && videoAlias != 'copy') {
        final chain = MediaTranscodeRequest.videoEncoderChains[videoAlias]!;
        final picked = encoders?.pick(chain);
        if (picked == null && encoders != null) {
          return PluginActionResult.failure(
            '当前 ffmpeg 构建不含可用的 $videoAlias 编码器',
            code: 'encoder_unavailable',
          );
        }
        videoEncoder = picked ?? chain.first;
      }
      final audioAlias = request.resolvedAudioAlias;
      if (audioAlias != 'none' && audioAlias != 'copy') {
        final chain = MediaTranscodeRequest.audioEncoderChains[audioAlias]!;
        final picked = encoders?.pick(chain);
        if (picked == null && encoders != null) {
          return PluginActionResult.failure(
            '当前 ffmpeg 构建不含可用的 $audioAlias 音频编码器',
            code: 'encoder_unavailable',
          );
        }
        audioEncoder = picked ?? chain.first;
      }
    }

    final job = context.startJob(
      'transcode',
      onCancel: () => _jobs.cancelForPlugin(context.pluginId),
    );
    if (job == null) {
      return const PluginActionResult.failure(
        '当前页面不支持后台任务，转码需要插件页在前台执行',
        code: 'job_unavailable',
      );
    }

    final totalDurationMs = await _probeDurationMs(request.input);

    final MediaTranscodeJob record = _jobs.add(
      MediaTranscodeJob(
        id: job.id,
        pluginId: context.pluginId,
        input: request.input,
        output: request.output,
        totalDurationMs: totalDurationMs,
        videoEncoder: videoEncoder,
        audioEncoder: audioEncoder,
      ),
    );
    if (record.cancelled) {
      job.complete(state: <String, Object?>{'transcodeJobId': job.id});
      return PluginActionResult(
        state: <String, Object?>{'transcodeJobId': job.id},
      );
    }

    try {
      final process = await starter(
        ffmpeg.path,
        request.buildArguments(
          videoEncoder: videoEncoder.isEmpty ? null : videoEncoder,
          audioEncoder: audioEncoder.isEmpty ? null : audioEncoder,
        ),
      );
      record.process = process;
      unawaited(_pump(job, record, process));
    } on Object catch (error) {
      record.done = true;
      record.error = '$error';
      job.fail('启动 ffmpeg 失败：$error', code: 'start_failed');
      return PluginActionResult.failure(
        '启动 ffmpeg 失败：$error',
        code: 'start_failed',
      );
    }

    return PluginActionResult(
      state: <String, Object?>{
        'transcodeJobId': job.id,
        'transcodeProgress': 0,
        'transcodeTotalMs': totalDurationMs,
        if (videoEncoder.isNotEmpty) 'videoEncoder': videoEncoder,
        if (audioEncoder.isNotEmpty) 'audioEncoder': audioEncoder,
      },
    );
  }

  /// `ffmpeg -encoders`；同一份二进制只跑一次，组件更新后缓存自动失效。
  Future<FfmpegEncoders?> _encoders(File ffmpeg) async {
    final cached = MediaEncoderCache.get(ffmpeg.path);
    if (cached != null) {
      return cached;
    }
    try {
      final process = await starter(ffmpeg.path, <String>[
        '-hide_banner',
        '-encoders',
      ]);
      final stdout = await process.stdout
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      await process.stderr.drain<void>();
      await process.exitCode;
      final encoders = FfmpegEncoders.parse(stdout);
      if (encoders.names.isNotEmpty) {
        MediaEncoderCache.put(ffmpeg.path, encoders);
      }
      return encoders;
    } on Object {
      return null;
    }
  }

  /// 用 ffprobe 读总时长；读不到就按未知处理（进度返回 -1）。
  Future<int> _probeDurationMs(String path) async {
    final probe = locator.ffprobe();
    if (probe == null) {
      return 0;
    }
    try {
      final process = await starter(probe.path, <String>[
        '-hide_banner',
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        path,
      ]);
      final stdout = await process.stdout
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      await process.exitCode;
      final seconds = double.tryParse(stdout.trim());
      if (seconds == null || seconds <= 0) {
        return 0;
      }
      return (seconds * 1000).round();
    } on Object {
      return 0;
    }
  }

  Future<void> _pump(
    PluginJobHandle job,
    MediaTranscodeJob record,
    Process process,
  ) async {
    final completer = Completer<void>();
    final subscription = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (!record.progress.applyLine(line)) {
            return;
          }
          job.report(state: record.toState());
        });

    unawaited(
      process.stderr.transform(utf8.decoder).join().then((value) {
        if (value.trim().isNotEmpty) {
          record.error = value.trim();
        }
      }),
    );

    unawaited(
      process.exitCode.then((code) async {
        await subscription.cancel();
        if (completer.isCompleted) {
          return;
        }
        completer.complete();
        record.done = true;
        if (record.cancelled) {
          job.complete(
            state: <String, Object?>{...record.toState(), 'cancelled': true},
          );
          return;
        }
        if (code == 0) {
          job.complete(
            state: <String, Object?>{
              ...record.toState(),
              'progress': 100,
              'done': true,
            },
          );
        } else {
          job.fail(
            record.error?.isNotEmpty == true
                ? '转码失败：${record.error}'
                : '转码失败（退出码 $code）',
            code: 'transcode_failed',
            state: record.toState(),
          );
        }
      }),
    );

    await completer.future;
  }
}

PluginCapabilityProvider? _boundProviderFor({
  required String actionId,
  required String jobId,
  required PluginInvocationContext context,
  List<PluginCapabilityProvider> Function(String, String)? providerSource,
}) {
  final boundPluginId = MediaTranscodeProviderBindings.providerPluginIdOf(
    jobId,
  );
  if (boundPluginId == null) {
    return null;
  }
  for (final action in <String>[actionId, 'media.transcode.start']) {
    for (final provider in _mediaProviders(
      action,
      context.pluginId,
      providerSource,
    )) {
      if (provider.pluginId == boundPluginId) {
        return provider;
      }
    }
  }
  return null;
}

/// `media.transcode.status`
final class MediaTranscodeStatusHandler implements PluginActionHandler {
  MediaTranscodeStatusHandler({
    this.jobs,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaTranscodeJobs? jobs;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  MediaTranscodeJobs get _jobs => jobs ?? MediaTranscodeJobsRegistry.instance;

  @override
  String get id => 'media.transcode.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission)) {
      return _permissionDenied();
    }
    final jobId = params['jobId'];
    if (jobId is String) {
      final boundPluginId = MediaTranscodeProviderBindings.providerPluginIdOf(
        jobId,
      );
      if (boundPluginId != null) {
        final provider = _boundProviderFor(
          actionId: id,
          jobId: jobId,
          context: context,
          providerSource: providerSource,
        );
        if (provider == null) {
          return const PluginActionResult.failure(
            '启动该任务的媒体提供者已不可用',
            code: 'provider_unavailable',
          );
        }
        return invokeMediaProvider(
          provider: provider,
          actionId: id,
          params: <String, Object?>{'jobId': jobId},
          context: context,
          invoker: providerInvoker,
        );
      }
    }
    final job = jobId is String ? _jobs.find(jobId) : null;
    if (job == null) {
      return const PluginActionResult(
        state: <String, Object?>{'found': false, 'done': true},
      );
    }
    return PluginActionResult(state: job.toState());
  }
}

/// `media.transcode.cancel`
final class MediaTranscodeCancelHandler implements PluginActionHandler {
  MediaTranscodeCancelHandler({
    this.jobs,
    this.providerSource,
    this.providerInvoker,
  });

  final MediaTranscodeJobs? jobs;
  final List<PluginCapabilityProvider> Function(String, String)? providerSource;
  final MediaProviderInvoker? providerInvoker;

  MediaTranscodeJobs get _jobs => jobs ?? MediaTranscodeJobsRegistry.instance;

  @override
  String get id => 'media.transcode.cancel';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    if (!context.hasPermission(_mediaPermission)) {
      return _permissionDenied();
    }
    final jobId = params['jobId'];
    if (jobId is String) {
      final boundPluginId = MediaTranscodeProviderBindings.providerPluginIdOf(
        jobId,
      );
      if (boundPluginId != null) {
        final provider = _boundProviderFor(
          actionId: id,
          jobId: jobId,
          context: context,
          providerSource: providerSource,
        );
        if (provider == null) {
          return const PluginActionResult.failure(
            '启动该任务的媒体提供者已不可用',
            code: 'provider_unavailable',
          );
        }
        return invokeMediaProvider(
          provider: provider,
          actionId: id,
          params: <String, Object?>{'jobId': jobId},
          context: context,
          invoker: providerInvoker,
        );
      }
    }
    final cancelled = jobId is String && _jobs.cancel(jobId);
    return PluginActionResult(state: <String, Object?>{'cancelled': cancelled});
  }
}

/// 进程内的任务表单例：注册表是无状态的，任务状态需要跨动作共享。
abstract final class MediaTranscodeJobsRegistry {
  static final MediaTranscodeJobs instance = MediaTranscodeJobs();
}
