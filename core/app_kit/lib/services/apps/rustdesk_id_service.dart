import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import 'app_manager_service.dart';

/// 本机 RustDesk ID 探测：常驻聊天代理用它把 ID 上报到设备名册。
///
/// 从「远程协助」插件迁出后归属应用侧：只读取 ID，不连接、不保存密码。
/// 画面与输入始终由 RustDesk 自己的窗口承载，DoBuilder 不接触音视频数据。
class RustdeskIdService {
  RustdeskIdService(
    this.dataDirectory, {
    AppManagerService? apps,
    ManagedApp? Function()? appProvider,
  }) : _apps = apps ?? AppManagerService(dataDirectory),
       _appProvider = appProvider ?? (() => null);

  final Directory dataDirectory;
  final AppManagerService _apps;
  final ManagedApp? Function() _appProvider;

  /// 沿用插件时代的配置路径，避免升级后用户手填的绿色版路径失效。
  File get _configFile =>
      File(p.join(dataDirectory.path, 'remote_assist', 'config.json'));

  Future<String> readConfiguredPath() async {
    try {
      if (!await _configFile.exists()) {
        return '';
      }
      final raw = await _configFile.readAsString();
      if (raw.trim().isEmpty) {
        return '';
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return '';
      }
      final value = decoded['executablePath'];
      return value is String ? value.trim() : '';
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RustdeskId',
        '读取 RustDesk 路径配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      return '';
    }
  }

  /// 按「手动配置 → 常见安装位置 → PATH」找 RustDesk 可执行文件。
  Future<String?> resolveExecutable({String? configuredPath}) {
    final app = _appProvider();
    if (app == null) {
      return Future<String?>.value();
    }
    return _apps.resolveExecutable(app, configuredPath: configuredPath);
  }

  /// 读取本机 RustDesk ID；失败返回 null（名册里保持空串，界面显示未上报）。
  ///
  /// 这里识别的是 `rustdesk --get-id` 的输出格式（纯数字），不是用户输入的
  /// 连接 ID 校验——后者由 AppInvokeSpec 的 schema 负责。
  Future<String?> readLocalId({String? executablePath}) async {
    final exe = await resolveExecutable(configuredPath: executablePath);
    if (exe == null) {
      return null;
    }
    try {
      final result = await Process.run(exe, const <String>[
        '--get-id',
      ]).timeout(const Duration(seconds: 8));
      final text = '${result.stdout}\n${result.stderr}';
      for (final line in const LineSplitter().convert(text)) {
        final value = line.trim();
        if (RegExp(r'^[0-9]{6,}$').hasMatch(value)) {
          return value;
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RustdeskId',
        '读取 RustDesk ID 失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return null;
  }

  /// 读取配置里的路径再探测；常驻代理直接用这个，省去调用方读配置。
  Future<String?> readLocalIdFromConfig() async {
    return readLocalId(executablePath: await readConfiguredPath());
  }
}
