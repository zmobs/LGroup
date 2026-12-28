import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSeverity;

import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../core/internal_reminder_api.dart';
import '../services/chat/chat_message_attention.dart';
import '../services/chat/pending_confirm_source.dart';
import '../services/chat/pending_confirm_store.dart';
import '../services/tray_service.dart';

/// 用户对确认卡的处置选择。
enum _ConfirmChoice { approve, reject, snooze }

/// 全局待确认权限补弹宿主：挂在主壳里，不依赖聊天页是否打开。
///
/// 监听 [PendingConfirmSource] 里的 [pendingConfirms]：主终端离线期间积压的
/// 确认卡会在重连/启动 `ready.pendingConfirms` 补发后弹阻塞确认框；在线期间
/// 新到的确认卡同样弹出。处置状态落盘（[PendingConfirmStore]）：稍后处理按
/// 时间重弹，已表态但未确认送达的会定期重发，直到服务端收口或重新提醒用户。
class PendingConfirmHost extends StatefulWidget {
  const PendingConfirmHost({
    super.key,
    required this.controller,
    this.dataDirectory,
  });

  final PendingConfirmSource? controller;

  /// 本机状态落盘目录；为空时只保留内存状态（测试/轻量宿主）。
  final Directory? dataDirectory;

  @override
  State<PendingConfirmHost> createState() => _PendingConfirmHostState();
}

class _PendingConfirmHostState extends State<PendingConfirmHost> {
  static const Duration _snoozeDelay = Duration(minutes: 5);
  static const Duration _retryDelay = Duration(seconds: 20);
  static const int _maxRetryAttempts = 3;

  bool _dialogOpen = false;
  bool _trayActive = false;
  Timer? _retryTimer;

  /// 最近一次同步到提醒中心的活跃待确认签名；变化时才写提醒存储。
  String _reminderSignature = '';

  late final PendingConfirmStore _store;
  late final Future<void> _storeReady;

