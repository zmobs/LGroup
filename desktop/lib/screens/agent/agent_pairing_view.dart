import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/agent/agent_runtime.dart';
import 'package:lgroup_app_kit/services/chat/pairing_service.dart';

/// 分身端首次接入的配对视图：输入 6 位配对码（或粘贴完整配对串），换回终端凭据。
///
/// 服务器地址固定，默认预填 [kDefaultChatServerUrl]；因此日常只需要报/输 6 位
/// 数字。完整配对串仍然兼容，用来覆盖默认地址或兼容旧版主终端。
class AgentPairingView extends StatefulWidget {
  const AgentPairingView({
    super.key,
    required this.runtime,
    required this.onPaired,
  });

  final AgentRuntime runtime;

  /// 配对成功后通知壳层：重建云端页，让 [ChatPage] 走「已有凭据」分支。
  final VoidCallback onPaired;

  @override
  State<AgentPairingView> createState() => _AgentPairingViewState();
}

class _AgentPairingViewState extends State<AgentPairingView> {
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _serverUrlController = TextEditingController(
    text: kDefaultChatServerUrl,
  );
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_loadServerUrl());
  }

  @override
  void dispose() {
    _codeController.dispose();
    _serverUrlController.dispose();
    super.dispose();
  }

  /// 设置里保存过地址时覆盖默认值；否则保留同步预填的默认部署地址。
  Future<void> _loadServerUrl() async {
    final saved = await widget.runtime.settings.readServerUrl();
    if (!mounted || saved.isEmpty) {
      return;
    }
    _serverUrlController.text = saved;
    setState(() {});
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (mounted) {
        context.showAppError('剪贴板里没有可用的配对码。');
      }
      return;
    }
    final link = PairingLink.tryParse(text);
    if (link != null) {
      _serverUrlController.text = link.serverUrl;
      _codeController.text = link.code;
    } else {
      _codeController.text = text;
    }
    setState(() => _error = '');
  }

  Future<void> _pair() async {
    if (_busy) {
      return;
    }
    final raw = _codeController.text.trim();
    var link = PairingLink.tryParse(raw);
    if (link == null) {
      final code = normalizePairingCode(raw);
      if (code.isEmpty) {
        setState(() {
          _error = '配对码格式无法识别。请输入 6 位数字，或粘贴完整配对串。';
        });
        return;
      }
      final base = normalizeChatServerUrl(_serverUrlController.text);
      if (base.isEmpty) {
        setState(() {
          _error = '缺少服务器地址。请粘贴完整配对串。';
        });
        return;
      }
      link = PairingLink(serverUrl: base, code: code);
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (widget.runtime.isDaemonConsole) {
        // 控制台模式：转交 daemon 认领，UI 不碰凭据。daemon 运行中连接绑定的是
        // 启动时的身份，配对后要重启才生效——如实告诉用户，别假装已连上。
        final result = await widget.runtime.pairViaDaemon(link);
        if (!mounted) {
          return;
        }
        context.showAppMessage(
          result.restartRequired ? '配对已交给 daemon，重启常驻进程后生效' : 'daemon 已完成配对',
        );
        widget.onPaired();
      } else {
        await widget.runtime.pair(link);
        if (!mounted) {
          return;
        }
        context.showAppMessage('已绑定主终端');
        widget.onPaired();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AgentPairing',
        '设备配对失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _error = _describeError(error));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 把失败原因翻译成用户能照做的下一步。
  ///
  /// 钥匙串不可用时服务端其实已经建好了终端、配对码也已用掉，用户只会看到
  /// 「配对失败」并发现自己既配不上、码又失效了——所以这里必须说清补救路径。
  String _describeError(Object error) {
    final text = '$error';
    if (text.contains('钥匙串') || text.contains('主密钥')) {
      return '配对失败：本机钥匙串不可用，终端凭据无法加密保存。'
          '请在系统弹窗点「允许」后重启分身，再到主终端重新生成配对码。';
    }
    return '配对失败：$text';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 控制台模式下仍用同一套表单，配对串转交 daemon，不再让用户去命令行。
    final daemonConsole = widget.runtime.isDaemonConsole;
    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.pagePadding,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Icon(
                Icons.phonelink_lock_outlined,
                size: 40,
                color: scheme.outline,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                daemonConsole ? '绑定主终端（交给常驻进程）' : '绑定主终端',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                daemonConsole
                    ? '这台机器由 dobuilder-agent 常驻执行，配对串会转交给它认领，'
                          '不在本窗口保存凭据。认领后需重启常驻进程才会换到新身份；'
                          '配对码 5 分钟内有效，用一次即失效。'
                    : '在主力端的「终端」里找到这台设备（或对应的平台卡片），'
                          '点「配对」生成 6 位配对码，输入到这里即可。'
                          '配对码 5 分钟内有效，用一次即失效。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              TextField(
                controller: _serverUrlController,
                enabled: !_busy,
                maxLines: 1,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://dobuilder-chat.example.com',
                  helperText: '默认已填好；只在改部署或粘贴旧配对串时需要动',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _codeController,
                enabled: !_busy,
                maxLines: 1,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) {
                  if (_error.isNotEmpty) {
                    setState(() => _error = '');
                  }
                },
                onSubmitted: (_) => unawaited(_pair()),
                decoration: const InputDecoration(
                  labelText: '6 位配对码',
                  hintText: '123456（也可粘贴完整配对串）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_error.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _error,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pasteFromClipboard,
                    icon: const Icon(Icons.content_paste_rounded, size: 16),
                    label: const Text('粘贴'),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  FilledButton.icon(
                    onPressed: _busy ? null : _pair,
                    icon: _busy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded, size: 16),
                    label: const Text('配对'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              Text(
                '这台分身不存你的日记、工程与备份，也不需要配置大模型：'
                '任务由主终端解析后下发，这里只执行白名单里的动作。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
