/// LGroup 分身版本巡检内核（纯 Dart）。
///
/// 这一层是「分身跑的是不是最新产物」的事实来源：产物索引客户端、版本比对口径、
/// 主终端凭据解析与 `dobuilder-version` CLI。主终端终端页与 CLI 共用同一份实现，
/// 避免界面与脚本各说各话。
///
/// 设计取舍：
/// - 不 import Flutter、不读主力端数据层，CLI 可 `dart compile exe` 单文件分发；
/// - 只比 commit SHA，不判断「落后/超前」（设备可能跑着更新的本地构建）；
/// - 只调用服务端现有接口：`/api/terminals/slots` 与 `/api/artifacts/latest`。
library;

export 'src/artifact.dart'
    show
        PlatformArtifacts,
        SatelliteArtifact,
        buildDateOf,
        buildDriftHint,
        runningCommitOf;
export 'src/artifact_index_client.dart'
    show ArtifactIndexException, ArtifactIndexService;
export 'src/git_reference.dart' show resolveGitHead;
export 'src/credentials.dart'
    show
        ResolvedSatelliteCredentials,
        SatelliteCredentialException,
        defaultRootDirectory,
        kEnvDataDirectory,
        kEnvServerUrl,
        kEnvTerminalId,
        kEnvTerminalRoom,
        kEnvTerminalToken,
        resolveDataDirectory,
        resolveSatelliteCredentials;
export 'src/device.dart' show SatelliteDevice;
export 'src/expected_artifact.dart'
    show
        ExpectedArtifact,
        ExpectedArtifactCheck,
        ExpectedArtifactState,
        checkExpectedArtifact,
        mergeExpectedArtifactExtra;
export 'src/install_command.dart'
    show buildInstallCommand, buildJoinCommand, kInstallCommandPlatforms;
export 'src/secret_unprotect.dart'
    show SecretUnprotectException, unprotectSecretValue;
export 'src/version_cli.dart'
    show
        exitCredentials,
        exitDrift,
        exitOk,
        exitRemote,
        exitStatusUnavailable,
        exitUsage,
        runVersionCli;
export 'src/version_report.dart'
    show
        ArtifactCandidate,
        DeviceVersionCheck,
        PlatformVersionRollup,
        SatelliteVersionEntry,
        SatelliteVersionReport,
        SatelliteVersionState,
        latestArtifactForPlatform,
        resolveDeviceDrift,
        resolvePlatformDrift,
        rollupPlatformVersions;
export 'src/version_service.dart'
    show SatelliteRequestException, SatelliteVersionService;
