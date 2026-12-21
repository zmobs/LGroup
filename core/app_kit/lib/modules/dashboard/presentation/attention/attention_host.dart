import 'dart:async';

import 'package:flutter/material.dart';

import '../../application/attention_delivery.dart';
import 'attention_confirm_dialog.dart';

/// 挂在主壳里的无界面宿主：队列里出现待确认事件时弹出阻塞确认框。
///
/// 队列一次只暴露一条事件，这里再按事件 id 去重，避免父组件重建时重复弹窗。
class AttentionHost extends StatefulWidget {
  const AttentionHost({super.key, required this.delivery});

  final AttentionDelivery delivery;

  @override
  State<AttentionHost> createState() => _AttentionHostState();
}

class _AttentionHostState extends State<AttentionHost> {
  String? _shownEventId;
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    widget.delivery.addListener(_maybeShow);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShow());
  }

  @override
  void didUpdateWidget(AttentionHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.delivery, widget.delivery)) {
      return;
    }
    oldWidget.delivery.removeListener(_maybeShow);
    widget.delivery.addListener(_maybeShow);
    _shownEventId = null;
    unawaited(_maybeShow());
  }

  @override
  void dispose() {
    widget.delivery.removeListener(_maybeShow);
    super.dispose();
  }

  Future<void> _maybeShow() async {
    final event = widget.delivery.current;
    if (!mounted || _dialogOpen || event == null || event.id == _shownEventId) {
      return;
    }
    _dialogOpen = true;
    _shownEventId = event.id;
    await showAttentionConfirmDialog(
      context,
      event: event,
      onAcknowledge: widget.delivery.acknowledgeCurrent,
    );
    _dialogOpen = false;
    // 确认后队列可能已推进到下一条，弹窗关闭后再显示，避免叠窗。
    unawaited(_maybeShow());
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
