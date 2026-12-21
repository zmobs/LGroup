# dobuilder_vision_core

DoBuilder 千里眼内核（纯 Dart）：观测点、指标、结果集与执行器契约。

- `ObservationPoint`：注册、采集、新鲜度与生命周期单位，输出 1..N 个指标；
- `MetricDescriptor` / `MetricSample`：指标描述与采样值，严重度由宿主统一计算；
- `ObservationSnapshot`：点级结果集；
- `ObservationExecutor`：宿主实现的具体采集入口。

不 import Flutter、不读主仓数据层；Flutter、CLI 与无头 worker 共用。
