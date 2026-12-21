/// 端身份：握手帧里 `device.*` 那几项从哪来。
///
/// 同一个执行内核被两种宿主使用，只有这几项不同：
/// - worker daemon：`artifact = 'satellite'`、version 用构建标签
///   （`0.1.0+<sha7>.<yyyyMMdd>`，见 `AgentBuildInfo.label`）；
/// - 桌面主终端：`artifact = 'primary'`、version 用应用语义版本。
///
/// 不要在这里塞平台探测或构建常量：内核不该知道自己是哪个二进制。
final class RuntimeEndpointInfo {
  const RuntimeEndpointInfo({
    required this.version,
    required this.artifact,
    required this.platform,
    this.purpose = 'executor',
  });

  /// 完整版本标签，直接写进 auth 帧 `device.version`。
  final String version;

  /// `satellite` | `primary`。服务端按它归类设备档案。
  final String artifact;

  /// `windows` | `macos` | `linux`。
  final String platform;

  /// 连接用途：`executor` 才登记能力；`relay` 只做只读中继。
  final String purpose;

  RuntimeEndpointInfo copyWith({String? platform, String? purpose}) {
    return RuntimeEndpointInfo(
      version: version,
      artifact: artifact,
      platform: platform ?? this.platform,
      purpose: purpose ?? this.purpose,
    );
  }
}
