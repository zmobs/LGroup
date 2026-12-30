import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import 'capability_doc_dialog.dart';

/// 读取 daemon 能力清单。
typedef AgentCapabilityLoader = Future<List<Map<String, dynamic>>> Function();

/// 读取 daemon 的 canonical 能力目录（完整 spec + 可用性），用于导出文档。
typedef AgentCapabilityCatalogLoader =
    Future<List<Map<String, dynamic>>> Function();

/// 调用 daemon 的一个能力；写操作必须带 `confirmed: true`。
typedef AgentCapabilityInvoker = Future<Map<String, dynamic>> Function(
  String id, {
  Map<String, dynamic> args,
  bool confirmed,
});

/// 控制台里的「本机能力」面板：列出 daemon 实际注册的能力并允许直接调用。
///
/// 面板只负责展示与收集参数；写操作会先走一次应用内确认，再带 `confirmed`
/// 交给 daemon 执行——daemon 侧对未确认的写能力一律拒绝。
Future<void> showAgentCapabilityDialog(
  BuildContext context, {
  required AgentCapabilityLoader load,
  required AgentCapabilityInvoker invoke,
  AgentCapabilityCatalogLoader? loadCatalog,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AgentCapabilityDialog(
      load: load,
      invoke: invoke,
      loadCatalog: loadCatalog,
    ),
  );
}

class _AgentCapabilityDialog extends StatefulWidget {
  const _AgentCapabilityDialog({
    required this.load,
    required this.invoke,
    this.loadCatalog,
  });

  final AgentCapabilityLoader load;
  final AgentCapabilityInvoker invoke;
  final AgentCapabilityCatalogLoader? loadCatalog;

  @override
  State<_AgentCapabilityDialog> createState() => _AgentCapabilityDialogState();
}

class _AgentCapabilityDialogState extends State<_AgentCapabilityDialog> {
  List<Map<String, dynamic>> _items = const <Map<String, dynamic>>[];
  bool _loading = true;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final items = await widget.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  Future<void> _openDocs() async {
    final loadCatalog = widget.loadCatalog;
    if (loadCatalog == null) {
      return;
    }
    try {
      final catalog = await loadCatalog();
      if (!mounted) {
        return;
      }
      if (catalog.isEmpty) {
        context.showAppError('daemon 没有上报能力目录，暂时无法导出文档');
        return;
      }
      await showCapabilityDocDialog(context, catalog: catalog);
    } catch (error) {
      if (!mounted) {
        return;
      }
      context.showAppError('读取能力目录失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('本机能力'),
      content: SizedBox(
        width: 640,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                child: Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                ),
              )
            : _error.isNotEmpty
            ? Text('读取能力失败：$_error', style: TextStyle(color: scheme.error))
            : _items.isEmpty
            ? Text(
                'daemon 还没有注册任何能力。',
                style: TextStyle(color: scheme.onSurfaceVariant),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView(
                  shrinkWrap: true,
                  children: <Widget>[
                    for (final item in _items)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('${item['id'] ?? ''}'),
                        subtitle: Text(
                          <String>[
                            if (item['write'] == true) '[写操作]',
                            '${item['description'] ?? ''}',
                          ].join(' '),
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            height: 1.4,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: TextButton(
                          onPressed: () => unawaited(_invoke(item)),
                          child: const Text('调用'),
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        if (widget.loadCatalog != null)
          TextButton.icon(
            onPressed: _loading ? null : () => unawaited(_openDocs()),
            icon: const Icon(Icons.description_outlined, size: 16),
            label: const Text('导出文档'),
          ),
        TextButton.icon(
          onPressed: _loading ? null : () => unawaited(_reload()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Future<void> _invoke(Map<String, dynamic> spec) async {
    final id = '${spec['id'] ?? ''}';
    if (id.isEmpty) {
      return;
    }
    final rawArgs = await _askArgs(id);
    if (rawArgs == null || !mounted) {
      return;
    }
    Map<String, dynamic> args;
    try {
      final decoded = rawArgs.trim().isEmpty
          ? <String, dynamic>{}
          : jsonDecode(rawArgs);
      if (decoded is! Map) {
        throw const FormatException('参数必须是 JSON 对象');
      }
      args = Map<String, dynamic>.from(decoded);
    } on FormatException catch (error) {
      await _showMessage('参数不合法', '$error');
      return;
    }

    if (!mounted) {
      return;
    }
    final isWrite = spec['write'] == true;
    if (isWrite) {
      final confirmed = await showAppConfirm(
        context,
        title: '调用 $id',
        message: '这是写操作，会改动这台设备的状态。确认继续？',
        actionLabel: '调用',
      );
      if (!confirmed || !mounted) {
        return;
      }
    }
    try {
      final result = await widget.invoke(id, args: args, confirmed: isWrite);
      await _showMessage(
        '调用结果 · $id',
        const JsonEncoder.withIndent('  ').convert(result),
      );
    } catch (error) {
      await _showMessage('调用失败 · $id', '$error');
    }
  }

  Future<String?> _askArgs(String id) {
    return showDialog<String>(
      context: context,
      builder: (_) => _ArgsDialog(title: '参数 · $id'),
    );
  }

  Future<void> _showMessage(String title, String body) {
    if (!mounted) {
      return Future<void>.value();
    }
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: SelectableText(
              body,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: AppTextSizes.body,
              ),
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}

/// 参数输入框；自己持有并释放 controller，避免对话框退场动画期间被提前 dispose。
class _ArgsDialog extends StatefulWidget {
  const _ArgsDialog({required this.title});

  final String title;

  @override
  State<_ArgsDialog> createState() => _ArgsDialogState();
}

class _ArgsDialogState extends State<_ArgsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: '{}',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        maxLines: 6,
        autofocus: true,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: AppTextSizes.bodyLarge,
        ),
        decoration: const InputDecoration(
          labelText: 'JSON 参数',
          helperText: '没有参数就保留 {}',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('下一步'),
        ),
      ],
    );
  }
}
