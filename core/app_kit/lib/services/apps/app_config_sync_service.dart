import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../chat/chat_credentials_store.dart';
import 'app_manager_service.dart';

/// 把「本机配置过的应用」同步成账号级启用清单。
///
/// 账号层只存 `user_apps.enabled`；运行选项（工作目录、跳过确认、会话续接）
/// 仍留在本机 `apps/config.json`。服务端接口：
/// `PUT /api/me/apps/{appId}` body `{enabled, config}`。
///
/// 口径是**配置即启用**：只要应用有真实的安装包路径或运行选项，就上传 enabled；
/// 清空配置后上传 enabled=false。同步失败只写日志，不阻塞应用页。
class AppConfigSyncService {
  AppConfigSyncService({
    required AppManagerService apps,
    required Directory dataDirectory,
    http.Client? client,
    Iterable<ManagedApp> Function()? appCatalogProvider,
    this.timeout = const Duration(seconds: 10),
  }) : _manager = apps,
       _directory = dataDirectory,
       _client = client ?? http.Client(),
       _appCatalogProvider = appCatalogProvider ?? (() => const <ManagedApp>[]);

  static const String _tag = 'AppSync';

  final AppManagerService _manager;
  final Directory _directory;
  final http.Client _client;
  final Iterable<ManagedApp> Function() _appCatalogProvider;
  final Duration timeout;

  bool _disposed = false;

  /// 订阅配置变化并做一次全量对齐（覆盖历史配置）。
  void start() {
    _manager.addConfigListener(_handleChanged);
    unawaited(syncAll());
  }

  void dispose() {
    _disposed = true;
    _manager.removeConfigListener(_handleChanged);
    _client.close();
  }

  void _handleChanged(String appId) {
    if (_disposed) {
      return;
    }
    unawaited(_syncOne(appId));
  }

  /// 全量对齐：只为「本机已配置」的应用上传 enabled=true。
  ///
  /// 账号启用语义是「缺省 = 启用」：未配置的应用不再上传 enabled=false，
  /// 否则会把旧版遗留的粘滞停用态重新写回账号（WorkBuddy 曾因此被静默禁用）。
  Future<void> syncAll() async {
    if (_disposed) {
      return;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    final configured = await _manager.configuredInvokableAppIds(
      _appCatalogProvider(),
    );
    for (final app in _appCatalogProvider()) {
      if (app.invokes.isEmpty || !configured.contains(app.id)) {
        continue;
      }
      await _put(credentials, app.id, true);
    }
  }

  Future<void> _syncOne(String appId) async {
    final app = AppCatalog.findApp(_appCatalogProvider(), appId);
    if (app == null || app.invokes.isEmpty) {
      return;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    final configured = await _manager.configuredInvokableAppIds(
      _appCatalogProvider(),
    );
    if (!configured.contains(app.id)) {
      return;
    }
    await _put(credentials, app.id, true);
  }

  Future<ChatCredentials?> _credentials() async {
    try {
      return await ChatCredentialsStore(_directory).read();
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取终端凭据失败，跳过应用清单同步：$error');
      return null;
    }
  }

  Future<void> _put(
    ChatCredentials credentials,
    String appId,
    bool enabled,
  ) async {
    final base = credentials.httpBase;
    if (base.isEmpty || _disposed) {
      return;
    }
    try {
      final response = await _client
          .put(
            Uri.parse('$base/api/me/apps/${Uri.encodeComponent(appId)}'),
            headers: <String, String>{
              'x-terminal-id': credentials.terminalId,
              'x-terminal-token': credentials.token,
              'content-type': 'application/json',
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
            },
            body: jsonEncode(<String, Object?>{
              'enabled': enabled,
              'config': const <String, Object?>{},
            }),
          )
          .timeout(timeout);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return;
      }
      if (response.statusCode == 401 || response.statusCode == 404) {
        AppLogger.instance.debug(
          _tag,
          '账号应用清单接口不可用（HTTP ${response.statusCode}）：$appId',
        );
        return;
      }
      AppLogger.instance.warn(
        _tag,
        '同步应用配置失败（HTTP ${response.statusCode}）：$appId',
      );
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '同步应用配置超时：$appId');
    } catch (error) {
      AppLogger.instance.debug(_tag, '同步应用配置失败：$appId（$error）');
    }
  }
}
