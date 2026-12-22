// ignore_for_file: prefer_initializing_formals, use_null_aware_elements

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import 'native_binary.dart';
import 'plugin_event_bus.dart';
import 'plugin_host_policy.dart';
import 'plugin_state_channel.dart';

/// 原生 sidecar 启动/通信失败；消息可直接展示。
final class NativeSidecarException implements Exception {
  const NativeSidecarException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次 sidecar 命令的响应。
final class NativeCommandResult {
  const NativeCommandResult({
    required this.ok,
    this.state = const <String, Object?>{},
    this.code,
    this.message,
  });

  final bool ok;
  final Map<String, Object?> state;
  final String? code;
  final String? message;
}

/// 一个正在运行的 sidecar 会话。
///
/// 事件：`state` 写入状态通道，`stopped` 通过事件总线通知插件页；
/// 命令：行分隔 JSON，按 id 匹配响应，超时 reject。
final class NativeSidecarSession implements PluginStateChannelSource {
  NativeSidecarSession._({
    required this.pluginId,
    required this.artifact,
    required Process process,
    required PluginEventBus events,
  }) : _process = process,
       _events = events {
    _stdoutSub = _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
    _stderrSub = _process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleStderr);
    unawaited(_process.exitCode.then(_handleExit));
  }

  final String pluginId;
  final PluginNativeArtifact artifact;
  final Process _process;
  final PluginEventBus _events;

  late final StreamSubscription<String> _stdoutSub;
  late final StreamSubscription<String> _stderrSub;
  final Map<int, Completer<NativeCommandResult>> _pending =
      <int, Completer<NativeCommandResult>>{};
  final Map<String, PluginValueStateChannel> _channels =
      <String, PluginValueStateChannel>{};

  final Completer<void> _ready = Completer<void>();

  int _sequence = 0;
  int _refs = 0;
  bool _running = true;
  bool _stopped = false;
  String? _stopReason;

  int get pid => _process.pid;
  bool get running => _running;
  String? get stopReason => _stopReason;
  int get refs => _refs;

  String get _sourceId => 'native.$pluginId';

  @override
  PluginStateChannel? channel(String field) {
    if (field != 'pressed' &&
        field != 'status' &&
        !_channels.containsKey(field)) {
      return null;
    }
    return _channelFor(field);
  }

  PluginValueStateChannel _channelFor(String field) {
    return _channels.putIfAbsent(
      field,
      () => PluginValueStateChannel(
        field,
        initialValue: field == 'pressed'
            ? const <String>{}
            : const <String, Object?>{},
      ),
    );
  }

  void _publishStatus({String? reason}) {
    _events.publish(
      _sourceId,
      name: 'status',
      channel: 'status',
      payload: <String, Object?>{
        'running': _running,
        if (reason != null) 'reason': reason,
        if (_stopReason != null) 'stopReason': _stopReason,
        'pid': pid,
      },
    );
  }

  Future<NativeCommandResult> call(
    String command,
    Map<String, Object?> params, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (!_running) {
      throw NativeSidecarException('原生进程未在运行');
    }
    final id = ++_sequence;
    final completer = Completer<NativeCommandResult>();
    _pending[id] = completer;
    try {
      _process.stdin.writeln(
        jsonEncode(<String, Object?>{
          'id': id,
          'cmd': command,
          'params': params,
        }),
      );
      await _process.stdin.flush();
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _pending.remove(id);
      throw NativeSidecarException('原生命令「$command」超时');
    } finally {
      _pending.remove(id);
    }
  }

  Future<Map<String, Object?>?> diagnostics() async {
    if (!_running) {
      return null;
    }
    try {
      final result = await call(
        'diagnostics',
        const <String, Object?>{},
        timeout: const Duration(seconds: 5),
      );
      return result.state;
    } catch (error) {
      AppLogger.instance.debug('NativePlugin', '读取诊断失败：$error');
      return null;
    }
  }

