/// DoBuilder 千里眼内核（纯 Dart）。
///
/// 只定义观测点、指标、结果集与执行器契约；调度、缓存、UI 与账号同步由宿主
/// 负责。内部模块 id 继续用 `dashboard`，界面叫「千里眼」。
library;

export 'src/executor.dart' show ObservationExecutor;
export 'src/metric.dart'
    show
        MetricBand,
        MetricDescriptor,
        MetricKind,
        MetricPolarity,
        MetricRole,
        MetricSample,
        Severity;
export 'src/observation_point.dart'
    show
        CachePolicy,
        CacheScope,
        ObservationCost,
        ObservationExecution,
        ObservationExposure,
        ObservationMode,
        ObservationPoint,
        ObservationResultScope,
        StalePolicy;
export 'src/snapshot.dart'
    show Freshness, ObservationSnapshot, VisionSnapshotDocument;
