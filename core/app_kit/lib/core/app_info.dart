import 'dart:io';

import 'app_logger.dart';
import 'build_info.g.dart';

class AppInfo {
  const AppInfo._();

  static const String name = 'LGroup';
  static const String description = '本地优先的日记、资产与工具工作台';
  static const String version = appVersion;
  static const String buildNumber = appBuildNumber;

  /// Build timestamp injected by the startup scripts through
  /// `--dart-define=APP_BUILD_DATE=yyyy-MM-ddTHH:mm:ss`. Empty when the app is
  /// launched from an IDE or a plain `flutter run` / `flutter build`.
  static const String _envBuildDate = String.fromEnvironment('APP_BUILD_DATE');

  /// Build date shown in the UI: the injected timestamp when available,
  /// otherwise the executable's modification time as a best-effort fallback.
  static String get buildDate {
    final injected = _normalize(_envBuildDate);
    return injected.isNotEmpty ? injected : _executableBuildDate;
  }

  static String get versionLabel =>
      buildNumber.isEmpty ? 'v$version' : 'v$version (构建 $buildNumber)';

  /// 上报给服务端的 SemVer 版本（含构建号，如 `1.2.0+4`）。
  static String get clientVersion =>
      buildNumber.isEmpty ? version : '$version+$buildNumber';

  static String get _executableBuildDate {
    try {
      final modified = File(Platform.resolvedExecutable).statSync().modified;
      return _format(modified);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AppInfo',
        '读取可执行文件构建时间失败',
        error: error,
        stackTrace: stackTrace,
      );
      // Never let version info break the UI (e.g. unusual sandboxing).
      return '未知';
    }
  }

  /// Trims an ISO-8601 timestamp such as `2026-10-30T09:48:12` down to
  /// `2026-10-30 09:48`.
  static String _normalize(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '';
    final spaced = trimmed.replaceFirst('T', ' ');
    return spaced.length > 16 ? spaced.substring(0, 16) : spaced;
  }

  static String _format(DateTime value) {
    String two(int part) => part.toString().padLeft(2, '0');
    return '${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}:${two(value.minute)}';
  }
}
