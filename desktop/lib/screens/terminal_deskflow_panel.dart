import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/deskflow/deskflow_lan_service.dart';

/// 主端向分身派发 client 启动/停止；返回 null 表示已下发，返回字符串表示失败原因。
typedef DeskflowClientDispatch = Future<String?> Function(
  DeskflowPeer peer,
  String remoteHost,
  bool enabled,
);

/// 打开主端「键鼠共享」面板。
///
/// 只负责选分身与起停 server；分身 client 由 [onDispatch] 派发启动。
Future<void> showDeskflowShareDialog(
  BuildContext context, {
  required DeskflowLanService service,
  required List<DeskflowPeer> peers,
  required DeskflowClientDispatch onDispatch,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _DeskflowShareDialog(
      service: service,
      peers: peers,
      onDispatch: onDispatch,
    ),
  );
}

class _DeskflowShareDialog extends StatefulWidget {
  const _DeskflowShareDialog({
    required this.service,
    required this.peers,
    required this.onDispatch,
  });

  final DeskflowLanService service;
  final List<DeskflowPeer> peers;
  final DeskflowClientDispatch onDispatch;

  @override
  State<_DeskflowShareDialog> createState() => _DeskflowShareDialogState();
}

class _DeskflowShareDialogState extends State<_DeskflowShareDialog> {
  static const List<String> _directions = <String>['右', '上', '左', '下'];

  late final Set<String> _selected = <String>{
    for (final peer in widget.peers.take(DeskflowLanService.maxPeers))
      peer.slotId,
  };
  bool _busy = false;
  String _error = '';

  DeskflowLanService get _service => widget.service;

  List<DeskflowPeer> get _selectedPeers => <DeskflowPeer>[
    for (final peer in widget.peers)
      if (_selected.contains(peer.slotId)) peer,
  ];

