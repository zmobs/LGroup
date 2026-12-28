/// 构建产物类型：同一个仓库打出的两种程序。
///
/// - [primary]：带数据的主力端，持有数据目录、密码库、备份与全部导航；
/// - [satellite]：不持主力端数据的后台分身端，按运行时装配备的能力执行云端
///   任务（任务、应用、插件、提醒、本机通知；后续由 RuntimeEngine 统一）。
///   本机工程页只在本地界面开放，不进远程派发白名单。
///
/// 边界在构建期定死：产物类型由编译常量决定，运行期改不了，也不做角色
/// 互换。详见 `doc/dual-artifact-design.md`。
enum AppArtifact {
  primary('primary', '主力端'),
  satellite('satellite', '分身端');

  const AppArtifact(this.id, this.label);

  /// 编译常量与设备档案里用的稳定标识。
  final String id;

  /// 界面与日志里的中文名。
  final String label;
}

/// 编译期注入的产物标识，默认主力端：
///
/// ```bash
/// flutter build macos -t lib/main_agent.dart \
///   --dart-define=DOBUILDER_ARTIFACT=satellite
/// ```
const String _artifactName = String.fromEnvironment(
  'DOBUILDER_ARTIFACT',
  defaultValue: 'primary',
);

/// 当前进程属于哪种产物。
AppArtifact get kAppArtifact => _artifactName == AppArtifact.satellite.id
    ? AppArtifact.satellite
    : AppArtifact.primary;

/// 是否分身端。装配层用它决定要不要装数据服务。
bool get isSatelliteArtifact => kAppArtifact == AppArtifact.satellite;
