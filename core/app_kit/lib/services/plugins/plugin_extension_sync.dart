import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../chat/chat_credentials_store.dart';
import '../chat/inventory_service.dart';
import 'plugin_ui_action_registry.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 插件启用状态与安装版本的账号级同步。
///
/// 只同步「账号里要哪些插件」：id、enabled、已安装版本；插件包本体、
/// 本机安装目录与插件密钥都不上传。新设备拿到清单后可以按 id/版本重新安装。
class PluginExtensionSync {
  PluginExtensionSync(
    this._dataDirectory, {
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  static const String _tag = 'PluginSync';

  final Directory _dataDirectory;
  final http.Client _client;
  final Duration timeout;

  late final InventoryService _inventory = InventoryService(
    dataDirectory: _dataDirectory,
    client: _client,
  );

  /// 全量对齐：把本机已安装的插件逐条写回账号。
  Future<void> syncAll() async {
    PluginUiActionRegistry.instance;
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    final records = await PluginInstallService(_dataDirectory).listInstalled();
    for (final record in records.values) {
      await _put(credentials, record);
    }
  }

  /// 单个插件状态变化后立刻同步；调用方通常是插件管理弹窗。
  Future<void> syncOne(String pluginId) async {
    PluginUiActionRegistry.instance;
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    final records = await PluginInstallService(_dataDirectory).listInstalled();
    final record = records[pluginId];
    if (record == null) {
      return;
    }
    await _put(credentials, record);
  }

  Future<CloudInventory?> loadCloudInventory() =>
      _inventory.load(refresh: true);

  /// 卸载后把账号条目改成停用并清空版本；包本身已不在本机。
  Future<void> markRemoved(String pluginId) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    await _putRaw(credentials, pluginId, enabled: false, installedVersion: '');
  }

  /// 新装插件后按账号清单决定启用状态：云端停用的插件保持停用。
  ///
  /// 只有「仍带安装版本」的停用才算用户主动停用。卸载走 [markRemoved]，会把账号
  /// 条目写成 `enabled=false` + 空版本；那代表「本机不再安装」，不是不要这个插件。
  /// 若照着它关本地开关，卸载后马上重装就会装回停用态（云端回写失败时更是永久
  /// 停用），所以空版本的条目直接忽略，由后面的 [syncOne] 把本次安装写回云端。
  Future<void> applyCloudPreference(String pluginId) async {
    final inventory = await _inventory.load(refresh: true);
    if (inventory != null) {
      for (final plugin in inventory.plugins) {
        if (plugin.id != pluginId || plugin.enabled) {
          continue;
        }
        if (plugin.installedVersion.trim().isNotEmpty) {
          await PluginInstallService(_dataDirectory)
              .setEnabled(pluginId, false);
        }
        break;
      }
    }
    await syncOne(pluginId);
  }

  Future<ChatCredentials?> _credentials() async {
    try {
      return await ChatCredentialsStore(_dataDirectory).read();
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取终端凭据失败，跳过插件同步：$error');
      return null;
    }
  }

  Future<void> _put(
    ChatCredentials credentials,
    InstalledPluginRecord record,
  ) => _putRaw(
    credentials,
    record.id,
    enabled: record.enabled,
    installedVersion: record.version,
  );

  Future<void> _putRaw(
    ChatCredentials credentials,
    String pluginId, {
    required bool enabled,
    required String installedVersion,
  }) async {
    final base = credentials.httpBase;
    if (base.isEmpty) {
      return;
    }
    try {
      final response = await _client
          .put(
            Uri.parse('$base/api/me/plugins/${Uri.encodeComponent(pluginId)}'),
            headers: <String, String>{
              'x-terminal-id': credentials.terminalId,
              'x-terminal-token': credentials.token,
              'content-type': 'application/json',
              'accept': 'application/json',
              'user-agent': 'LGroup/1.0',
            },
            body: jsonEncode(<String, Object?>{
              'enabled': enabled,
              'installedVersion': installedVersion,
            }),
          )
          .timeout(timeout);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return;
      }
      if (response.statusCode == 401 || response.statusCode == 404) {
        AppLogger.instance.debug(
          _tag,
          '账号插件清单接口不可用（HTTP ${response.statusCode}）：$pluginId',
        );
        return;
      }
      AppLogger.instance.warn(
        _tag,
        '同步插件状态失败（HTTP ${response.statusCode}）：$pluginId',
      );
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '同步插件状态超时：$pluginId');
    } catch (error) {
      AppLogger.instance.debug(_tag, '同步插件状态失败：$pluginId（$error）');
    }
  }

  void close() {
    _inventory.close();
    _client.close();
  }
}
