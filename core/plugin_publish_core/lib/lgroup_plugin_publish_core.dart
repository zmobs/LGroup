/// LGroup 插件发布内核（纯 Dart）。
///
/// 默认路径：本地打包（平台无关 zip）→ 市场登记 → 上传 → 上架，不依赖 GitHub。
/// GitHub 仓库 / Release / Actions 仅作为原生构建插件的可选路径保留。
/// 本包只做打包、市场 API、Release 校验与发布编排，不做 UI、不 import Flutter。
library;

export 'src/cli.dart'
    show
        exitAuth,
        exitBuild,
        exitMarketConflict,
        exitNetwork,
        exitNotFound,
        exitOk,
        exitPluginInvalid,
        exitReleaseInvalid,
        exitUnexpected,
        exitUsage,
        runPluginPublishCli;
export 'src/config.dart'
    show
        PublishConfig,
        defaultGitHubApiBase,
        defaultMarketServerUrl,
        normalizeServerUrl;
export 'src/errors.dart'
    show GitException, GitHubException, MarketException, PluginPublishException;
export 'src/git_repository.dart' show GitApi, GitRepository;
export 'src/github_client.dart' show GitHubApi, GitHubClient;
export 'src/market_client.dart' show MarketApi, MarketClient;
export 'src/market_session.dart'
    show MarketSession, MarketSessionManager, MarketSessionStore;
export 'src/models.dart'
    show
        GitHubReleaseInfo,
        GitHubRepoInfo,
        MarketArtifactInfo,
        MarketPluginDetail,
        MarketPluginSummary,
        MarketResolveInfo,
        MarketSyncInfo,
        ReleaseAssetInfo,
        ReleaseVerification,
        WorkflowRunInfo;
export 'src/plugin_pack.dart'
    show PluginPackResult, packPluginPackage, packSha256Sidecar, zipFileNames;
export 'src/plugin_package.dart' show PluginPackageInfo, loadPluginPackage;
export 'src/plugin_smoke.dart'
    show encodePluginZip, runMarketSmoke;
export 'src/plugin_test.dart'
    show
        PluginTestReport,
        kPluginBuiltinUiActions,
        runPluginTestSuite,
        scanPluginDeclarationIssues;
export 'src/plugin_push.dart'
    show PushOutcome, normalizeRepo, pushPluginDirectory;
export 'src/plugin_repo_registry.dart'
    show PluginRepoRecord, PluginRepoRegistry;
export 'src/plugin_scaffold.dart' show ScaffoldResult, initPluginDirectory;
export 'src/publish_broker_endpoint.dart' show PublishBrokerEndpoint;
export 'src/script_ui_check.dart' show checkScriptUiRender;
export 'src/publisher.dart'
    show
        LocalShipOutcome,
        DoctorCheck,
        DoctorReport,
        PluginPublisher,
        PluginStatus,
        PublishOutcome,
        ReleaseOutcome,
        ShipOutcome;
export 'src/release_verifier.dart' show AssetFetcher, verifyRelease;
export 'src/sdk_assets_writer.dart'
    show PluginSdkAssetsResult, writePluginSdkAssets, writeRepositorySdkAssets;
