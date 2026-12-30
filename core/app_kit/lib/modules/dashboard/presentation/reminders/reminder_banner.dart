import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/app_feedback.dart';
import '../../../../core/design_tokens.dart';
import '../../../../core/formatters.dart';
import '../../../../core/reminder_sources.dart';
import '../../../../models/diary_reminder.dart';
import '../../../../widgets/app_snack_bar.dart';
import '../../application/reminder_service.dart';

/// 应用内提醒横幅的自动关闭时长。
///
/// 横幅是全局提示，会浮在页面底部，不能一直挂在那里。到点提醒给
/// 60 秒，够用户看清内容并顺手处理；「每天提前提醒」每天都会来一次，
/// 给 20 秒就够。自动收起后提醒本身仍然留在首页「提醒」卡片和日记的
/// 提醒列表里，不会丢。
class BannerAutoDismiss {
  const BannerAutoDismiss._();

  /// 提醒到点。
  static const Duration due = Duration(seconds: 60);

  /// 每天提前提醒。
  static const Duration advance = Duration(seconds: 20);
}

/// 主界面底部的日记提醒提示条（浮层 SnackBar，不挤占页面布局）。
///
/// 从 [ReminderService.notices] 取第一条待展示通知，倒计时结束后
/// 自动收起；多条通知排队展示，右侧的 `+N` 表示后面还有多少条。
/// 由宿主放在页面 Stack 底部，出现/收起只覆盖不挤压内容。
class ReminderBanner extends StatelessWidget {
  const ReminderBanner({super.key, required this.service, this.onOpen});

  final ReminderService? service;

  /// 点击横幅或「查看」时回调，由外层打开对应日期的提醒弹窗。
  final ValueChanged<DiaryReminderNotice>? onOpen;

  @override
  Widget build(BuildContext context) {
    final target = service;
    if (target == null) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<bool>(
      valueListenable: appSnackBarVisible,
      builder: (context, snackBarVisible, _) {
        return ListenableBuilder(
          listenable: target,
          builder: (context, _) {
            final notices = target.notices;
            // 底部消息槽由普通提示优先占用：操作结果提示显示期间提醒横幅让位
            // 排队（通知仍留在 notices 里），提示关闭后再以完整时长展示。
            final hiddenBySnackBar = snackBarVisible;
            return AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              transitionBuilder: (child, animation) => SizeTransition(
                sizeFactor: animation,
                alignment: Alignment.bottomCenter,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: notices.isEmpty || hiddenBySnackBar
                  ? const SizedBox(key: ValueKey('diary-reminder-banner-empty'))
                  : _BannerBody(
                      key: ValueKey(notices.first.id),
                      notice: notices.first,
                      extraCount: notices.length - 1,
                      bottomOffset: 0,
                      onOpen: onOpen == null
                          ? null
                          : () => onOpen!(notices.first),
                      onDone:
                          notices.first.isSummary ||
                              notices.first.isAdvance ||
                              notices.first.reminder.isDone
                          ? null
                          : () => unawaited(
                              target.markDone(notices.first.reminder.id),
                            ),
                      onDismiss: () => target.dismissNotice(notices.first.id),
                      timeout: notices.first.isAdvance
                          ? BannerAutoDismiss.advance
                          : BannerAutoDismiss.due,
                    ),
            );
          },
        );
      },
    );
  }
}

class _BannerBody extends StatefulWidget {
  const _BannerBody({
    super.key,
    required this.notice,
    required this.extraCount,
    required this.onOpen,
    required this.onDone,
    required this.onDismiss,
    required this.timeout,
    required this.bottomOffset,
  });

  final DiaryReminderNotice notice;
  final int extraCount;
  final double bottomOffset;
  final VoidCallback? onOpen;

  /// 到点 / 通知类横幅上的「完成」；提前提醒与汇总横幅没有这个动作。
  final VoidCallback? onDone;
  final VoidCallback onDismiss;

  /// 展示多久后自动收起。
  final Duration timeout;

  @override
  State<_BannerBody> createState() => _BannerBodyState();
}

class _BannerBodyState extends State<_BannerBody> {
  Timer? _timer;
  late int _remaining = widget.timeout.inSeconds;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_remaining <= 1) {
        timer.cancel();
        widget.onDismiss();
        return;
      }
      setState(() => _remaining -= 1);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final reminder = widget.notice.reminder;
    final accent = widget.notice.isAdvance
        ? scheme.tertiary
        : (reminder.isNotice ? scheme.primary : scheme.error);
    final title = widget.notice.isSummary
        ? '信息汇总 · 有 ${widget.notice.summaryCount} 条到点'
        : reminder.isNotice
        ? '信息 · ${ReminderSenderCatalog.resolve(reminder.sender, reminder.source).displayName}'
        : widget.notice.isAdvance
        ? '提前提醒 · 还有 ${widget.notice.daysAhead} 天'
        : '定时信息 · 已到时间';
    final moment = formatDateTime(reminder.scheduledAt);

    final background = Color.alphaBlend(
      accent.withValues(alpha: dark ? 0.18 : 0.09),
      scheme.surface,
    );
    return AppSnackBarSurface(
      backgroundColor: background,
      borderColor: accent.withValues(alpha: 0.45),
      bottomOffset: widget.bottomOffset,
      onTap: widget.onOpen,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
        child: Row(
          children: [
            Icon(
              widget.notice.isAdvance
                  ? Icons.alarm_rounded
                  : Icons.notifications_active_rounded,
              size: 19,
              color: accent,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.body,
                            fontWeight: FontWeight.w700,
                            color: accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        moment,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 1),
                  Text(
                    widget.notice.reminder.message,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '$_remaining 秒后自动关闭',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.extraCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppRadii.xs),
                ),
                child: Text(
                  '+${widget.extraCount}',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
            ],
            if (widget.onOpen != null) ...[
              const SizedBox(width: 4),
              TextButton(
                onPressed: widget.onOpen,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  textStyle: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('查看'),
              ),
            ],
            if (widget.onDone != null) ...[
              const SizedBox(width: 2),
              TextButton(
                onPressed: widget.onDone,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  textStyle: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('完成'),
              ),
            ],
            IconButton(
              tooltip: '关闭信息横幅',
              onPressed: widget.onDismiss,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              icon: Icon(
                Icons.close_rounded,
                size: 17,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
