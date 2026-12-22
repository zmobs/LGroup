import 'dart:ffi';
import 'dart:io';

import '../../core/terminal_platforms.dart';

/// 非宿主环境对外展示的统一文案；服务层异常与 UI 都用它，测试按它断言。
const String kPluginHostUnavailableMessage = '插件仅在桌面主终端可用';

/// 可以承载插件的桌面主终端平台。
///
/// 这里刻意写成显式白名单，而不是「非移动端即桌面」：服务端
/// `primaryKindForPlatform` 为了让旧数据可用会把未知平台归为 desktop，
/// 但插件宿主不能沿用这个兜底，否则新增/拼错的平台 id 会被意外放行。
///
/// 当前插件市场只产出 Windows / macOS 制品，Linux 桌面主终端仍可安装本地包，
/// 因此三个平台都留在宿主白名单里；市场可用性由 `PluginMarketService`
/// 按制品平台再收窄一层。
const Set<String> kPluginHostDesktopPlatformIds = <String>{
  'windows',
  'macos',
  'linux',
};

/// 非宿主环境的稳定拒绝原因，供服务层、日志与界面共用。
enum PluginHostDenialReason {
  notPrimary('not_primary'),
  unknownPlatform('unknown_platform'),
  notDesktopPlatform('not_desktop_platform');

  const PluginHostDenialReason(this.id);

  final String id;
}

/// 插件宿主的唯一判定结果。
///
/// 服务层用它决定「能不能装 / 能不能跑 / 能不能调用」，界面只负责展示
/// [message]。不要在各页面重新拼角色和平台判断，否则漏掉一个入口就会在
/// 非宿主上写出 `installed.json` 或执行插件动作。
final class PluginHostEligibility {
  const PluginHostEligibility._({
    required this.allowed,
    required this.reason,
    required this.role,
    required this.platformId,
    required this.detail,
  });

  /// 非宿主环境的通用结果；需要具体原因时用 [evaluate]。
  static const PluginHostEligibility unsupported = PluginHostEligibility._(
    allowed: false,
    reason: PluginHostDenialReason.notPrimary,
    role: TerminalRole.satellite,
    platformId: '',
    detail: '分身不承载插件',
  );

  final bool allowed;
  final PluginHostDenialReason? reason;

  /// 可直接展示的统一文案：[allowed] 为 true 时为空串，否则恒为
  /// [kPluginHostUnavailableMessage]，保证 UI 与服务异常同源同文。
  String get message => allowed ? '' : kPluginHostUnavailableMessage;

  /// 拒绝的具体说明，只进日志 / [describe]，不进对外文案。
  final String detail;

  /// 参与判定的角色与平台，日志里用来解释原因。
  final TerminalRole role;
  final String platformId;

  bool get isUnsupported => !allowed;

  /// 稳定日志片段，例如 `not_primary role=satellite platform=windows detail=分身不承载插件`。
  String get describe {
    if (allowed) {
      return 'allowed role=${role.id} platform=$platformId';
    }
    return '${reason!.id} role=${role.id} '
        'platform=${platformId.isEmpty ? '(empty)' : platformId}'
        '${detail.isEmpty ? '' : ' detail=$detail'}';
  }

  /// 按显式角色 / 平台判定；[role] 为 null 取当前产物，[platformId] 为 null
  /// 取当前系统平台。显式传空串可以表达「平台未知」。
  static PluginHostEligibility evaluate({
    TerminalRole? role,
    String? platformId,
  }) {
    final resolvedRole = role ?? currentTerminalRole();
    final resolvedPlatform = platformId ?? currentTerminalPlatform()?.id ?? '';
    final id = resolvedPlatform.trim().toLowerCase();
    if (resolvedRole != TerminalRole.primary) {
      return PluginHostEligibility._(
        allowed: false,
        reason: PluginHostDenialReason.notPrimary,
        role: resolvedRole,
        platformId: id,
        detail: '分身不承载插件',
      );
    }
    if (id.isEmpty) {
      return PluginHostEligibility._(
        allowed: false,
        reason: PluginHostDenialReason.unknownPlatform,
        role: resolvedRole,
        platformId: id,
        detail: '当前平台未知',
      );
    }
    if (!kPluginHostDesktopPlatformIds.contains(id)) {
      return PluginHostEligibility._(
        allowed: false,
        reason: PluginHostDenialReason.notDesktopPlatform,
        role: resolvedRole,
        platformId: id,
        detail: '当前平台不是桌面主终端',
      );
    }
    return PluginHostEligibility._(
      allowed: true,
      reason: null,
      role: resolvedRole,
      platformId: id,
      detail: '',
    );
  }

  /// 当前进程的判定结果。
  static PluginHostEligibility get current => evaluate();
}

/// 平台是否属于插件宿主允许的桌面平台。
/// 当前插件宿主平台 id；只返回桌面白名单里的值。
String? currentPluginPlatformId() {
  if (Platform.isWindows) {
    return 'windows';
  }
  if (Platform.isMacOS) {
    return 'macos';
  }
  if (Platform.isLinux) {
    return 'linux';
  }
  return null;
}

/// 当前进程架构 id（x64 / arm64）。
String currentPluginArch() {
  final abi = Abi.current();
  if (Platform.isWindows) {
    return abi == Abi.windowsArm64 ? 'arm64' : 'x64';
  }
  if (Platform.isMacOS) {
    return abi == Abi.macosArm64 ? 'arm64' : 'x64';
  }
  if (Platform.isLinux) {
    return abi == Abi.linuxArm64 ? 'arm64' : 'x64';
  }
  return 'x64';
}

bool isDesktopPrimaryPlatform(String? platformId) {
  final id = platformId?.trim().toLowerCase() ?? '';
  return id.isNotEmpty && kPluginHostDesktopPlatformIds.contains(id);
}

/// 纯函数谓词：同时要求产物为 primary 且平台在桌面白名单里。
bool canHostPlugins({TerminalRole? role, String? platformId}) =>
    PluginHostEligibility.evaluate(role: role, platformId: platformId).allowed;

/// 当前进程是否为唯一合法的插件宿主。
bool get isDesktopPrimaryHost => PluginHostEligibility.current.allowed;
