import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/server_manager/server_manager_client.dart';
import 'package:lgroup_app_kit/services/server_manager/services_config.dart';
import 'package:lgroup_app_kit/services/server_manager/services_controller.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';

/// 「服务」分区：桌面主终端通过 SSH 管理远端 Debian 上受 `server-manager`
/// 托管的 Go + SQLite 应用。
///
/// 默认不启用：没有配置任何服务器时，整页只显示启用向导。配置并连通后，
/// 左栏是账号绑定的服务器列表，右栏是选中服务器上的受管应用与生命周期操作。
/// 移动端不接 SSH，只读视图属于后续阶段。
class ServicesPage extends StatefulWidget {
  const ServicesPage({
    super.key,
    required this.dataDirectory,
    this.isActive = true,
    this.controller,
  });

  final Directory dataDirectory;
  final bool isActive;

  /// 允许测试注入；不注入时页面自建并释放。
  final ServicesController? controller;

  @override
  State<ServicesPage> createState() => _ServicesPageState();
}

class _ServicesPageState extends State<ServicesPage> {
  late final ServicesController _controller =
      widget.controller ??
      ServicesController(dataDirectory: widget.dataDirectory);
  late final bool _ownsController = widget.controller == null;

  String? _selectedId;
  List<ServiceApp> _apps = const <ServiceApp>[];
  bool _appsLoading = false;
  String? _appsError;
  bool _testing = false;
  String? _testMessage;
  String? _busyAppId;
  bool _deploying = false;
  Map<String, Object?> _env = const <String, Object?>{};
  bool _envLoading = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleControllerChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  void _handleControllerChanged() {
    if (!mounted) {
      return;
    }
    setState(() {
      if (_selectedId != null && _controller.serverById(_selectedId!) == null) {
        _selectedId = _controller.servers.isEmpty
            ? null
            : _controller.servers.first.id;
        _apps = const <ServiceApp>[];
        _appsError = null;
      }
    });
  }

  Future<void> _load() async {
    await _controller.load();
    if (!mounted) {
      return;
    }
    if (_controller.servers.isNotEmpty) {
      final id = _selectedId ?? _controller.servers.first.id;
      _selectedId = _controller.serverById(id)?.id;
      await Future.wait(<Future<void>>[_reloadEnv(), _reloadApps()]);
    } else {
      setState(() {});
    }
  }

  Future<void> _reloadEnv() async {
    final server = _selectedServer;
    if (server == null) {
      return;
    }
    setState(() => _envLoading = true);
    try {
      final env = await _controller.env(server);
      if (!mounted || _selectedId != server.id) {
        return;
      }
      setState(() {
        _env = env;
        _envLoading = false;
      });
    } catch (_) {
      if (!mounted || _selectedId != server.id) {
        return;
      }
      setState(() {
        _env = const <String, Object?>{};
        _envLoading = false;
      });
    }
  }

  ServiceServer? get _selectedServer =>
      _selectedId == null ? null : _controller.serverById(_selectedId!);

  Future<void> _reloadApps() async {
    final server = _selectedServer;
    if (server == null) {
      return;
    }
    setState(() {
      _appsLoading = true;
      _appsError = null;
    });
    try {
      final apps = await _controller.listApps(server);
      if (!mounted || _selectedId != server.id) {
        return;
      }
      setState(() {
        _apps = apps;
        _appsLoading = false;
      });
    } on ServerManagerException catch (error) {
      if (!mounted || _selectedId != server.id) {
        return;
      }
      setState(() {
        _apps = const <ServiceApp>[];
        _appsError = error.message;
        _appsLoading = false;
      });
    } catch (error) {
      if (!mounted || _selectedId != server.id) {
        return;
      }
      setState(() {
        _apps = const <ServiceApp>[];
        _appsError = '读取应用列表失败：$error';
        _appsLoading = false;
      });
    }
  }

  Future<void> _select(ServiceServer server) async {
    if (_selectedId == server.id) {
      return;
    }
    setState(() {
      _selectedId = server.id;
      _apps = const <ServiceApp>[];
      _appsError = null;
      _testMessage = null;
      _env = const <String, Object?>{};
    });
    await Future.wait(<Future<void>>[_reloadEnv(), _reloadApps()]);
  }

