import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../data/password_repository.dart';
import '../../models/library_item.dart';
import '../../models/password_entry.dart';
import '../library_service.dart';

/// 分身数据写入的能力 id（聊天别名）。
const String kVaultEntryCreateCapability = 'vault.entry.create';
const String kLibraryImportCapability = 'library.import';

/// 主终端侧给用户看的写确认信息。
///
/// 保险箱能力只允许填非秘密摘要：**不得**把 password / secret 选项放进
/// [target]，避免确认卡和聊天记录泄露。
class SatelliteWriteConfirmation {
  const SatelliteWriteConfirmation({
    required this.capabilityId,
    required this.actionLabel,
    required this.target,
    required this.requesterTerminalId,
    required this.requesterName,
    this.transport = 'cloud',
  });

  final String capabilityId;
  final String actionLabel;
  final String target;
  final String requesterTerminalId;
  final String requesterName;
  final String transport;
}

typedef SatelliteWriteConfirmer = Future<bool> Function(
  SatelliteWriteConfirmation confirmation,
);

/// 资料库导入注入点；默认由 [LibraryService] 提供，测试可替换为纯内存实现。
typedef SatelliteLibraryImporter = Future<LibraryImportResult> Function(
  List<String> paths, {
  required String sourceKind,
});

/// 分身数据写入结果；[data] 只含公开字段，不含秘密与本地绝对路径。
class SatelliteDataWriteResult {
  const SatelliteDataWriteResult({
    required this.ok,
    this.code = '',
    this.message = '',
    this.data = const <String, Object?>{},
  });

  const SatelliteDataWriteResult.failure(this.code, [this.message = ''])
    : ok = false,
      data = const <String, Object?>{};

  final bool ok;
  final String code;
  final String message;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => <String, Object?>{
    'ok': ok,
    if (code.isNotEmpty) 'code': code,
    if (message.isNotEmpty) 'message': message,
    ...data,
  };

  String toJsonText() => jsonEncode(toJson());
}

/// 有效期 10 分钟的幂等结果。
class _CachedWrite {
  const _CachedWrite(this.result, this.expiresAt);

  final SatelliteDataWriteResult result;
  final DateTime expiresAt;
}

/// 分身写入保险箱/资料库的唯一主终端执行入口。
///
/// 同机委托宿主动作与独立分身云端中继共用这一层：开关判断、参数校验、
/// 保险箱解锁检查、主终端确认、幂等与审计都只实现一次；真正落库仍走
/// [PasswordRepository] 与 [LibraryService]。
class SatelliteDataWriteService {
  SatelliteDataWriteService({
    required this.dataDirectory,
    required this.vaultRepositoryProvider,
    required this.libraryServiceProvider,
    this.confirmer,
    this.enabledCheck,
    this.clock,
    this.vaultInserter,
    this.libraryImporter,
  });

  final Directory dataDirectory;
  final PasswordRepository? Function() vaultRepositoryProvider;
  final LibraryService Function() libraryServiceProvider;
  final SatelliteWriteConfirmer? confirmer;
  final bool Function(String capabilityId)? enabledCheck;
  final DateTime Function()? clock;
  final Future<int> Function(PasswordEntry entry)? vaultInserter;
  final SatelliteLibraryImporter? libraryImporter;

  static const Duration _idempotencyTtl = Duration(minutes: 10);

  final Map<String, _CachedWrite> _completed = <String, _CachedWrite>{};

  DateTime get _now => (clock ?? DateTime.now)();

  Future<SatelliteDataWriteResult> execute({
    required String capabilityId,
    Map<String, dynamic> args = const <String, dynamic>{},
    String requesterTerminalId = '',
    String requesterName = '',
    String requestId = '',
    String transport = 'cloud',
  }) async {
    final normalizedCapability = capabilityId.trim();
    if (!_isSupported(normalizedCapability)) {
      return const SatelliteDataWriteResult.failure(
        'invalid_arguments',
        '不支持的写入能力',
      );
    }
    if (enabledCheck != null && !enabledCheck!(normalizedCapability)) {
      return const SatelliteDataWriteResult.failure(
        'capability_disabled',
        '这项能力已在本机关闭',
      );
    }
    final cacheKey = _cacheKey(
      requesterTerminalId,
      requestId,
      normalizedCapability,
    );
    final cached = _cached(cacheKey);
    if (cached != null) {
      return cached;
    }

    final SatelliteDataWriteResult result;
    if (normalizedCapability == kVaultEntryCreateCapability) {
      result = await _createVaultEntry(
        args: args,
        requesterTerminalId: requesterTerminalId,
        requesterName: requesterName,
        transport: transport,
      );
    } else {
      result = await _importLibraryPaths(
        args: args,
        requesterTerminalId: requesterTerminalId,
        requesterName: requesterName,
        transport: transport,
      );
    }
    _store(cacheKey, result);
    return result;
  }

