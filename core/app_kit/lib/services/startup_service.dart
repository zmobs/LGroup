import 'dart:io';

import 'package:launch_at_startup/launch_at_startup.dart';

import '../core/app_logger.dart';

/// 开机自启动设置。
///
/// Windows 下写入当前用户的启动项，启动时附加 `--autostart`，
/// 应用读取该参数后会直接隐藏到系统托盘。
class StartupService {
  StartupService({this.appName = 'DoBuilder'});

  static const String autostartArgument = '--autostart';

  static final StartupService instance = StartupService();

  final String appName;

  bool _configured = false;

  void _ensureConfigured() {
    if (_configured) {
      return;
    }
    launchAtStartup.setup(
      appName: appName,
      appPath: Platform.resolvedExecutable,
      args: const [autostartArgument],
    );
    _configured = true;
  }

  Future<bool> isEnabled() async {
    _ensureConfigured();
    try {
      return await launchAtStartup.isEnabled();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '读取开机自启动状态失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  /// 设置开机自启动，返回操作是否成功。
  Future<bool> setEnabled(bool enabled) async {
    _ensureConfigured();
    try {
      final result = enabled
          ? await launchAtStartup.enable()
          : await launchAtStartup.disable();
      if (!result) {
        AppLogger.instance.error('Startup', '修改开机自启动状态未生效');
      }
      return result;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Startup',
        '修改开机自启动状态失败',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }
}
