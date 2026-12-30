// ignore_for_file: prefer_initializing_formals
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import 'app_update_installer.dart';
import 'app_update_service.dart';

/// 客户端更新流程所处的阶段。
enum AppUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall,
  installing,
  installerOpened,
  error,
}

/// 主终端更新控制器：启动静默检查、手动检查、下载、安装与“跳过此版本”。
///
/// 界面只读状态并调用动作，不再各自维护一份下载进度；设置页与全局升级
/// 提示条/弹窗共用同一个实例，切换页面或关闭弹窗都不会丢状态。
class AppUpdateController extends ChangeNotifier {
  AppUpdateController({
    required Directory dataDirectory,
    AppUpdateService? service,
    AppUpdateInstaller installer = const AppUpdateInstaller(),
    Future<void> Function()? onQuit,
    DateTime Function()? now,
    this.autoCheckInterval = const Duration(hours: 6),
  }) : _dataDirectory = dataDirectory,
       _service = service ?? AppUpdateService(),
       _installer = installer,
       _onQuit = onQuit,
       _now = now ?? DateTime.now;

  final AppUpdateService _service;
  final AppUpdateInstaller _installer;
  final Future<void> Function()? _onQuit;
  final DateTime Function() _now;

  /// 自动检查的最小间隔；用户手动点“检查更新”不受限制。
  final Duration autoCheckInterval;

  Directory _dataDirectory;
  AppUpdatePhase _phase = AppUpdatePhase.idle;
  AppUpdateCheckResult? _result;
  String? _error;
  String? _downloadedPath;
  int _receivedBytes = 0;
  int? _totalBytes;
  String? _skippedVersion;
  String? _dismissedVersion;
  DateTime? _lastAutoCheckAt;
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _autoTimer;
  Future<void>? _stateLoading;
  bool _stateLoaded = false;
  bool _disposed = false;

  AppUpdatePhase get phase => _phase;
  AppUpdateCheckResult? get result => _result;
  String? get errorMessage => _error;
  String? get downloadedPath => _downloadedPath;
  int get receivedBytes => _receivedBytes;
  int? get totalBytes => _totalBytes;
  String? get skippedVersion => _skippedVersion;
  Directory get dataDirectory => _dataDirectory;

  AppReleaseInfo? get release => _result?.release;
  bool get updateAvailable =>
      _result?.updateAvailable == true && _result?.release != null;
  bool get mandatory => updateAvailable && _result!.mandatory;
  bool get isSkipped =>
      updateAvailable && _skippedVersion == _result!.release!.version;
  bool get isBusy =>
      _phase == AppUpdatePhase.checking ||
      _phase == AppUpdatePhase.downloading ||
      _phase == AppUpdatePhase.installing;
  bool get hasDownloaded =>
      _downloadedPath != null && File(_downloadedPath!).existsSync();
  bool get canAutoApply {
    final format = release?.format ?? '';
    return format.isNotEmpty && _installer.supportsAutoApply(format);
  }

  bool get isRestartingFormat {
    final format = release?.format ?? '';
    return format.isNotEmpty && _installer.isRestartingFormat(format);
  }

  /// 是否应该向用户提示升级（强制升级也包含在内；跳过或本次已“稍后”的不提示）。
  bool get shouldPrompt {
    if (!updateAvailable) {
      return false;
    }
    if (_phase == AppUpdatePhase.installing ||
        _phase == AppUpdatePhase.installerOpened) {
      return false;
    }
    final version = release!.version;
    if (version == _skippedVersion) {
      return false;
    }
    // 强制升级不接受“稍后”压制，必须完成更新。
    if (!mandatory && version == _dismissedVersion) {
      return false;
    }
    return true;
  }

  double? get downloadProgress {
    final total = _totalBytes;
    if (total == null || total <= 0) {
      return null;
    }
    return (_receivedBytes / total).clamp(0, 1).toDouble();
  }

  /// 读取本地状态（已跳过版本、上次安装失败原因）。可重复调用。
  Future<void> load() => _ensureStateLoaded();