  void _handleLine(String line) {
    if (line.length > 1024 * 1024) {
      _failSession('sidecar 输出行过长');
      return;
    }
    if (line.trim().isEmpty) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (error) {
      _failSession('sidecar 输出不是合法 JSON：$error');
      return;
    }
    if (decoded is! Map) {
      _failSession('sidecar 输出不是 JSON 对象');
      return;
    }
    final map = <String, Object?>{
      for (final entry in decoded.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };

    final id = map['id'];
    if (id is int) {
      final completer = _pending.remove(id);
      if (completer != null && !completer.isCompleted) {
        final state = map['state'];
        completer.complete(
          NativeCommandResult(
            ok: map['ok'] == true,
            state: state is Map
                ? <String, Object?>{
                    for (final entry in state.entries)
                      if (entry.key is String) entry.key as String: entry.value,
                  }
                : const <String, Object?>{},
            code: map['code'] is String ? map['code'] as String : null,
            message: map['message'] is String ? map['message'] as String : null,
          ),
        );
      }
      return;
    }

    final event = map['event'];
    switch (event) {
      case 'ready':
        final abi = map['abiVersion'];
        if (abi is int && abi != kSupportedNativeAbiVersion) {
          _failSession('sidecar ABI $abi 与宿主 $kSupportedNativeAbiVersion 不匹配');
        }
        if (!_ready.isCompleted) {
          _ready.complete();
        }
      case 'state':
        final field = map['field'];
        if (field is! String || field.trim().isEmpty) {
          return;
        }
        final channel = _channelFor(field.trim());
        if (field == 'pressed') {
          final raw = map['value'];
          final pressed = <String>{};
          if (raw is List) {
            for (final item in raw) {
              if (item is String && item.isNotEmpty) {
                pressed.add(item);
              } else if (item is int) {
                pressed.add(item.toString());
              }
            }
          }
          channel.publish(Set<String>.unmodifiable(pressed));
        } else {
          channel.publish(map['value']);
        }
      case 'stopped':
        _running = false;
        _stopReason = map['reason'] is String
            ? map['reason'] as String
            : 'stopped';
        _channelFor('pressed').publish(const <String>{});
        _publishStatus(reason: _stopReason);
      case 'heartbeat':
        _publishStatus();
      case 'log':
        final message = map['message'];
        final level = map['level'];
        if (level == 'warn' || level == 'error') {
          AppLogger.instance.warn(
            'NativePlugin',
            '$pluginId sidecar：${message ?? ''}',
          );
        } else {
          AppLogger.instance.debug(
            'NativePlugin',
            '$pluginId sidecar：${message ?? ''}',
          );
        }
    }
  }

  void _handleStderr(String line) {
    final text = line.trim();
    if (text.isEmpty) {
      return;
    }
    AppLogger.instance.debug('NativePlugin', '$pluginId stderr：$text');
  }

  void _handleExit(int code) {
    final wasRunning = _running;
    _running = false;
    _stdoutSub.cancel();
    _stderrSub.cancel();
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          NativeSidecarException('sidecar 已退出（exit=$code）'),
        );
      }
    }
    _pending.clear();
    if (_stopped) {
      return;
    }
    _stopReason ??= 'exited';
    if (wasRunning) {
      _channelFor('pressed').publish(const <String>{});
      _publishStatus(reason: _stopReason);
      AppLogger.instance.warn(
        'NativePlugin',
        '原生插件 $pluginId 进程退出：exit=$code reason=${_stopReason ?? ''}',
      );
    }
  }

  void _failSession(String message) {
    AppLogger.instance.warn('NativePlugin', '$pluginId：$message');
    _stopReason = 'protocol';
    _publishStatus(reason: 'protocol');
    _running = false;
    unawaited(_forceKill());
  }

  Future<void> stop({String reason = '插件会话结束'}) async {
    if (_stopped) {
      return;
    }
    _stopped = true;
    _stopReason = reason;
    _running = false;
    _channelFor('pressed').publish(const <String>{});
    _publishStatus(reason: reason);
    try {
      if (_running) {
        await call(
          'shutdown',
          const <String, Object?>{},
          timeout: const Duration(seconds: 2),
        );
      }
    } catch (_) {
      // 命令失败继续走强杀。
    }
    try {
      await _process.stdin.close();
    } catch (_) {}
    try {
      await _process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      await _forceKill();
    }
    for (final channel in _channels.values) {
      channel.dispose();
    }
    _channels.clear();
  }

  Future<void> _forceKill() async {
    try {
      _process.kill(ProcessSignal.sigkill);
    } catch (_) {}
  }

  /// 等待 sidecar 输出 ready 事件；超时或 ABI 不符时返回错误。
  Future<void> waitReady(Duration timeout) async {
    try {
      await _ready.future.timeout(timeout);
    } on TimeoutException {
      _failSession('sidecar 握手超时');
      throw const NativeSidecarException('原生进程握手超时');
    }
  }
}

