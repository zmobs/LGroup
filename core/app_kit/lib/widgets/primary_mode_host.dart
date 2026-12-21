import 'package:flutter/widgets.dart';

/// 主终端根模式宿主：进入「分身模式」时把主界面挂起而不是销毁。
///
/// 桌面主终端的文件编辑会话、工作区标签与保险箱状态都挂在 [HomeShell] 的
/// State 上；如果进入分身模式直接把它移出树，未保存编辑会随 dispose 丢失。
/// 这里用 Offstage 保留子树，同时停掉 ticker 并排除焦点，避免后台页面继续
/// 响应快捷键或被误操作。控制台叠在同一棵树的上一层。
class PrimaryModeHost extends StatelessWidget {
  const PrimaryModeHost({
    super.key,
    required this.consoleVisible,
    required this.primary,
    this.console,
  });

  /// 是否显示分身模式控制台；为 true 且 [console] 非空时主界面进入挂起态。
  final bool consoleVisible;

  /// 主终端正常界面（`HomeShell` 及其待机横幅）。
  final Widget primary;

  /// 分身模式控制台；由组合根按当前模式构造。
  final Widget? console;

  @override
  Widget build(BuildContext context) {
    final showingConsole = consoleVisible && console != null;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Offstage(
          offstage: showingConsole,
          child: TickerMode(
            enabled: !showingConsole,
            child: ExcludeFocus(excluding: showingConsole, child: primary),
          ),
        ),
        if (showingConsole) Positioned.fill(child: console!),
      ],
    );
  }
}
