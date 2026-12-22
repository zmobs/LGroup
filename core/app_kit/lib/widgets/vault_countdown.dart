import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/vault/vault_cli_usage.dart';

/// 保险箱分享的秒级倒计时文本；到期后显示 [expiredText]。
class VaultCountdownText extends StatefulWidget {
  const VaultCountdownText({
    super.key,
    required this.expiresAt,
    this.prefix = '剩余 ',
    this.expiredText = '已过期',
    this.style,
    this.expiredStyle,
  });

  final DateTime expiresAt;
  final String prefix;
  final String expiredText;
  final TextStyle? style;
  final TextStyle? expiredStyle;

  @override
  State<VaultCountdownText> createState() => _VaultCountdownTextState();
}

class _VaultCountdownTextState extends State<VaultCountdownText> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.expiresAt.difference(DateTime.now());
    final expired = remaining.inSeconds <= 0;
    return Text(
      expired
          ? widget.expiredText
          : '${widget.prefix}${formatVaultRemaining(remaining)}',
      style: expired ? (widget.expiredStyle ?? widget.style) : widget.style,
    );
  }
}
