/// 全局快捷键语义的唯一入口：页面不要再各自手写 `CallbackShortcuts` +
/// `SingleActivator` 样板，统一调用本文件的 helper。要调整某个键位只改这里。
///
/// 既定语义见 `doc/ui-conventions.md` §4.6：
/// - Ctrl+S 保存（异步、不阻塞焦点）
/// - Esc 关闭 / 返回
///
/// 新增全局快捷键时，先在此登记一个 helper，再在文档补一行说明，避免键位散配、
/// 相互覆盖。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 把 [child] 包上「Ctrl+S 保存」快捷键：按下即 [unawaited] 触发 [onSave]。
///
/// 保存是异步的，这里刻意不 `await`——焦点仍留在编辑区，保存结果由 [onSave]
/// 自行通过反馈提示给出。
Widget saveShortcut({
  required Widget child,
  required Future<void> Function() onSave,
}) {
  return CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
          unawaited(onSave()),
    },
    child: child,
  );
}

/// 把 [child] 包上「Esc」快捷键：按下触发 [onEscape]（例如关闭面板或返回上一页）。
Widget escapeShortcut({required Widget child, required VoidCallback onEscape}) {
  return CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): onEscape},
    child: child,
  );
}

/// 把 [child] 包上「Ctrl+O 打开文件」快捷键。///
/// 打开动作是异步的（文件选择器 / 路径探测），这里不 `await`，由 `onOpenFile`
/// 自己负责打开后的跳转与提示。
Widget openFileShortcut({
  required Widget child,
  required Future<void> Function() onOpenFile,
}) {
  return CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyO, control: true): () =>
          unawaited(onOpenFile()),
    },
    child: child,
  );
}

/// 把 [child] 包上「Ctrl+PageUp / Ctrl+PageDown」翻页快捷键。
///
/// 用于有分页的编辑区（日记按页浏览），不占用输入框的常规按键。
Widget pageSwitchShortcut({
  required Widget child,
  required VoidCallback onPrevious,
  required VoidCallback onNext,
}) {
  return CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.pageUp, control: true):
          onPrevious,
      const SingleActivator(LogicalKeyboardKey.pageDown, control: true): onNext,
    },
    child: child,
  );
}