/// 原生 sidecar 的宿主监督器：按插件 id 维护单例进程。
final class NativePluginSupervisor {
  NativePluginSupervisor._();

  static final NativePluginSupervisor instance = NativePluginSupervisor._();

  final Map<String, NativeSidecarSession> _sessions =
      <String, NativeSidecarSession>{};

  NativeSidecarSession? sessionFor(String pluginId) => _sessions[pluginId];

  Future<NativeSidecarSession> acquire({
    required PluginManifest manifest,
    required Directory dataDirectory,
    required PluginEventBus? events,
  }) async {
    final existing = _sessions[manifest.id];
    if (existing != null && existing.running) {
      existing._refs += 1;
      return existing;
    }
    if (existing != null) {
      await stopForPlugin(manifest.id, reason: '重启原生进程');
    }
    final native = manifest.native;
    if (native == null) {
      throw const NativeSidecarException('manifest 没有 native 声明');
    }
    if (native.kind != 'sidecar') {
      throw const NativeSidecarException('只支持 sidecar 原生插件');
    }
    final platform = currentPluginPlatformId();
    final arch = currentPluginArch();
    if (platform == null) {
      throw const NativeSidecarException('当前平台不支持原生插件');
    }
    final artifact = native.artifactFor(platformId: platform, archId: arch);
    if (artifact == null) {
      throw NativeSidecarException('缺少当前平台可用的原生产物（$platform/$arch）');
    }
    final version = manifest.version.toString();
    final directory = Directory(
      p.join(dataDirectory.path, 'plugins', manifest.id, version),
    );
    final executable = File(p.join(directory.path, artifact.entry));
    if (!await executable.exists()) {
      throw NativeSidecarException('缺少原生入口 ${artifact.entry}');
    }
    final length = await executable.length();
    if (length > 64 * 1024 * 1024) {
      throw const NativeSidecarException('原生入口太大（最多 64 MB）');
    }
    final expected = artifact.sha256.trim().toLowerCase();
    if (expected.isEmpty) {
      throw const NativeSidecarException('原生入口缺少 sha256，拒绝启动');
    }
    final actual = await sha256File(executable);
    if (actual != expected) {
      throw const NativeSidecarException('原生入口 SHA256 校验失败');
    }
    final archError = await verifyNativeBinaryArch(
      file: executable,
      expectedArch: arch,
      platform: platform,
    );
    if (archError != null) {
      throw NativeSidecarException(archError);
    }

    final Process process;
    try {
      process = await Process.start(
        executable.path,
        <String>['--plugin-id', manifest.id, '--parent-pid', '$pid'],
        workingDirectory: directory.path,
        runInShell: false,
      );
    } catch (error) {
      throw NativeSidecarException('启动原生进程失败：$error');
    }
    final session = NativeSidecarSession._(
      pluginId: manifest.id,
      artifact: artifact,
      process: process,
      events: events ?? PluginEventBus.instance,
    );
    try {
      await session.waitReady(const Duration(seconds: 5));
    } catch (_) {
      await session.stop(reason: '握手失败');
      rethrow;
    }
    session._refs = 1;
    _sessions[manifest.id] = session;
    AppLogger.instance.info(
      'NativePlugin',
      '已启动原生插件 ${manifest.id} pid=${session.pid}',
    );
    return session;
  }

  Future<void> release(NativeSidecarSession session) async {
    session._refs -= 1;
    if (session._refs > 0) {
      return;
    }
    await stopForPlugin(session.pluginId, reason: '插件会话结束');
  }

  Future<void> stopForPlugin(String pluginId, {String reason = '插件停止'}) async {
    final session = _sessions.remove(pluginId);
    if (session == null) {
      return;
    }
    await session.stop(reason: reason);
    AppLogger.instance.info('NativePlugin', '已停止原生插件 $pluginId（$reason）');
  }

  Future<void> stopAll({String reason = '应用退出'}) async {
    final ids = _sessions.keys.toList(growable: false);
    for (final id in ids) {
      await stopForPlugin(id, reason: reason);
    }
  }
}