  Future<void> _testConnection(ServiceServer server) async {
    if (_testing) {
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    try {
      final version = await _controller.testConnection(server);
      if (!mounted) {
        return;
      }
      setState(() {
        _testing = false;
        _testMessage = version.isEmpty
            ? 'SSH 连接正常'
            : 'SSH 连接正常，server-manager $version';
      });
    } on ServerManagerException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _testing = false;
        _testMessage = '连接失败：${error.message}';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _testing = false;
        _testMessage = '连接失败：$error';
      });
    }
  }

  Future<void> _showServerDialog({ServiceServer? existing}) async {
    final result = await showDialog<ServiceServer>(
      context: context,
      builder: (_) => _ServerFormDialog(existing: existing),
    );
    if (result == null || !mounted) {
      return;
    }
    if (existing == null) {
      await _controller.addServer(result);
      if (!mounted) {
        return;
      }
      setState(() => _selectedId = result.id);
      await _reloadApps();
    } else {
      await _controller.updateServer(result);
    }
  }

  Future<void> _removeServer(ServiceServer server) async {
    final confirmed = await showAppConfirm(
      context,
      title: '移除服务器',
      message: '从「服务」里移除 ${server.name}（${server.endpoint}）。只删除本机连接配置，不会动远端部署。',
      actionLabel: '移除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _controller.removeServer(server.id);
  }

  Future<void> _runLifecycle(String action, ServiceApp app) async {
    final server = _selectedServer;
    if (server == null || _busyAppId != null) {
      return;
    }
    setState(() => _busyAppId = app.id);
    try {
      final result = switch (action) {
        'start' => await _controller.start(server, app.id),
        'stop' => await _controller.stop(server, app.id),
        'restart' => await _controller.restart(server, app.id),
        'rollback' => await _controller.rollback(server, app.id),
        'health' => await _controller.health(server, app.id),
        _ => const <String, dynamic>{},
      };
      if (!mounted) {
        return;
      }
      final message = '${result['message'] ?? ''}'.trim();
      context.showAppMessage(
        message.isEmpty ? '已完成：$action ${app.id}' : message,
      );
      await _reloadApps();
    } on ServerManagerException catch (error) {
      if (mounted) {
        context.showAppMessage(error.message);
      }
    } catch (error) {
      if (mounted) {
        context.showAppMessage('操作失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busyAppId = null);
      }
    }
  }

  Future<void> _showDeployDialog({String initialId = ''}) async {
    final server = _selectedServer;
    if (server == null || _deploying) {
      return;
    }
    final request = await showDialog<_DeployRequest>(
      context: context,
      builder: (_) => _DeployDialog(initialId: initialId),
    );
    if (request == null || !mounted) {
      return;
    }
    setState(() => _deploying = true);
    try {
      final result = await _controller.deploy(
        server,
        request.id,
        version: request.version,
      );
      if (!mounted) {
        return;
      }
      final message = '${result['message'] ?? ''}'.trim();
      context.showAppMessage(message.isEmpty ? '已部署 ${request.id}' : message);
      await Future.wait(<Future<void>>[_reloadEnv(), _reloadApps()]);
    } on ServerManagerException catch (error) {
      if (mounted) {
        context.showAppMessage(error.message);
      }
    } catch (error) {
      if (mounted) {
        context.showAppMessage('部署失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _deploying = false);
      }
    }
  }

  Future<void> _showLogs(ServiceApp app) async {
    final server = _selectedServer;
    if (server == null) {
      return;
    }
    String text;
    try {
      final result = await _controller.logs(server, app.id);
      text = _extractLogs(result);
    } on ServerManagerException catch (error) {
      text = error.message;
    } catch (error) {
      text = '读取日志失败：$error';
    }
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${app.id} 日志'),
        content: SizedBox(
          width: 640,
          height: 360,
          child: SingleChildScrollView(
            child: SelectableText(
              text.isEmpty ? '（无输出）' : text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  String _extractLogs(Map<String, dynamic> result) {
    final data = result['data'];
    if (data is Map) {
      final output = data['output'];
      if (output is String && output.trim().isNotEmpty) {
        return output;
      }
    }
    if (data is String) {
      return data;
    }
    return const JsonEncoder.withIndent('  ').convert(result);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '服务',
            subtitle: '通过 SSH 管理 Debian 上受 server-manager 托管的 Go + SQLite 应用；不开放公网管理 API，私钥只保存路径。',
            trailing: FilledButton.tonalIcon(
              onPressed: () => unawaited(_showServerDialog()),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('添加服务器'),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Expanded(
            child: !_controller.loaded
                ? const Center(child: CircularProgressIndicator())
                : _controller.servers.isEmpty
                ? _buildDisabled(scheme)
                : _buildConsole(scheme),
          ),
        ],
      ),
    );
  }

  Widget _buildDisabled(ColorScheme scheme) {
    return EmptyState(
      icon: Icons.dns_outlined,
      title: '服务能力未启用',
      message:
          '配置一台远端服务器的 SSH（地址、用户、端口与私钥路径）后即可启用。'
          '远端需为 Debian 系并已安装 server-manager，本机通过 SSH 调用固定 CLI，不保存密钥内容。',
      action: FilledButton.tonalIcon(
        onPressed: () => unawaited(_showServerDialog()),
        icon: const Icon(Icons.add, size: 18),
        label: const Text('添加服务器'),
      ),
    );
  }

  Widget _buildConsole(ColorScheme scheme) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 240, child: _buildServerList(scheme)),
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: _buildDetail(scheme)),
      ],
    );
  }

  Widget _buildServerList(ColorScheme scheme) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        children: [
          for (final server in _controller.servers)
            _ServerTile(
              server: server,
              selected: server.id == _selectedId,
              onTap: () => unawaited(_select(server)),
              onEdit: () => unawaited(_showServerDialog(existing: server)),
              onTest: () => unawaited(_testConnection(server)),
              onRemove: () => unawaited(_removeServer(server)),
            ),
        ],
      ),
    );
  }

  Widget _buildDetail(ColorScheme scheme) {
    final server = _selectedServer;
    if (server == null) {
      return const EmptyState(
        icon: Icons.dns_outlined,
        title: '选择一台服务器',
        message: '在左侧选择服务器查看其受管应用。',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    server.name,
                    style: TextStyle(
                      fontSize: AppTextSizes.titleLarge,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    server.endpoint,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            OutlinedButton(
              onPressed: _testing
                  ? null
                  : () => unawaited(_testConnection(server)),
              child: Text(_testing ? '连接中…' : '测试连接'),
            ),
            const SizedBox(width: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: (_appsLoading || _envLoading)
                  ? null
                  : () => unawaited(
                      Future.wait(<Future<void>>[_reloadEnv(), _reloadApps()]),
                    ),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('刷新'),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton.tonalIcon(
              onPressed: _deploying
                  ? null
                  : () => unawaited(_showDeployDialog()),
              icon: const Icon(Icons.rocket_launch_outlined, size: 18),
              label: Text(_deploying ? '部署中…' : '部署 / 升级'),
            ),
          ],
        ),
        if (_testMessage != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _testMessage!,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: _testMessage!.startsWith('连接失败')
                  ? scheme.error
                  : scheme.primary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        _buildEnvBar(scheme),
        const SizedBox(height: AppSpacing.md),
        Expanded(child: _buildApps(scheme)),
      ],
    );
  }

  Widget _buildEnvBar(ColorScheme scheme) {
    if (_envLoading && _env.isEmpty) {
      return Text(
        '读取环境信息…',
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    if (_env.isEmpty) {
      return const SizedBox.shrink();
    }
    final items = <Widget>[
      _EnvItem(label: '主机', value: _text(_env['hostname'])),
      _EnvItem(label: '系统', value: _text(_env['os'])),
      _EnvItem(label: 'CPU', value: _text(_env['cpus'])),
      _EnvItem(label: '内存', value: _formatBytes(_env['memoryBytes'])),
      _EnvItem(label: '磁盘可用', value: _formatBytes(_env['diskFreeBytes'])),
      _EnvItem(label: '部署数', value: _text(_env['apps'])),
    ];
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: items,
    );
  }

  String _text(Object? value) {
    final text = '${value ?? ''}'.trim();
    return text.isEmpty ? '—' : text;
  }

  String _formatBytes(Object? value) {
    final bytes = value is num ? value : num.tryParse('${value ?? ''}');
    if (bytes == null) {
      return _text(value);
    }
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var size = bytes.toDouble();
    var index = 0;
    while (size >= 1024 && index < units.length - 1) {
      size /= 1024;
      index++;
    }
    return '${size.toStringAsFixed(index == 0 ? 0 : 1)} ${units[index]}';
  }

  Widget _buildApps(ColorScheme scheme) {
    if (_appsLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_appsError != null) {
      return EmptyState(
        icon: Icons.error_outline,
        title: '读取应用失败',
        message: _appsError!,
        action: OutlinedButton(
          onPressed: () => unawaited(_reloadApps()),
          child: const Text('重试'),
        ),
      );
    }
    if (_apps.isEmpty) {
      return const EmptyState(
        icon: Icons.inventory_2_outlined,
        title: '没有受管应用',
        message: '服务器上还没有 server-manager 托管的部署。可先用部署流程创建，再在这里启停、回滚与查看日志。',
      );
    }
    return ListView.separated(
      itemCount: _apps.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, index) => _AppRow(
        app: _apps[index],
        busy: _busyAppId == _apps[index].id,
        onAction: (action) => unawaited(_runLifecycle(action, _apps[index])),
        onUpgrade: () =>
            unawaited(_showDeployDialog(initialId: _apps[index].id)),
        onLogs: () => unawaited(_showLogs(_apps[index])),
      ),
    );
  }
}

