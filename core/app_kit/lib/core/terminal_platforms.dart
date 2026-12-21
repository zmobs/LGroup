import 'dart:io';

import 'app_artifact.dart';

/// 终端角色：同一套 DoBuilder 代码在不同平台上的身份。
///
/// 「终端」指跑着 DoBuilder 的一个实例：主终端持有全部用户数据，分身只接
/// 云端下发的任务。角色由构建产物决定，运行期不能互换（见 `app_artifact.dart`）。
///
/// 注意与「终端名额」（`TerminalSlot`，云端聊天室里一台已配对设备）区分：
/// 一个是产物形态，一个是某台具体设备。
enum TerminalRole {
  primary('primary', '主终端'),
  satellite('satellite', '分身');

  const TerminalRole(this.id, this.label);

  /// 稳定标识，同时对应 `AppArtifact` 的 primary / satellite。
  final String id;

  /// 界面文案，所有入口共用。
  final String label;
}

/// 一个插件 / 动作声明的终端兼容性。
///
/// [roles] 与 [platforms] 是两条独立的限制：空集合表示该维度不限制。
/// 例如「启动项管理」只声明 `platforms: {windows}`，表示主终端 / 分身都可以，
/// 但只能在 Windows 上执行；「大模型请求」只声明 `roles: {primary}`，表示
/// 不限平台，但只能在主终端出现。不要用一个平台反推角色：Windows 目前同时
/// 是主终端，但两者是不同概念。
class TerminalCompatibility {
  const TerminalCompatibility({
    this.roles = const <TerminalRole>{},
    this.platforms = const <String>{},
  });

  final Set<TerminalRole> roles;

  /// 平台 id，与 [TerminalPlatform.id] 一致（windows / macos / linux）。
  final Set<String> platforms;

  bool get isUnrestricted => roles.isEmpty && platforms.isEmpty;

  bool supports(TerminalRole role, String? platformId) {
    if (roles.isNotEmpty && !roles.contains(role)) {
      return false;
    }
    if (platforms.isNotEmpty &&
        (platformId == null || !platforms.contains(platformId))) {
      return false;
    }
    return true;
  }
}

/// 某个平台上产物的就绪状态。
enum TerminalPlatformStatus {
  ready('已支持'),
  planned('计划中');

  const TerminalPlatformStatus(this.label);

  final String label;
}

/// 一个「平台 × 产物角色」的组合，终端页只展示平台名与实例。
///
/// 平台能力不在这里单独写文案：能力的唯一来源是 `packages/capability_core`
/// （对外叫 cube，见 `doc/capability-module-plan.md`），平台差异由能力 spec 的
/// `platforms` 字段表达。这里只保留「哪个平台、什么角色、是否已支持」。
class TerminalPlatform {
  const TerminalPlatform({
    required this.id,
    required this.label,
    required this.role,
    required this.status,
    this.satelliteStatus,
  });

  /// 稳定标识；新增平台时与服务端 `server/src/platforms.ts` 的 id 对齐。
  final String id;

  /// 平台名：Windows / macOS / Linux / 鸿蒙。
  final String label;

  /// 这个平台作为目录主身份的角色（[role] 与 [status] 描述的是这个身份）。
  final TerminalRole role;

  final TerminalPlatformStatus status;

  /// 这个平台作为「分身平台」的就绪状态；null 表示不提供分身入口。
  ///
  /// 与 [role]/[status] 分开：Windows 既是已支持的主终端，也是已支持的分身
  /// 平台（只出无头 worker，不出 Flutter 分身 UI），单一 [role] 表达不了。
  /// 终端页按 [kPrimaryTerminalPlatforms] 与 [kSatelliteTerminalPlatforms]
  /// 分成上下两段，[role] 仍供应用 / 插件的角色兼容标签使用，含义不变。
  final TerminalPlatformStatus? satelliteStatus;
}

/// 终端平台目录：本项目能跑在哪些平台上、在那里是什么角色。
///
/// 主终端支持 Windows 与鸿蒙：Windows 持有本机数据与全部导航，鸿蒙是只做云端
/// 模块的第二台主终端（`harmony_primary/`），两台可同时在线并由控制权租约交替
/// 持有解析与派发权。分身支持 macOS / Linux / Windows：macOS 出 DoBuilder
/// Agent.app + worker，Linux 出 worker，Windows 只出无头 worker（主终端分身
/// 模式内置同一份 `worker/windows`）；三者共用同一套配对目录。终端页的顺序
/// 不读这里的定义顺序：
/// [kPrimaryTerminalPlatforms] 取主终端，[kSatelliteTerminalPlatforms] 按
/// macOS → Linux → Windows 排列。
///
/// 新增或调整平台时同步三处，否则会各说各话：
/// - `lib/core/agent_platforms.dart`（分身配对的白名单，与服务端同构）；
/// - `server/src/platforms.ts`（服务端最终校验）；
/// - `dobuilder-agent-worker` 仓库的 `tool/build_agent_*.sh` 与 `agent/deploy/`（分身产物与安装脚本）。
const List<TerminalPlatform> kTerminalPlatforms = <TerminalPlatform>[
  TerminalPlatform(
    id: 'windows',
    label: 'Windows',
    role: TerminalRole.primary,
    status: TerminalPlatformStatus.ready,
    satelliteStatus: TerminalPlatformStatus.ready,
  ),
  TerminalPlatform(
    id: 'macos',
    label: 'macOS',
    role: TerminalRole.satellite,
    status: TerminalPlatformStatus.ready,
    satelliteStatus: TerminalPlatformStatus.ready,
  ),
  TerminalPlatform(
    id: 'linux',
    label: 'Linux',
    role: TerminalRole.satellite,
    status: TerminalPlatformStatus.ready,
    satelliteStatus: TerminalPlatformStatus.ready,
  ),
  TerminalPlatform(
    id: 'harmonyos',
    label: '鸿蒙',
    role: TerminalRole.primary,
    status: TerminalPlatformStatus.ready,
  ),
];

