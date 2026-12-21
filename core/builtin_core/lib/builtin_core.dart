/// DoBuilder 内置能力的纯 Dart 实现。
///
/// 与 `capability_core` 的分工：那里放描述符 / 注册表 / 可用性 / 会话 / 渲染，
/// 这里放 `builtin.*` 真正要做的事（目前是二维码编码 + PNG 输出）。
/// daemon 的 `builtin.qr.generate` 与 Flutter 二维码插件动作都调用同一份实现。
library;

export 'src/qr_png.dart';
