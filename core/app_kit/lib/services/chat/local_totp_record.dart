import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import 'account_service.dart';

/// 本机 `~/.config/dobuilder/owner-bootstrap.json` 里保存的 bootstrap 响应。
///
/// owner 用 cURL 做过 `/api/auth/bootstrap` 之后，TOTP secret 只在那一次响应里
/// 出现；服务端不落明文、也不再提供查询。这个文件是它在本机的唯一副本，登录
/// 页用它一键生成二维码，免得用户再去手动找 otpauth 粘贴。
///
/// 老文件的 `recoveryCodes` 字段会照常解析（恢复码已停用，仅作历史记录保留）。
///
/// 只读本机文件，不发网络请求：secret 不能交给在线二维码生成器。
class LocalTotpRecord {
  const LocalTotpRecord({
    required this.path,
    required this.setup,
    this.email = '',
  });

  /// 记录来源文件的绝对路径，用于在界面上说明「二维码是从哪来的」。
  final String path;

  final AccountTotpSetup setup;

  /// bootstrap 响应里的账号邮箱；老文件没有 `user` 时为空串。
  final String email;

  static const String _tag = 'Account';

  /// 默认位置：`<home>/.config/dobuilder/owner-bootstrap.json`。
  ///
  /// 与 `doc/account-deploy.md` 里的 bootstrap 脚本保持一致（Windows 上是
  /// `%USERPROFILE%\.config\dobuilder`，macOS / Linux 上是 `~/.config/dobuilder`）。
  static File defaultFile({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'] ?? env['HOMEPATH'] ?? '';
    return File(p.join(home, '.config', 'dobuilder', 'owner-bootstrap.json'));
  }

  /// 读取并解析；文件不存在、JSON 不合法或没有 `totp.secret` 时返回 `null`。
  ///
  /// 这里不抛异常：调用方是登录页，读不到只表示「本机没有这份记录」，应该
  /// 引导用户走手动粘贴或邀请码，而不是把异常甩到界面上。
  static Future<LocalTotpRecord?> read({File? file}) async {
    final target = file ?? defaultFile();
    try {
      if (!await target.exists()) {
        return null;
      }
      final decoded = jsonDecode(await target.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final setup = AccountTotpSetup.tryParse(
        decoded['totp'],
        decoded['recoveryCodes'],
      );
      if (setup == null || setup.isEmpty) {
        return null;
      }
      final user = decoded['user'];
      final email = user is Map && user['email'] is String
          ? (user['email'] as String).trim()
          : '';
      AppLogger.instance.info(_tag, '已读取本机 bootstrap 记录：${target.path}');
      return LocalTotpRecord(path: target.path, setup: setup, email: email);
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取本机 bootstrap 记录失败：${target.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
}