class _ServerTile extends StatelessWidget {
  const _ServerTile({
    required this.server,
    required this.selected,
    required this.onTap,
    required this.onEdit,
    required this.onTest,
    required this.onRemove,
  });

  final ServiceServer server;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onTest;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xxs,
      ),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.10)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.dns_outlined,
                  size: 18,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        server.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.body,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      Text(
                        server.endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  icon: Icon(
                    Icons.more_horiz,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'edit':
                        onEdit();
                        break;
                      case 'test':
                        onTest();
                        break;
                      case 'remove':
                        onRemove();
                        break;
                    }
                  },
                  itemBuilder: (_) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(value: 'edit', child: Text('编辑')),
                    PopupMenuItem<String>(value: 'test', child: Text('测试连接')),
                    PopupMenuItem<String>(value: 'remove', child: Text('移除')),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.busy,
    required this.onAction,
    required this.onUpgrade,
    required this.onLogs,
  });

  final ServiceApp app;
  final bool busy;
  final ValueChanged<String> onAction;
  final VoidCallback onUpgrade;
  final VoidCallback onLogs;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final version = app.currentVersion.isEmpty ? '—' : app.currentVersion;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    app.name.isEmpty ? app.id : app.name,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  Text(
                    '${app.id} · $version${app.unit.isEmpty ? '' : ' · ${app.unit}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (busy) ...[
              const SizedBox(width: AppSpacing.sm),
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
            const SizedBox(width: AppSpacing.sm),
            _action('启动', 'start', busy),
            _action('停止', 'stop', busy),
            _action('重启', 'restart', busy),
            _action('回滚', 'rollback', busy),
            _action('健康', 'health', busy),
            TextButton(
              onPressed: busy ? null : onUpgrade,
              child: const Text('升级'),
            ),
            TextButton(
              onPressed: busy ? null : onLogs,
              child: const Text('日志'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(String label, String action, bool busy) {
    return TextButton(
      onPressed: busy ? null : () => onAction(action),
      child: Text(label),
    );
  }
}

class _EnvItem extends StatelessWidget {
  const _EnvItem({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.sm),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeployRequest {
  const _DeployRequest({required this.id, required this.version});

  final String id;
  final String version;
}

class _DeployDialog extends StatefulWidget {
  const _DeployDialog({this.initialId = ''});

  final String initialId;

  @override
  State<_DeployDialog> createState() => _DeployDialogState();
}

class _DeployDialogState extends State<_DeployDialog> {
  late final TextEditingController _id = TextEditingController(
    text: widget.initialId,
  );
  final TextEditingController _version = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _version.dispose();
    super.dispose();
  }

  void _submit() {
    final id = _id.text.trim();
    if (!RegExp(r'^[a-z][a-z0-9_-]{1,40}$').hasMatch(id)) {
      setState(() => _error = '部署 id 需以小写字母开头，只含字母、数字、_ 或 -（2-41 位）');
      return;
    }
    Navigator.of(context)
        .pop(_DeployRequest(id: id, version: _version.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('部署 / 升级'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _id,
              decoration: const InputDecoration(
                labelText: '部署 id',
                hintText: 'billing',
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _version,
              decoration: const InputDecoration(
                labelText: '目标版本（可留空）',
                hintText: '1.2.0',
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '将按指定版本部署并重启服务，失败会回滚。部署 id 已存在时为升级。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('部署')),
      ],
    );
  }
}

class _ServerFormDialog extends StatefulWidget {
  const _ServerFormDialog({this.existing});

  final ServiceServer? existing;

  @override
  State<_ServerFormDialog> createState() => _ServerFormDialogState();
}

class _ServerFormDialogState extends State<_ServerFormDialog> {
  late final TextEditingController _name;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _user;
  late final TextEditingController _identityFile;
  late final TextEditingController _remoteBinary;
  late final TextEditingController _knownHostsFile;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name = TextEditingController(text: existing?.name ?? '');
    _host = TextEditingController(text: existing?.host ?? '');
    _port = TextEditingController(text: '${existing?.port ?? 22}');
    _user = TextEditingController(text: existing?.user ?? '');
    _identityFile = TextEditingController(text: existing?.identityFile ?? '');
    _remoteBinary = TextEditingController(
      text: existing?.remoteBinary ?? '/usr/local/bin/server-manager',
    );
    _knownHostsFile = TextEditingController(
      text: existing?.knownHostsFile ?? '',
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _port.dispose();
    _user.dispose();
    _identityFile.dispose();
    _remoteBinary.dispose();
    _knownHostsFile.dispose();
    super.dispose();
  }

  void _submit() {
    final host = _host.text.trim();
    final user = _user.text.trim();
    final remoteBinary = _remoteBinary.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;
    if (host.isEmpty || host.contains(RegExp(r'\s'))) {
      setState(() => _error = '主机不能为空且不能包含空白');
      return;
    }
    if (user.isEmpty || user.contains(RegExp(r'\s'))) {
      setState(() => _error = '用户不能为空且不能包含空白');
      return;
    }
    if (port < 1 || port > 65535) {
      setState(() => _error = '端口必须在 1-65535 之间');
      return;
    }
    if (!remoteBinary.startsWith('/')) {
      setState(() => _error = '远端 CLI 必须是绝对路径');
      return;
    }
    final existing = widget.existing;
    final result = existing == null
        ? ServiceServer.create(
            host: host,
            user: user,
            port: port,
            name: _name.text,
            identityFile: _identityFile.text,
            remoteBinary: remoteBinary,
            knownHostsFile: _knownHostsFile.text,
          )
        : existing.copyWith(
            name: _name.text.trim().isEmpty ? '$user@$host' : _name.text.trim(),
            host: host,
            port: port,
            user: user,
            identityFile: _identityFile.text.trim(),
            remoteBinary: remoteBinary,
            knownHostsFile: _knownHostsFile.text.trim(),
          );
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '添加服务器' : '编辑服务器'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _field(_name, '名称', 'user@host（可留空）'),
              _field(_host, 'SSH 主机', 'server.example.com'),
              _field(_port, 'SSH 端口', '22', number: true),
              _field(_user, 'SSH 用户', 'deploy'),
              _field(
                _identityFile,
                '私钥路径',
                r'C:\Users\me\.ssh\id_ed25519（可留空走 ssh-agent）',
              ),
              _field(_remoteBinary, '远端 CLI', '/usr/local/bin/server-manager'),
              _field(
                _knownHostsFile,
                'known_hosts（可选）',
                r'C:\Users\me\.ssh\known_hosts',
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.existing == null ? '添加' : '保存'),
        ),
      ],
    );
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint, {
    bool number = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: TextField(
        controller: controller,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
    );
  }
}
