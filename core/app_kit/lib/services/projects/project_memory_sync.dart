import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../data/project_memory_store.dart';
import '../../models/chat_models.dart';
import '../../models/project_memory.dart';
import '../chat/chat_credentials_store.dart';

/// 工程记忆的账号级同步：正文在 R2，客户端只负责拉取 / 推送 / 合并。
///
/// 口径见 `doc/project-memory-plan.md`：
/// - 身份是账号工程 `pj_xxx`（不是本机路径）；没有云端 id 的工程只存本地；
/// - 每次推送都发送本地整份条目（含墓碑），服务端按条目 LWW 合并，重复提交幂等；
/// - 服务端 404 视为「旧服务端 / 工程不存在」，静默降级成本地模式。
class ProjectMemorySync {
  ProjectMemorySync(
    this._store,
    this._dataDirectory, {
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client ?? http.Client();

  static const String _tag = 'ProjectMemorySync';

  final ProjectMemoryStore _store;
  final Directory _dataDirectory;
  final http.Client _client;
  final Duration timeout;

  /// 拉取云端文档；未登录 / 未同步过 / 旧服务端都返回 null。
  Future<ProjectMemoryDoc?> pull(String projectId) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return null;
    }
    try {
      final response = await _client
          .get(_uri(credentials, projectId), headers: _headers(credentials))
          .timeout(timeout);
      if (response.statusCode == 404 || response.statusCode == 401) {
        return null;
      }
      if (response.statusCode != 200) {
        AppLogger.instance.debug(
          _tag,
          '拉取工程记忆失败（HTTP ${response.statusCode}）：$projectId',
        );
        return null;
      }
      final decoded = jsonDecode(response.body);
      return ProjectMemoryDoc.fromJson(projectId, decoded);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '拉取工程记忆超时：$projectId');
      return null;
    } catch (error) {
      AppLogger.instance.debug(_tag, '拉取工程记忆失败：$projectId（$error）');
      return null;
    }
  }

  /// 推送本地整份条目；成功时返回服务端合并后的文档（含新 revision）。
  Future<ProjectMemoryDoc?> push(String projectId, ProjectMemoryDoc doc) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return null;
    }
    try {
      final response = await _client
          .put(
            _uri(credentials, projectId),
            headers: _headers(credentials),
            body: jsonEncode(<String, Object?>{
              'baseRevision': doc.revision,
              'entries': <Map<String, Object?>>[
                for (final entry in doc.entries) entry.toJson(),
              ],
            }),
          )
          .timeout(timeout);
      if (response.statusCode == 409) {
        // 服务端已有更新版本：拉回权威结果，让调用方下次以它为准。
        return await pull(projectId);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        AppLogger.instance.debug(
          _tag,
          '推送工程记忆失败（HTTP ${response.statusCode}）：$projectId',
        );
        return null;
      }
      final decoded = jsonDecode(response.body);
      return ProjectMemoryDoc.fromJson(projectId, decoded);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '推送工程记忆超时：$projectId');
      return null;
    } catch (error) {
      AppLogger.instance.debug(_tag, '推送工程记忆失败：$projectId（$error）');
      return null;
    }
  }

  /// 拉取 → 合并到本地 → 再推送本地增量。任何一步失败都保留本地结果。
  Future<ProjectMemoryDoc> sync(String projectId) async {
    final remote = await pull(projectId);
    if (remote != null) {
      await _store.applyRemote(projectId, remote);
    }
    final local = await _store.load(projectId);
    final merged = await push(projectId, local);
    if (merged != null) {
      return await _store.applyRemote(projectId, merged);
    }
    return local;
  }

  /// 整份删除云端记忆（本地由调用方决定是否保留）。
  Future<bool> delete(String projectId) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .delete(_uri(credentials, projectId), headers: _headers(credentials))
          .timeout(timeout);
      return response.statusCode >= 200 && response.statusCode < 300;
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '删除工程记忆超时：$projectId');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '删除工程记忆失败：$projectId（$error）');
      return false;
    }
  }

  Uri _uri(ChatCredentials credentials, String projectId) => Uri.parse(
    '${credentials.httpBase}/api/me/projects/'
    '${Uri.encodeComponent(projectId)}/memory',
  );

  Future<ChatCredentials?> _credentials() async {
    try {
      return await ChatCredentialsStore(_dataDirectory).read();
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取终端凭据失败，跳过工程记忆同步：$error');
      return null;
    }
  }

  Map<String, String> _headers(ChatCredentials credentials) => <String, String>{
    'x-terminal-id': credentials.terminalId,
    'x-terminal-token': credentials.token,
    'content-type': 'application/json',
    'accept': 'application/json',
    'user-agent': 'LGroup/1.0',
  };

  void close() {
    _client.close();
  }
}