  @override
  void initState() {
    super.initState();
    _store = PendingConfirmStore(widget.dataDirectory);
    _storeReady = _store.load();
    widget.controller?.addListener(_maybeShow);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_maybeShow()),
    );
  }

  @override
  void didUpdateWidget(PendingConfirmHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) {
      return;
    }
    oldWidget.controller?.removeListener(_maybeShow);
    widget.controller?.addListener(_maybeShow);
    unawaited(_maybeShow());
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();

  @override
  void dispose() {
    widget.controller?.removeListener(_maybeShow);
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_trayActive) {
      TrayService.instance.stopConfirmAttention();
    }
    super.dispose();
  }

  ChatMessage? _nextPending(PendingConfirmSource source) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final message in source.pendingConfirms) {
      final confirm = message.confirm;
      if (confirm == null || !confirm.isActionable) {
        continue;
      }
      // 派发前审批卡只有主终端能确认；服务端也会过滤，这里兜底。
      if (confirm.isApproval && !source.isServerOwner) {
        continue;
      }
      final entry = _store.entryFor(message.id);
      if (entry != null) {
        // 已表态：等重试/服务端收口，不再重复弹同一张卡。
        if (entry.response != null) {
          continue;
        }
        // 稍后窗口内先不打扰。
        if (entry.untilMs > now) {
          continue;
        }
      }
      return message;
    }
    return null;
  }

  void _stopTrayIfIdle() {
    if (!_trayActive) {
      return;
    }
    _trayActive = false;
    TrayService.instance.stopConfirmAttention();
  }

  /// 连接就绪后对齐本地状态，并重发尚未送达的表态。
  Future<void> _syncStoreWithPending(PendingConfirmSource source) async {
    if (!source.isConnected) {
      return;
    }
    final pendingById = <String, ChatMessage>{
      for (final message in source.pendingConfirms) message.id: message,
    };
    // 服务端权威快照里已经消失的确认卡（已处理/已过期）：清掉本地记录。
    await _store.retainOnly(pendingById.keys.toSet());
    final now = DateTime.now();
    final entries = Map<String, PendingConfirmEntry>.of(_store.entries);
    for (final item in entries.entries) {
      final id = item.key;
      final entry = item.value;
      final response = entry.response;
      if (response == null) {
        continue;
      }
      final message = pendingById[id];
      final confirm = message?.confirm;
      if (confirm == null || !confirm.isActionable) {
        continue;
      }
      if (now.millisecondsSinceEpoch < entry.untilMs) {
        continue;
      }
      if (entry.attempts >= _maxRetryAttempts) {
        // 多次重发仍未被服务端收口：清掉待送达状态，重新弹框提醒用户。
        await _store.clear(id);
        continue;
      }
      source.respondBotConfirm(confirmId: id, approved: response);
      await _store.setResponse(
        id,
        approved: response,
        retryAt: now.add(_retryDelay),
        attempts: entry.attempts + 1,
      );
    }
  }

  void _ensureRetryTimer() {
    if (_store.entries.isNotEmpty) {
      _retryTimer ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(_maybeShow()),
      );
    } else {
      _retryTimer?.cancel();
      _retryTimer = null;
    }
  }

  /// 把仍待处理的权限确认同步到提醒中心（静默写入 / 消失自动完成）。
  ///
  /// 这样即使弹窗被「稍后」收起，提醒中心「待确认」列表、侧栏与托盘角标仍能
  /// 看到还有多少权限确认需要处理；确认处理完或过期后自动收尾。
  Future<void> _syncPendingReminders(PendingConfirmSource source) async {
    final api = InternalReminders.current;
    if (api == null) {
      return;
    }
    if (!source.isConnected) {
      return;
    }
    final active = <String, InternalReminderNotice>{};
    for (final message in source.pendingConfirms) {
      final confirm = message.confirm;
      if (confirm == null || !confirm.isActionable) {
        continue;
      }
      if (confirm.isApproval && !source.isServerOwner) {
        continue;
      }
      final requester = confirm.requesterName.trim().isEmpty
          ? '有人'
          : confirm.requesterName.trim();
      final action = confirm.actionLabel.trim().isEmpty
          ? '执行本机操作'
          : confirm.actionLabel.trim();
      final target = confirm.target.trim().isEmpty
          ? '—'
          : confirm.target.trim();
      active['chat-confirm:${message.id}'] = InternalReminderNotice(
        title: '待确认权限：$requester 请求$action',
        body: '对象：$target',
        source: 'approval',
        severity: ReminderSeverity.warn,
      );
    }
    final signature = active.entries
        .map((entry) => '${entry.key}|${entry.value.title}|${entry.value.body}')
        .join('\n');
    if (signature == _reminderSignature) {
      return;
    }
    _reminderSignature = signature;
    await api.syncNotices(source: 'approval', active: active);
  }

  Future<void> _maybeShow() async {
    await _storeReady;
    if (!mounted) {
      return;
    }
    final source = widget.controller;
    if (source == null) {
      return;
    }
    await _syncStoreWithPending(source);
    await _syncPendingReminders(source);
    _ensureRetryTimer();
    if (!mounted || _dialogOpen) {
      return;
    }
    final target = _nextPending(source);
    if (target == null) {
      _stopTrayIfIdle();
      return;
    }
    final confirm = target.confirm!;
    final requester = confirm.requesterName.trim().isEmpty
        ? '有人'
        : confirm.requesterName.trim();
    final action = confirm.actionLabel.trim().isEmpty
        ? '执行本机操作'
        : confirm.actionLabel.trim();
    final targetLabel = confirm.target.trim().isEmpty
        ? '—'
        : confirm.target.trim();
    final summary = '$requester 请求$action：$targetLabel';
    TrayService.instance.flashConfirmAttention('待确认权限', summary);
    _trayActive = true;
    unawaited(ChatMessageAttention.instance.playAlert());
    AppLogger.instance.info(
      'PendingConfirm',
      '弹出待确认权限：${target.id} · $summary',
    );

    _dialogOpen = true;
    final choice = await showDialog<_ConfirmChoice>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PendingConfirmDialog(message: target),
    );
    if (!mounted) {
      return;
    }
    _dialogOpen = false;
    final now = DateTime.now();
    if (choice == _ConfirmChoice.approve || choice == _ConfirmChoice.reject) {
      final approved = choice == _ConfirmChoice.approve;
      AppLogger.instance.info(
        'PendingConfirm',
        '用户${approved ? '批准' : '拒绝'}：${target.id} · $summary',
      );
      source.respondBotConfirm(confirmId: target.id, approved: approved);
      await _store.setResponse(
        target.id,
        approved: approved,
        retryAt: now.add(_retryDelay),
        attempts: 1,
      );
    } else if (choice == _ConfirmChoice.snooze) {
      AppLogger.instance.info('PendingConfirm', '用户稍后处理：${target.id}');
      await _store.setSnooze(target.id, now.add(_snoozeDelay));
    }
    _ensureRetryTimer();
    _stopTrayIfIdle();
    unawaited(_maybeShow());
  }
}

class _PendingConfirmDialog extends StatelessWidget {
  const _PendingConfirmDialog({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final confirm = message.confirm!;
    final expiresAt = confirm.expiresAt;
    return PopScope<void>(
      canPop: false,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.shield_outlined, color: scheme.tertiary),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: Text(confirm.isApproval ? '主终端待确认' : '操作权限待确认')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              confirm.requesterName.trim().isEmpty
                  ? '有人请求执行本机操作'
                  : '${confirm.requesterName.trim()} 请求执行本机操作',
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            _DetailRow(
              label: '操作',
              value: confirm.actionLabel.trim().isEmpty
                  ? '执行本机操作'
                  : confirm.actionLabel.trim(),
            ),
            _DetailRow(
              label: '对象',
              value: confirm.target.trim().isEmpty
                  ? '—'
                  : confirm.target.trim(),
            ),
            if (expiresAt != null)
              _DetailRow(
                label: '有效期至',
                value:
                    '${expiresAt.hour.toString().padLeft(2, '0')}:'
                    '${expiresAt.minute.toString().padLeft(2, '0')}',
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_ConfirmChoice.snooze),
            child: const Text('稍后'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_ConfirmChoice.reject),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_ConfirmChoice.approve),
            child: const Text('批准'),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
