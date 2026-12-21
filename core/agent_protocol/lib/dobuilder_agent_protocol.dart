/// 控制面与实例目录的共享契约。
///
/// 这里只放「worker 与主终端都必须一致」的东西：
/// - 实例目录布局与环境变量（决定 socket / 端口文件在哪）
/// - 控制面传输抽象与令牌约定
/// - 控制面客户端（主终端 UI / CLI 只认这一份）
/// - Windows toast 脚本（两端发的通知必须是同一个 AUMID）
///
/// 服务端实现（`AgentControlServer`）、聊天、能力、runtime 都在 worker 仓库，
/// 不进这个包。
library;

export 'src/control_client.dart'
    show
        AgentControlClient,
        AgentControlSubscription,
        detectSequenceGap,
        kControlProtocolVersion;
export 'src/control_endpoint.dart'
    show
        ControlEndpoint,
        LoopbackControlEndpoint,
        UnixControlEndpoint,
        controlEndpointFor,
        defaultControlMarkerPath,
        kControlPortFileName,
        kControlSocketFileName,
        kControlTokenSuffix,
        usesLoopbackControl;
export 'src/desktop_notify.dart'
    show kWindowsNotificationAppId, windowsToastScript;
export 'src/instance.dart'
    show
        AgentInstance,
        defaultConfigDirectory,
        kConfigDirEnvVar,
        kInstanceEnvVar,
        kLegacyMigrationMarker,
        kLegacyWindowsConfigDirectoryName,
        resolveAgentInstance;
