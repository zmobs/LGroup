import 'package:path/path.dart' as p;

import 'installer_handler.dart';
import 'macos_installers.dart';
import 'windows_installers.dart';

/// 离线安装器的注册表：平台 × 扩展名 → [InstallerHandler]。
///
/// 只放受信任的代码 Handler；安装包路径与参数仍由用户确认，不接受模型传入。
abstract final class InstallerRegistry {
  const InstallerRegistry._();

  static const List<InstallerHandler> handlers = <InstallerHandler>[
    WindowsExeInstaller(),
    WindowsMsiInstaller(),
    MacDmgInstaller(),
    MacPkgInstaller(),
  ];

  /// 按平台与文件扩展名找到安装器；不支持时返回 null。
  static InstallerHandler? resolve(String platformKey, String installerPath) {
    final extension = _extensionOf(installerPath);
    if (extension.isEmpty) {
      return null;
    }
    for (final handler in handlers) {
      if (handler.platformKey == platformKey &&
          handler.extensions.contains(extension)) {
        return handler;
      }
    }
    return null;
  }

  static InstallerHandler? byId(String id) {
    for (final handler in handlers) {
      if (handler.id == id) {
        return handler;
      }
    }
    return null;
  }

  /// 某平台支持的全部扩展名（去重、保持注册顺序），供文件选择器使用。
  static List<String> extensionsFor(String platformKey) {
    final seen = <String>{};
    final result = <String>[];
    for (final handler in handlers) {
      if (handler.platformKey != platformKey) {
        continue;
      }
      for (final extension in handler.extensions) {
        if (seen.add(extension)) {
          result.add(extension);
        }
      }
    }
    return result;
  }

  static String _extensionOf(String path) {
    final extension = p.extension(path).toLowerCase();
    return extension.startsWith('.') ? extension.substring(1) : extension;
  }
}