/// 终端页上半段的「主终端平台」：按产物固定就是 role 为 [TerminalRole.primary]
/// 的平台（当前是 Windows 与鸿蒙）。
List<TerminalPlatform> get kPrimaryTerminalPlatforms => kTerminalPlatforms
    .where((platform) => platform.role == TerminalRole.primary)
    .toList(growable: false);

/// 终端页下半段「分身平台」的展示顺序。
///
/// 不用 [kTerminalPlatforms] 的定义顺序：Windows 定义在最前（因为它是主终端），
/// 但作为分身平台要排在 macOS / Linux 之后。这里显式给出 id 顺序，避免一边是
/// 主终端、一边又被排到分身列表首位。
const List<String> _kSatellitePlatformOrder = <String>[
  'macos',
  'linux',
  'windows',
];

/// 终端页下半段的「分身平台」：按 [_kSatellitePlatformOrder] 顺序返回
/// 声明了 [TerminalPlatform.satelliteStatus] 的平台。
List<TerminalPlatform> get kSatelliteTerminalPlatforms {
  final result = <TerminalPlatform>[];
  for (final id in _kSatellitePlatformOrder) {
    final platform = terminalPlatformById(id);
    if (platform != null && platform.satelliteStatus != null) {
      result.add(platform);
    }
  }
  return List<TerminalPlatform>.unmodifiable(result);
}

/// 主终端平台的 id（目录里 role 为 [TerminalRole.primary] 的那一项）。
///
/// 主终端名额在引导期（`auth.ts` 的 `ensureBootstrapSlot`）与存量回填
/// （`0006_terminal_slots.sql`）里 platform 写死空串，且名额编辑只允许改名、
/// 没有补平台的入口。展示归组时若照原名串分组，这台唯一在线的主终端会掉进
/// 「未指定平台」。主终端按产物固定就是 [primaryPlatformId] 所在平台，
/// 因此展示层用它兜底，写回仍保留服务端原值（见 `TerminalSlot.groupingPlatform`）。
String get primaryPlatformId => kTerminalPlatforms
    .firstWhere((platform) => platform.role == TerminalRole.primary)
    .id;

/// 名额在「终端平台」页归组时使用的平台 id。
///
/// 只修正展示口径，不改 [TerminalSlot.platform] 原值：空平台的主终端名额归到
/// [primaryPlatformId]，其余（含目录外的旧分身平台）原样返回，交给页面合成
/// 「未指定平台」卡片，不静默丢弃。绝不能把兜底值用在写回路径上——主终端平台
/// 在分身平台目录里是 pending，写回服务端 `readPlatform` 校验会被拒。
String groupingPlatformFor({
  required bool isPrimary,
  required String platform,
}) {
  final trimmed = platform.trim();
  if (trimmed.isEmpty && isPrimary) {
    return primaryPlatformId;
  }
  return trimmed;
}

/// 平台是否属于移动主终端族（鸿蒙 / Android / iOS）。
///
/// 与服务端 `primaryKindForPlatform`（`server/src/shared.ts`）同一份口径：
/// 平台决定类别，客户端不能自选，旧服务端缺少 `primaryKind` 时用它兜底。
bool isMobilePrimaryPlatform(String platformId) {
  switch (platformId.trim().toLowerCase()) {
    case 'harmonyos':
    case 'harmony':
    case 'android':
    case 'ios':
      return true;
    default:
      return false;
  }
}

/// 按 id 查终端平台；未知 id 返回 null。
TerminalPlatform? terminalPlatformById(String id) {
  final target = id.trim();
  for (final platform in kTerminalPlatforms) {
    if (platform.id == target) {
      return platform;
    }
  }
  return null;
}

/// 当前进程所在系统的终端平台；系统不在目录里时返回 null。
///
/// 只用于设置页标「本机」，不影响任何构建或校验逻辑。
TerminalPlatform? currentTerminalPlatform() {
  final id = Platform.isWindows
      ? 'windows'
      : Platform.isMacOS
      ? 'macos'
      : Platform.isLinux
      ? 'linux'
      : null;
  return id == null ? null : terminalPlatformById(id);
}

/// 当前进程的终端角色；由构建产物决定，运行期不变。
TerminalRole currentTerminalRole() => kAppArtifact == AppArtifact.satellite
    ? TerminalRole.satellite
    : TerminalRole.primary;

/// 应用目录声明的平台键 → 终端平台。
///
/// 应用只声明 `win_64` 与 `mac_64`（见 `AppPlatforms`），映射在这里维护一份，
/// 应用页标注终端兼容性、测试校验覆盖关系都复用它。
TerminalPlatform? terminalPlatformForAppPlatform(String platformKey) {
  return switch (platformKey) {
    'win_64' => terminalPlatformById('windows'),
    'mac_64' => terminalPlatformById('macos'),
    _ => null,
  };
}
