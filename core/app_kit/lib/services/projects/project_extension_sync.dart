import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/app_logger.dart';
import '../../data/project_repository.dart';
import '../../models/chat_models.dart';
import '../../models/project_record.dart';
import '../chat/chat_credentials_store.dart';
import '../chat/inventory_service.dart';
import '../git_status_service.dart';

/// 工程配置的账号级同步：把别名、分组写回 `/api/me/projects`。
///
/// 职责边界：
/// - 只同步「账号里有什么」：名称、远程地址、别名、分组；
/// - 绝对路径、构建状态、能力指纹始终留在本机 `recent_projects.json`；
/// - 身份按规范化远程地址匹配，没有 remote 的工程无法跨设备复用，直接跳过。
///
/// 上报 presence 仍由 `role=agent` 握手负责（`RemoteBotAgent._syncProjects`），
/// 这里只补用户可见配置，避免同一字段被两条路径同时改写。
class ProjectExtensionSync {
  ProjectExtensionSync(
    this._repository,
    this._gitStatus, {
    InventoryService? inventory,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
  }) : _inventory =
           inventory ??
           InventoryService(dataDirectory: _repository.dataDirectory),
       _client = client ?? http.Client();

  static const String _tag = 'ProjectSync';

  final ProjectRepository _repository;
  final GitStatusService _gitStatus;
  final InventoryService _inventory;
  final http.Client _client;
  final Duration timeout;

  Future<CloudInventory?> refresh() => _inventory.load(refresh: true);

  /// 只读本地缓存清单，不发起网络请求；用于首帧先按上次同步的分组顺序渲染。
  Future<CloudInventory?> cachedInventory() => _inventory.load();

  Future<List<CloudProject>> cloudProjects() async =>
      (await _inventory.load())?.projects ?? const <CloudProject>[];

  /// 一条本机记录对应的规范化远程地址；没有 remote 时为空串。
  Future<String> remoteFor(ProjectRecord record) async {
    final remote = await _rawRemoteFor(record);
    return normalizeGitRemoteUrl(remote);
  }

  Future<String> _rawRemoteFor(ProjectRecord record) async {
    try {
      final remote = await _gitStatus.readRemoteUrl(record.path);
      return (remote ?? '').trim();
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取远程地址失败：${record.path}（$error）');
      return '';
    }
  }

  /// 把一条记录的别名 / 分组写回账号。
  ///
  /// 缓存里找不到对应工程时走创建接口（服务端按远程地址幂等 upsert），
  /// 这样新加的工程不必等下一次 presence 上报。创建时用原始 remote：
  /// 服务端需要可解析的 URL / SCP 形式，规范化后的 `host/path` 会被拒。
  Future<void> syncRecord(ProjectRecord record, {String? group}) async {
    final rawRemote = await _rawRemoteFor(record);
    final remote = normalizeGitRemoteUrl(rawRemote);
    if (remote.isEmpty) {
      return;
    }
    final alias = record.alias.trim();
    final grp = (group ?? record.group).trim();
    final inventory = await _inventory.load();
    final existing = _findByRemote(inventory, remote);
    if (existing == null) {
      await _post(
        name: record.name.trim(),
        remoteUrl: rawRemote,
        alias: alias,
        group: grp,
      );
      return;
    }
    await _patch(existing.id, alias: alias, group: grp);
  }

  /// 分组改名 / 删除后批量写回：只同步原来属于该分组的记录。
  Future<void> syncGroup(
    Iterable<ProjectRecord> records, {
    required String from,
    required String to,
  }) async {
    final source = from.trim();
    for (final record in records) {
      if (record.group.trim() != source) {
        continue;
      }
      await syncRecord(record, group: to);
    }
  }

  /// 用户主动移除工程时同步删除账号条目；目录失效清理不调用这里。
  Future<void> removeRecord(ProjectRecord record) async {
    final remote = await remoteFor(record);
    if (remote.isEmpty) {
      return;
    }
    final existing = _findByRemote(await _inventory.load(), remote);
    if (existing == null) {
      return;
    }
    await removeProject(existing);
  }

