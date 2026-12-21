import 'package:flutter/widgets.dart';

import '../core/workspace_layout.dart';

/// 让页面内的文件打开入口可以复用主界面的标签工作区。
class WorkspaceScope extends InheritedNotifier<WorkspaceController> {
  const WorkspaceScope({
    super.key,
    required WorkspaceController controller,
    required super.child,
  }) : super(notifier: controller);

  static WorkspaceController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<WorkspaceScope>()
        ?.notifier;
  }
}