  /// 独立分身分片上传完成后，由主终端把临时文件导入资料库。
  ///
  /// [tempFile] 由云端处理器在主终端临时目录内创建并校验，不来自分身路径。
  Future<SatelliteDataWriteResult> importUploadedFile({
    required File tempFile,
    required String fileName,
    String requesterTerminalId = '',
    String requesterName = '',
    String requestId = '',
  }) async {
    if (enabledCheck != null && !enabledCheck!(kLibraryImportCapability)) {
      return const SatelliteDataWriteResult.failure(
        'capability_disabled',
        '这项能力已在本机关闭',
      );
    }
    final cacheKey = _cacheKey(
      requesterTerminalId,
      requestId,
      kLibraryImportCapability,
    );
    final cached = _cached(cacheKey);
    if (cached != null) {
      return cached;
    }
    if (!await tempFile.exists()) {
      return const SatelliteDataWriteResult.failure(
        'invalid_arguments',
        '上传的临时文件不存在',
      );
    }
    final stat = await tempFile.stat();
    if (stat.size <= 0) {
      return const SatelliteDataWriteResult.failure(
        'invalid_arguments',
        '上传的文件为空',
      );
    }
    if (stat.size > LibraryService.maxFileBytes) {
      return const SatelliteDataWriteResult.failure('too_large', '文件超过 200 MB');
    }

    final target = fileName.trim().isEmpty
        ? p.basename(tempFile.path)
        : p.basename(fileName.trim());
    final approved = await _confirm(
      capabilityId: kLibraryImportCapability,
      actionLabel: '导入到资料库',
      target: '$target（${_formatBytes(stat.size)}）',
      requesterTerminalId: requesterTerminalId,
      requesterName: requesterName,
      transport: 'cloud',
    );
    if (!approved) {
      return const SatelliteDataWriteResult.failure('denied', '用户拒绝导入');
    }

    // 用原始文件名放进独立临时目录，确保资料库按后缀分桶、保留显示名。
    final stagingDir = await Directory.systemTemp.createTemp(
      'lgroup_satellite_upload_',
    );
    final staged = File(p.join(stagingDir.path, target));
    SatelliteDataWriteResult result;
    try {
      await tempFile.copy(staged.path);
      final imported = await _importLibrary(<String>[staged.path]);
      result = _libraryResult(imported);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'SatelliteWrite',
        '上传文件导入资料库失败',
        error: error,
        stackTrace: stackTrace,
      );
      result = const SatelliteDataWriteResult.failure('failed', '资料库导入失败');
    } finally {
      try {
        await stagingDir.delete(recursive: true);
      } catch (_) {}
    }
    _audit(
      capabilityId: kLibraryImportCapability,
      requesterTerminalId: requesterTerminalId,
      result: result,
      summary: 'files=1',
      transport: 'cloud',
    );
    _store(cacheKey, result);
    return result;
  }

  bool _isSupported(String capabilityId) =>
      capabilityId == kVaultEntryCreateCapability ||
      capabilityId == kLibraryImportCapability;

  Future<SatelliteDataWriteResult> _createVaultEntry({
    required Map<String, dynamic> args,
    required String requesterTerminalId,
    required String requesterName,
    required String transport,
  }) async {
    final inserter = vaultInserter;
    final repository = inserter == null ? vaultRepositoryProvider() : null;
    if (inserter == null && repository == null) {
      return const SatelliteDataWriteResult.failure(
        'vault_locked',
        '主终端保险箱尚未解锁，请先在主终端解锁后重试',
      );
    }
    final title = _stringArg(args, 'title').trim();
    if (title.isEmpty) {
      return const SatelliteDataWriteResult.failure(
        'invalid_arguments',
        'title 不能为空',
      );
    }
    final optionsResult = _parseOptions(args['options']);
    if (optionsResult.error != null) {
      return SatelliteDataWriteResult.failure(
        'invalid_arguments',
        optionsResult.error!,
      );
    }
    final options = optionsResult.options;
    final username = _stringArg(args, 'username');
    final group = _stringArg(args, 'group').trim();
    final targetParts = <String>[
      title,
      if (group.isNotEmpty) '分组：$group',
      if (username.isNotEmpty) '账号：$username',
    ];
    final approved = await _confirm(
      capabilityId: kVaultEntryCreateCapability,
      actionLabel: '添加保险箱凭据',
      target: targetParts.join(' · '),
      requesterTerminalId: requesterTerminalId,
      requesterName: requesterName,
      transport: transport,
    );
    if (!approved) {
      return const SatelliteDataWriteResult.failure('denied', '用户拒绝写入保险箱');
    }

    final now = _now;
    final entry = PasswordEntry(
      title: title,
      username: username,
      password: _stringArg(args, 'password'),
      notes: _stringArg(args, 'notes'),
      website: _stringArg(args, 'website').trim(),
      group: group,
      options: options ?? const <PasswordOption>[],
      ownerPlugin: 'satellite:${requesterTerminalId.trim()}',
      createdAt: now,
      updatedAt: now,
    );
    SatelliteDataWriteResult result;
    try {
      final id = await (inserter != null
          ? inserter(entry)
          : repository!.insert(entry));
      result = SatelliteDataWriteResult(
        ok: true,
        data: <String, Object?>{
          'entryId': id,
          'title': entry.title,
          'group': entry.group,
        },
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'SatelliteWrite',
        '写入保险箱失败',
        error: error,
        stackTrace: stackTrace,
      );
      result = const SatelliteDataWriteResult.failure('failed', '写入保险箱失败');
    }
    _audit(
      capabilityId: kVaultEntryCreateCapability,
      requesterTerminalId: requesterTerminalId,
      result: result,
      summary: 'entryId=${result.data['entryId'] ?? ''}',
      transport: transport,
    );
    return result;
  }

  Future<SatelliteDataWriteResult> _importLibraryPaths({
    required Map<String, dynamic> args,
    required String requesterTerminalId,
    required String requesterName,
    required String transport,
  }) async {
    final rawPaths = args['paths'];
    if (rawPaths is! List || rawPaths.isEmpty) {
      return const SatelliteDataWriteResult.failure(
        'invalid_arguments',
        'paths 必须是非空字符串数组',
      );
    }
    final paths = <String>[];
    for (final raw in rawPaths) {
      if (raw is! String || raw.trim().isEmpty) {
        return const SatelliteDataWriteResult.failure(
          'invalid_arguments',
          'paths 必须是非空字符串数组',
        );
      }
      final checked = _validateImportPath(raw.trim());
      if (checked == null) {
        return const SatelliteDataWriteResult.failure(
          'path_not_allowed',
          '不允许导入该路径',
        );
      }
      paths.add(checked);
    }
    final approved = await _confirm(
      capabilityId: kLibraryImportCapability,
      actionLabel: '导入到资料库',
      target: paths.map(p.basename).join('、'),
      requesterTerminalId: requesterTerminalId,
      requesterName: requesterName,
      transport: transport,
    );
    if (!approved) {
      return const SatelliteDataWriteResult.failure('denied', '用户拒绝导入');
    }
    SatelliteDataWriteResult result;
    try {
      final imported = await _importLibrary(paths);
      result = _libraryResult(imported);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'SatelliteWrite',
        '导入资料库失败',
        error: error,
        stackTrace: stackTrace,
      );
      result = const SatelliteDataWriteResult.failure('failed', '资料库导入失败');
    }
    _audit(
      capabilityId: kLibraryImportCapability,
      requesterTerminalId: requesterTerminalId,
      result: result,
      summary: 'paths=${paths.length}',
      transport: transport,
    );
    return result;
  }

  /// 校验待导入路径：返回真实路径，非法返回 null。
  ///
  /// 拒绝非绝对路径、保险箱目录、资料库目录与 `do_builder.db`，并解析符号
  /// 链接后再判断一次，防止借链接逃逸。
  String? _validateImportPath(String raw) {
    if (!p.isAbsolute(raw)) {
      return null;
    }
    String resolved;
    try {
      resolved = File(raw).resolveSymbolicLinksSync();
    } catch (_) {
      try {
        final parent = Directory(File(raw).parent.path);
        resolved = p.join(parent.resolveSymbolicLinksSync(), p.basename(raw));
      } catch (_) {
        return null;
      }
    }
    if (_isProtectedPath(raw) || _isProtectedPath(resolved)) {
      return null;
    }
    return resolved;
  }

  bool _isProtectedPath(String path) {
    final normalized = p.normalize(p.absolute(path));
    final root = p.normalize(p.absolute(dataDirectory.path));
    if (p.equals(normalized, p.join(root, 'do_builder.db'))) {
      return true;
    }
    for (final dir in const <String>[
      'vault_folders',
      'vault_workspaces',
      'library',
    ]) {
      if (p.isWithin(p.join(root, dir), normalized) ||
          p.equals(p.join(root, dir), normalized)) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _confirm({
    required String capabilityId,
    required String actionLabel,
    required String target,
    required String requesterTerminalId,
    required String requesterName,
    required String transport,
  }) async {
    final confirmer = this.confirmer;
    if (confirmer == null) {
      return false;
    }
    try {
      return await confirmer(
        SatelliteWriteConfirmation(
          capabilityId: capabilityId,
          actionLabel: actionLabel,
          target: target,
          requesterTerminalId: requesterTerminalId,
          requesterName: requesterName,
          transport: transport,
        ),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'SatelliteWrite',
        '写确认异常，按拒绝处理',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<LibraryImportResult> _importLibrary(List<String> paths) {
    final importer = libraryImporter;
    if (importer != null) {
      return importer(paths, sourceKind: 'satellite');
    }
    return libraryServiceProvider().importPaths(paths, sourceKind: 'satellite');
  }

  SatelliteDataWriteResult _libraryResult(LibraryImportResult imported) {
    return SatelliteDataWriteResult(
      ok: true,
      data: <String, Object?>{
        'added': imported.added,
        'duplicates': imported.duplicates,
        'skipped': imported.skipped,
        'failed': imported.failed,
        'hasChanges': imported.hasChanges,
        'summary': imported.summaryText,
        'items': <Object?>[
          for (final item in imported.items) _publicLibraryItem(item),
        ],
        'errors': <Object?>[...imported.errors],
      },
    );
  }

  Map<String, Object?> _publicLibraryItem(LibraryItem item) =>
      <String, Object?>{
        'id': item.id,
        'bucket': item.bucket.name,
        'fileName': item.fileName,
        'mime': item.mime,
        'sizeBytes': item.sizeBytes,
      };

  String _cacheKey(String requester, String requestId, String capabilityId) {
    final id = requestId.trim();
    if (id.isEmpty) {
      return '';
    }
    return '${requester.trim()}|$id|$capabilityId';
  }

  SatelliteDataWriteResult? _cached(String key) {
    if (key.isEmpty) {
      return null;
    }
    final now = _now;
    _completed.removeWhere((_, entry) => !entry.expiresAt.isAfter(now));
    return _completed[key]?.result;
  }

  void _store(String key, SatelliteDataWriteResult result) {
    if (key.isEmpty || !result.ok) {
      return;
    }
    _completed[key] = _CachedWrite(result, _now.add(_idempotencyTtl));
  }

  void _audit({
    required String capabilityId,
    required String requesterTerminalId,
    required SatelliteDataWriteResult result,
    required String summary,
    required String transport,
  }) {
    // 审计只记元数据，绝不写 args / 密码 / secret 选项 / 文件内容。
    AppLogger.instance.info(
      'SatelliteWrite',
      'capability=$capabilityId transport=$transport '
          'requester=$requesterTerminalId '
          'ok=${result.ok} code=${result.code} $summary',
    );
  }

  static String _stringArg(Map<String, dynamic> args, String key) {
    final value = args[key];
    return value is String ? value : '';
  }

  static _ParsedOptions _parseOptions(Object? raw) {
    if (raw == null) {
      return const _ParsedOptions(<PasswordOption>[]);
    }
    if (raw is! List) {
      return const _ParsedOptions(null, error: 'options 必须是数组');
    }
    final options = <PasswordOption>[];
    for (final item in raw) {
      if (item is! Map) {
        return const _ParsedOptions(null, error: 'options 每项必须是对象');
      }
      final map = Map<String, dynamic>.from(item);
      if (map.containsKey('cliReadable')) {
        return const _ParsedOptions(null, error: '分身不允许设置 cliReadable');
      }
      final key = _stringArg(map, 'key').trim();
      final value = _stringArg(map, 'value');
      if (key.isEmpty) {
        return const _ParsedOptions(null, error: 'options.key 不能为空');
      }
      final secret = map['secret'] == true;
      final normalized = secret ? normalizeSecretText(value) : value;
      final issue = secret ? secretTextIssue(normalized) : null;
      if (issue != null) {
        return _ParsedOptions(null, error: issue);
      }
      options.add(PasswordOption(key: key, value: normalized, secret: secret));
    }
    return _ParsedOptions(options);
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes B';
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _ParsedOptions {
  const _ParsedOptions(this.options, {this.error});

  final List<PasswordOption>? options;
  final String? error;
}