  /// 按账号工程 id 删除云端条目（软删，其他设备下次刷新后变回「未下载」）。
  Future<bool> removeProject(CloudProject project) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .delete(
            Uri.parse(
              '${credentials.httpBase}/api/me/projects/'
              '${Uri.encodeComponent(project.id)}',
            ),
            headers: _headers(credentials),
          )
          .timeout(timeout);
      return _ok('删除工程', project.id, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '删除工程超时：${project.id}');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '删除工程失败：${project.id}（$error）');
      return false;
    }
  }

  /// 更新账号工程的别名 / 分组；两者都不传表示不改。
  Future<bool> updateProject(
    CloudProject project, {
    String? alias,
    String? group,
  }) async {
    final body = <String, Object?>{
      if (alias != null) 'alias': alias.trim(),
      if (group != null) 'grp': group.trim(),
    };
    if (body.isEmpty) {
      return true;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .patch(
            Uri.parse(
              '${credentials.httpBase}/api/me/projects/'
              '${Uri.encodeComponent(project.id)}',
            ),
            headers: _headers(credentials),
            body: jsonEncode(body),
          )
          .timeout(timeout);
      return _ok('更新工程', project.id, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '更新工程超时：${project.id}');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '更新工程失败：${project.id}（$error）');
      return false;
    }
  }

  /// 新建账号级分组（空分组也要跨设备可见）。
  Future<bool> createGroup(String name) async {
    final group = name.trim();
    if (group.isEmpty) {
      return true;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .post(
            Uri.parse('${credentials.httpBase}/api/me/project-groups'),
            headers: _headers(credentials),
            body: jsonEncode(<String, Object?>{'name': group}),
          )
          .timeout(timeout);
      return _ok('新建分组', group, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '新建分组超时：$group');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '新建分组失败：$group（$error）');
      return false;
    }
  }

  /// 重命名账号级分组；服务端会同步迁移组内工程。
  Future<bool> renameGroup(String from, String to) async {
    final source = from.trim();
    final target = to.trim();
    if (source.isEmpty || target.isEmpty || source == target) {
      return true;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .patch(
            Uri.parse(
              '${credentials.httpBase}/api/me/project-groups/'
              '${Uri.encodeComponent(source)}',
            ),
            headers: _headers(credentials),
            body: jsonEncode(<String, Object?>{'name': target}),
          )
          .timeout(timeout);
      return _ok('重命名分组', source, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '重命名分组超时：$source');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '重命名分组失败：$source（$error）');
      return false;
    }
  }

  /// 删除账号级分组；服务端把成员迁回未分组。
  Future<bool> deleteGroup(String name) async {
    final group = name.trim();
    if (group.isEmpty) {
      return true;
    }
    final credentials = await _credentials();
    if (credentials == null) {
      return false;
    }
    try {
      final response = await _client
          .delete(
            Uri.parse(
              '${credentials.httpBase}/api/me/project-groups/'
              '${Uri.encodeComponent(group)}',
            ),
            headers: _headers(credentials),
          )
          .timeout(timeout);
      return _ok('删除分组', group, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '删除分组超时：$group');
      return false;
    } catch (error) {
      AppLogger.instance.debug(_tag, '删除分组失败：$group（$error）');
      return false;
    }
  }

  CloudProject? _findByRemote(CloudInventory? inventory, String remote) {
    if (inventory == null || remote.isEmpty) {
      return null;
    }
    for (final project in inventory.projects) {
      if (normalizeGitRemoteUrl(project.remoteUrl) == remote) {
        return project;
      }
    }
    return null;
  }

  Future<void> _post({
    required String name,
    required String remoteUrl,
    required String alias,
    required String group,
  }) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    try {
      final response = await _client
          .post(
            Uri.parse('${credentials.httpBase}/api/me/projects'),
            headers: _headers(credentials),
            body: jsonEncode(<String, Object?>{
              'name': name.isEmpty ? remoteUrl : name,
              'remoteUrl': remoteUrl,
              'alias': alias,
              'grp': group,
            }),
          )
          .timeout(timeout);
      _logFailure('创建工程', name, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '创建工程超时：$name');
    } catch (error) {
      AppLogger.instance.debug(_tag, '创建工程失败：$name（$error）');
    }
  }

  Future<void> _patch(
    String id, {
    required String alias,
    required String group,
  }) async {
    final credentials = await _credentials();
    if (credentials == null) {
      return;
    }
    try {
      final response = await _client
          .patch(
            Uri.parse(
              '${credentials.httpBase}/api/me/projects/'
              '${Uri.encodeComponent(id)}',
            ),
            headers: _headers(credentials),
            body: jsonEncode(<String, Object?>{'alias': alias, 'grp': group}),
          )
          .timeout(timeout);
      _logFailure('更新工程', id, response.statusCode);
    } on TimeoutException {
      AppLogger.instance.debug(_tag, '更新工程超时：$id');
    } catch (error) {
      AppLogger.instance.debug(_tag, '更新工程失败：$id（$error）');
    }
  }

  Future<ChatCredentials?> _credentials() async {
    try {
      return await ChatCredentialsStore(_repository.dataDirectory).read();
    } catch (error) {
      AppLogger.instance.debug(_tag, '读取终端凭据失败，跳过工程同步：$error');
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

  bool _ok(String action, String id, int statusCode) {
    _logFailure(action, id, statusCode);
    return statusCode >= 200 && statusCode < 300;
  }

  void _logFailure(String action, String id, int statusCode) {
    if (statusCode >= 200 && statusCode < 300) {
      return;
    }
    if (statusCode == 401 || statusCode == 404) {
      AppLogger.instance.debug(_tag, '$action 接口不可用（HTTP $statusCode）：$id');
      return;
    }
    AppLogger.instance.warn(_tag, '$action 失败（HTTP $statusCode）：$id');
  }

  void close() {
    _inventory.close();
    _client.close();
  }
}