  Future<void> _start() async {
    final peers = _selectedPeers;
    if (peers.isEmpty) {
      setState(() => _error = '请至少选择一台在线分身');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final remoteHost = await _service.resolveLocalHostFor(peers);
      if (remoteHost == null) {
        if (mounted) {
          setState(() => _error = '找不到与分身同网段的本机地址；请确认在同一局域网');
        }
        return;
      }
      final offSubnet = <String>[
        for (final peer in peers)
          if (!DeskflowLanService.sameSubnet24(peer.ip, remoteHost)) peer.label,
      ];
      if (offSubnet.isNotEmpty) {
        if (mounted) {
          setState(() => _error = '这些分身不在主端同一网段：${offSubnet.join('、')}');
        }
        return;
      }
      await _service.startServer(peers);
      final failures = <String>[];
      for (final peer in peers) {
        final failure = await widget.onDispatch(peer, remoteHost, true);
        if (failure != null) {
          failures.add('${peer.label}：$failure');
        }
      }
      if (mounted && failures.isNotEmpty) {
        setState(() {
          _error = '主控已开启，但部分分身未下发：${failures.join('；')}';
        });
      }
    } on DeskflowLanException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '启动失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _stop() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final peers = _service.activePeers;
    try {
      await _service.stopServer();
      for (final peer in peers) {
        await widget.onDispatch(peer, '', false);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _toggle(DeskflowPeer peer, bool selected) {
    setState(() {
      if (selected) {
        if (_selected.length >= DeskflowLanService.maxPeers) {
          _error = '最多同时接入 ${DeskflowLanService.maxPeers} 台分身';
          return;
        }
        _selected.add(peer.slotId);
      } else {
        _selected.remove(peer.slotId);
      }
      _error = '';
    });
  }

  String get _platformHint {
    if (Platform.isWindows) {
      return 'Windows：若分身连不上，检查防火墙是否放行 TCP 24800（私网）。';
    }
    if (Platform.isMacOS) {
      return 'macOS：双方都要在「隐私与安全性」授予 Deskflow 辅助功能与输入监控。';
    }
    return 'Linux：X11 可用；Wayland 下输入注入可能受限。';
  }

  Future<void> _showDiagnostics() async {
    final peers = _service.isServerRunning
        ? _service.activePeers
        : _selectedPeers;
    final host = await _service.resolveLocalHostFor(peers);
    final listening = await _service.isPortListening();
    final lines = <String>[
      '主端地址：${host ?? '未找到与分身同网段的本机 IPv4'}',
      '接入分身：${peers.isEmpty ? '未选择' : peers.map((peer) => '${peer.label}（${peer.screenName}）').join('、')}',
      '24800 端口：${listening ? '已监听' : '未监听'}',
      '服务端配置：${_service.serverConfigPath}',
      'Links 配置：${_service.linksConfigPath}',
      if (_service.lastLog.isNotEmpty) 'Deskflow 日志尾部：\n${_service.lastLog}',
      '',
      _platformHint,
    ];
    if (!mounted) {
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('键鼠共享诊断'),
        content: SizedBox(
          width: 440,
          child: SelectableText(
            lines.join('\n'),
            style: AppTextStyles.small(scheme).copyWith(height: 1.6),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final running = _service.isServerRunning;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.xl,
                AppSpacing.xxl,
                AppSpacing.md,
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.keyboard_alt_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text('键鼠共享', style: AppTextStyles.cardTitle(scheme)),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      '主端作为主控（server），只用本机键盘鼠标控制已接入的分身；'
                      '开启后会把被控启动任务下发给勾选的分身。'
                      '分身需在设置里打开「允许主端键鼠接管」，且两台设备在同一局域网。',
                      style: AppTextStyles.small(scheme).copyWith(height: 1.5),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    if (running) ...<Widget>[
                      Container(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        decoration: BoxDecoration(
                          color: AppColors.success(scheme)
                              .withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(AppRadii.sm),
                          border: Border.all(
                            color: AppColors.success(scheme)
                                .withValues(alpha: 0.35),
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 16,
                              color: AppColors.success(scheme),
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                '主控已开启：鼠标移出本机屏幕边缘进入分身；'
                                'Ctrl+Alt+← 回到本机。',
                                style: AppTextStyles.small(scheme).copyWith(
                                  height: 1.45,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      for (
                        var i = 0;
                        i < _service.activePeers.length &&
                            i < _directions.length;
                        i++
                      )
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xxs),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.desktop_windows_outlined,
                                size: 14,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: AppSpacing.xs),
                              Expanded(
                                child: Text(
                                  '${_service.activePeers[i].label} · '
                                  '屏幕名 ${_service.activePeers[i].screenName} · '
                                  '本机${_directions[i]}侧',
                                  style: AppTextStyles.small(scheme),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '被控启动任务已下发；分身未打开允许开关时会在任务中心显示失败。',
                        style: AppTextStyles.small(scheme)
                            .copyWith(height: 1.45),
                      ),
                    ] else ...<Widget>[
                      for (var i = 0; i < widget.peers.length; i++)
                        _PeerTile(
                          peer: widget.peers[i],
                          selected: _selected.contains(widget.peers[i].slotId),
                          direction: _directionFor(widget.peers[i]),
                          onChanged: _busy
                              ? null
                              : (value) =>
                                    _toggle(widget.peers[i], value ?? false),
                        ),
                    ],
                    if (_error.isNotEmpty) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        _error,
                        style: AppTextStyles.small(scheme)
                            .copyWith(color: scheme.error),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.sm),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xxl,
                AppSpacing.sm,
                AppSpacing.xxl,
                AppSpacing.lg,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () => unawaited(_showDiagnostics()),
                    child: const Text('诊断'),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  if (running)
                    FilledButton(
                      onPressed: _busy ? null : () => unawaited(_stop()),
                      child: const Text('停止共享'),
                    )
                  else
                    FilledButton(
                      onPressed: _busy ? null : () => unawaited(_start()),
                      child: const Text('开始共享'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 当前选中的顺序决定方位；未选中返回空串。
  String _directionFor(DeskflowPeer peer) {
    final index = _selectedPeers.indexWhere(
      (item) => item.slotId == peer.slotId,
    );
    if (index < 0 || index >= _directions.length) {
      return '';
    }
    return _directions[index];
  }
}

class _PeerTile extends StatelessWidget {
  const _PeerTile({
    required this.peer,
    required this.selected,
    required this.direction,
    required this.onChanged,
  });

  final DeskflowPeer peer;
  final bool selected;
  final String direction;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CheckboxListTile(
      value: selected,
      onChanged: onChanged,
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(peer.label, style: AppTextStyles.body(scheme)),
      subtitle: Text(
        selected && direction.isNotEmpty
            ? '屏幕名 ${peer.screenName} · 本机$direction侧'
            : '屏幕名 ${peer.screenName}',
        style: AppTextStyles.small(scheme),
      ),
    );
  }
}
