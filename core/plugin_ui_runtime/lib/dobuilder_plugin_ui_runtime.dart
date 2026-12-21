/// 插件脚本 UI 运行时协议。
///
/// 这一层只做纯 Dart 的「JS 返回值 → 组件树」解析、限额与稳定错误码；
/// Flutter 渲染在 `packages/app_kit/lib/widgets/plugin_ui`。
library;

export 'src/diff.dart';
export 'src/diagnostics.dart';
export 'src/limits.dart';
export 'src/patch.dart';
export 'src/script_ui.dart';
export 'src/tree_parser.dart';