  Future<void> _ensureStateLoaded() {
    if (_stateLoaded) {
      return Future<void>.value();
    }
    return _stateLoading ??= _loadState();
  }

  String get _updatesDirectory => p.join(_dataDirectory.path, 'updates');
  String get _statePath => p.join(_updatesDirectory, 'update_state.json');
  String get _applyResultPath => p.join(_updatesDirectory, 'apply_result.json');

  Future<void> _loadState() async {
    try {
      final stateFile = File(_statePath);
      if (await stateFile.exists()) {
        final decoded = jsonDecode(await stateFile.readAsString());
        if (decoded is Map) {
          final skipped = decoded['skippedVersion'];
          if (skipped is String && skipped.trim().isNotEmpty) {
            _skippedVersion = skipped.trim();
          }
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Update',
        '读取更新状态失败，按未跳过处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
    try {
      final resultFile = File(_applyResultPath);
      if (await resultFile.exists()) {
        final decoded = jsonDecode(await resultFile.readAsString());
        if (decoded is Map && decoded['status'] == 'failed') {
          final message = decoded['message'];
          _error =
              '上次更新失败：${message is String && message.trim().isNotEmpty ? message.trim() : '安装脚本异常退出'}';
          _phase = AppUpdatePhase.error;
        }
        await resultFile.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Update',
        '读取上次更新结果失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    _stateLoaded = true;
    _safeNotify();
  }

  Future<void> _persistState() async {
    try {
      final dir = Directory(_updatesDirectory);
      await dir.create(recursive: true);
      final payload = <String, Object?>{
        if (_skippedVersion != null) 'skippedVersion': _skippedVersion,
      };
      final temp = File('$_statePath.tmp');
      await temp.writeAsString(jsonEncode(payload), flush: true);
      final target = File(_statePath);
      if (await target.exists()) {
        await target.delete();
      }
      await temp.rename(target.path);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Update',
        '保存更新状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 数据目录切换后跟随新目录（下载/安装进行中时忽略切换，避免打断任务）。
  Future<void> rebindDirectory(Directory dataDirectory) async {
    if (p.equals(dataDirectory.path, _dataDirectory.path) || isBusy) {
      return;
    }
    _dataDirectory = dataDirectory;
    _stateLoaded = false;
    _stateLoading = null;
    _result = null;
    _error = null;
    _downloadedPath = null;
    _receivedBytes = 0;
    _totalBytes = null;
    _dismissedVersion = null;
    _phase = AppUpdatePhase.idle;
    await _ensureStateLoaded();
    _safeNotify();
  }

  /// 启动后台自动检查：延迟 [initialDelay] 后查一次，之后按
  /// [autoCheckInterval] 周期复查。失败只记日志，不打扰用户。
  void startAutoCheck({Duration initialDelay = const Duration(seconds: 5)}) {
    _autoTimer?.cancel();
    _autoTimer = Timer(initialDelay, () {
      unawaited(check(silent: true));
      _autoTimer = Timer.periodic(autoCheckInterval, (_) {
        unawaited(check(silent: true));
      });
    });
  }

  /// 检查服务端发布清单。
  ///
  /// [silent] 为 true 时不展示失败状态（只写日志），且若当前已发现可用更新
  /// 或距上次自动检查不足 [autoCheckInterval] 时跳过。
  Future<void> check({bool silent = false}) async {
    await _ensureStateLoaded();
    if (_disposed) {
      return;
    }
    if (_phase == AppUpdatePhase.checking ||
        _phase == AppUpdatePhase.downloading ||
        _phase == AppUpdatePhase.installing) {
      return;
    }
    if (silent) {
      // 已有待提示的更新时不再打扰；已跳过或本次“稍后”的版本仍按周期
      // 复查，以便发现更新的版本（“稍后”的提示也会在周期后重新出现）。
      if (updateAvailable && shouldPrompt) {
        return;
      }
      final last = _lastAutoCheckAt;
      if (last != null && _now().difference(last) < autoCheckInterval) {
        return;
      }
    }
    _lastAutoCheckAt = _now();
    _phase = AppUpdatePhase.checking;
    _error = null;
    if (!silent) {
      _result = null;
      _downloadedPath = null;
      _receivedBytes = 0;
      _totalBytes = null;
    }
    _safeNotify();
    try {
      final next = await _service.check(dataDirectory: _dataDirectory);
      if (_disposed) {
        return;
      }
      final available = next.updateAvailable && next.release != null;
      _result = next;
      _phase = available ? AppUpdatePhase.available : AppUpdatePhase.upToDate;
      _error = null;
      _dismissedVersion = null;
      if (!available) {
        _downloadedPath = null;
        _receivedBytes = 0;
        _totalBytes = null;
      }
      AppLogger.instance.info(
        'Update',
        available
            ? '发现新版本 v${next.release!.version}（当前 ${next.currentVersion}）'
            : '当前已是最新版本 v${next.currentVersion}',
      );
    } catch (error, stackTrace) {
      if (_disposed) {
        return;
      }
      final message = error is AppUpdateException
          ? error.message
          : '检查更新失败：$error';
      AppLogger.instance.warn(
        'Update',
        silent ? '静默检查更新失败' : '检查更新失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!silent) {
        _phase = AppUpdatePhase.error;
        _error = message;
      } else if (!updateAvailable) {
        // 保留错误供设置页查看，但全局提示条不会因为无 release 而出现。
        _phase = AppUpdatePhase.error;
        _error = message;
      }
    }
    _safeNotify();
  }

  /// “稍后”：本次运行内不再弹提示条/弹窗，下次启动仍会提示。
  void dismissPrompt() {
    if (mandatory) {
      return;
    }
    final version = release?.version;
    if (version == null) {
      return;
    }
    _dismissedVersion = version;
    _safeNotify();
  }

  /// 跳过此版本：持久化到数据目录，下次启动也不再提示。强制升级不可跳过。
  Future<void> skipVersion() async {
    if (mandatory) {
      return;
    }
    final version = release?.version;
    if (version == null) {
      return;
    }
    _skippedVersion = version;
    _safeNotify();
    await _persistState();
  }

  /// 取消跳过当前版本。
  Future<void> clearSkippedVersion() async {
    if (_skippedVersion == null) {
      return;
    }
    _skippedVersion = null;
    _safeNotify();
    await _persistState();
  }

  /// 下载更新包并校验 SHA-256；成功后进入 [AppUpdatePhase.readyToInstall]。
  Future<File?> downloadUpdate() async {
    await _ensureStateLoaded();
    if (_disposed) {
      return null;
    }
    if (_phase == AppUpdatePhase.downloading ||
        _phase == AppUpdatePhase.installing) {
      return null;
    }
    final current = _result;
    final info = current?.release;
    if (current == null || !current.updateAvailable || info == null) {
      _setError('当前没有可下载的更新');
      return null;
    }
    final existing = _downloadedPath;
    if (existing != null && File(existing).existsSync()) {
      _phase = AppUpdatePhase.readyToInstall;
      _error = null;
      _safeNotify();
      return File(existing);
    }
    _phase = AppUpdatePhase.downloading;
    _error = null;
    _receivedBytes = 0;
    _totalBytes = info.size > 0 ? info.size : null;
    _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
    _safeNotify();
    try {
      final file = await _service.download(
        update: current,
        dataDirectory: _dataDirectory,
        onProgress: (received, total) {
          if (_disposed) {
            return;
          }
          _receivedBytes = received;
          _totalBytes = total ?? _totalBytes;
          final now = DateTime.now();
          if (now.difference(_lastProgressNotify) >=
              const Duration(milliseconds: 120)) {
            _lastProgressNotify = now;
            _safeNotify();
          }
        },
      );
      if (_disposed) {
        return null;
      }
      _downloadedPath = file.path;
      _receivedBytes = await file.length();
      _totalBytes = _receivedBytes > 0 ? _receivedBytes : _totalBytes;
      _phase = AppUpdatePhase.readyToInstall;
      _error = null;
      AppLogger.instance.info('Update', '更新包已下载并校验通过：${file.path}');
      _safeNotify();
      return file;
    } catch (error, stackTrace) {
      if (_disposed) {
        return null;
      }
      final message = error is AppUpdateException
          ? error.message
          : '下载更新失败：$error';
      AppLogger.instance.error(
        'Update',
        '下载更新包失败',
        error: error,
        stackTrace: stackTrace,
      );
      _phase = AppUpdatePhase.error;
      _error = message;
      _safeNotify();
      return null;
    }
  }

  /// 安装已下载并校验的更新包；重启型格式会在拉起后台更新脚本后退出当前进程。
  Future<AppUpdateApplyResult?> installDownloaded() async {
    if (_disposed) {
      return null;
    }
    if (_phase == AppUpdatePhase.installing) {
      return null;
    }
    final path = _downloadedPath;
    final info = release;
    if (path == null || info == null) {
      _setError('更新包尚未下载');
      return null;
    }
    final file = File(path);
    if (!await file.exists()) {
      _downloadedPath = null;
      _phase = AppUpdatePhase.available;
      _setError('更新包不存在，请重新下载');
      return null;
    }
    _phase = AppUpdatePhase.installing;
    _error = null;
    _safeNotify();
    try {
      final result = await _installer.apply(
        file: file,
        format: info.format,
        logDirectory: _updatesDirectory,
      );
      if (result == AppUpdateApplyResult.installerOpened) {
        _phase = AppUpdatePhase.installerOpened;
      } else {
        _phase = AppUpdatePhase.installing;
      }
      AppLogger.instance.info(
        'Update',
        result == AppUpdateApplyResult.restarting
            ? '已拉起更新脚本，准备退出并重启'
            : '已打开系统安装程序，准备退出当前进程',
      );
      _safeNotify();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await _quitForUpdate();
      return result;
    } catch (error, stackTrace) {
      if (_disposed) {
        return null;
      }
      final message = error is AppUpdateException
          ? error.message
          : '安装更新失败：$error';
      AppLogger.instance.error(
        'Update',
        '安装更新失败',
        error: error,
        stackTrace: stackTrace,
      );
      _phase = AppUpdatePhase.error;
      _error = message;
      _safeNotify();
      return null;
    }
  }

  /// 无法自动安装的格式：打开已下载的更新包或所在目录。
  Future<void> openDownloadedPackage() async {
    final path = _downloadedPath;
    if (path == null || path.isEmpty || !File(path).existsSync()) {
      _setError('更新包不存在，请重新下载');
      return;
    }
    try {
      final lower = path.toLowerCase();
      final archive = lower.endsWith('.zip') || lower.endsWith('.tar.gz');
      if (archive) {
        if (Platform.isWindows) {
          await Process.start('explorer.exe', <String>['/select,', path]);
        } else if (Platform.isMacOS) {
          await Process.start('open', <String>['-R', path]);
        } else {
          await Process.start('xdg-open', <String>[p.dirname(path)]);
        }
      } else if (Platform.isMacOS) {
        await Process.start('open', <String>[path]);
      } else if (Platform.isWindows) {
        await Process.start(path, const <String>[]);
      } else {
        await Process.start('xdg-open', <String>[path]);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Update',
        '打开更新包失败',
        error: error,
        stackTrace: stackTrace,
      );
      _setError('打开更新包失败：$error');
    }
  }

  void clearError() {
    if (_error == null && _phase != AppUpdatePhase.error) {
      return;
    }
    _error = null;
    if (updateAvailable) {
      _phase = hasDownloaded
          ? AppUpdatePhase.readyToInstall
          : AppUpdatePhase.available;
    } else {
      _phase = AppUpdatePhase.idle;
    }
    _safeNotify();
  }

  Future<void> _quitForUpdate() async {
    final callback = _onQuit;
    if (callback != null) {
      await callback();
      return;
    }
    exit(0);
  }

  void _setError(String message) {
    _error = message;
    _phase = AppUpdatePhase.error;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _autoTimer?.cancel();
    _autoTimer = null;
    _service.close();
    super.dispose();
  }
}
