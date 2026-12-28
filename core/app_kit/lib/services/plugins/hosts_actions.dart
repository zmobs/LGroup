import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../hosts_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// hosts 动作的公共基类：系统文件写入只允许官方插件调用。
abstract class HostsActionHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  Set<String> get requiredPermissions => const <String>{'files'};
  const HostsActionHandler({this.service});

  /// 测试可注入假服务；为空时使用真实 hosts 文件与数据目录备份。
  final HostsService? service;

  HostsService _service(PluginInvocationContext context) {
    return service ??
        HostsService(
          backupDirectory: Directory(
            p.join(context.dataDirectory.path, 'hosts_backups'),
          ),
        );
  }
}

/// 读取 hosts 文件、解析条目与当前权限状态。
final class HostsLoadHandler extends HostsActionHandler {
  const HostsLoadHandler({super.service});

  @override
  String get id => 'hosts.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = _service(context);
    try {
      final snapshot = await service.read();
      final elevated = await service.isElevated();
      final entries = HostsService.parse(snapshot.text);
      return PluginActionResult(
        state: _hostsState(
          entries: entries,
          text: snapshot.text,
          filePath: service.filePath,
          exists: snapshot.exists,
          elevated: elevated,
        ),
        form: <String, Object?>{
          'text': snapshot.text,
          'view': 'entries',
          'addOpen': false,
          'editOpen': false,
          'add': <String, Object?>{
            'ip': '127.0.0.1',
            'hostnames': '',
            'comment': '',
          },
        },
      );
    } on HostsException catch (error) {
      return PluginActionResult.failure(error.message, code: 'hosts_failed');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hosts',
        '声明式插件读取 hosts 失败',
        error: error,
        stackTrace: stackTrace,
      );
      return PluginActionResult.failure(
        '读取 hosts 文件失败：$error',
        code: 'hosts_failed',
      );
    }
  }
}

/// 把编辑器里的文本写入系统 hosts 文件；没有权限时由宿主申请 UAC。
final class HostsSaveHandler extends HostsActionHandler
    implements PluginActionTimeoutAware {
  const HostsSaveHandler({super.service});

  @override
  String get id => 'hosts.save';

  @override
  Duration get timeout => const Duration(minutes: 10);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final text = params['text'];
    if (text is! String) {
      return const PluginActionResult.failure(
        'hosts 文本参数不合法',
        code: 'bad_params',
      );
    }
    if (text.length > 1024 * 1024) {
      return const PluginActionResult.failure(
        'hosts 内容过大（上限 1 MiB）',
        code: 'bad_params',
      );
    }
    final service = _service(context);
    try {
      context.report(
        form: <String, Object?>{'text': text},
        state: <String, Object?>{'saving': true},
      );
      final result = await service.save(text);
      final snapshot = await service.read();
      final entries = HostsService.parse(snapshot.text);
      final elevated = await service.isElevated();
      final backupName = result.backupPath == null
          ? ''
          : '，原文件已备份为 ${p.basename(result.backupPath!)}';
      return PluginActionResult(
        state: <String, Object?>{
          ..._hostsState(
            entries: entries,
            text: snapshot.text,
            filePath: service.filePath,
            exists: snapshot.exists,
            elevated: elevated,
          ),
          'saving': false,
        },
        form: <String, Object?>{'text': snapshot.text, 'view': 'entries'},
        toast: 'hosts 已保存${result.elevated ? '（管理员权限）' : ''}$backupName',
      );
    } on HostsException catch (error) {
      return PluginActionResult.failure(error.message, code: 'hosts_failed');
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Hosts',
        '声明式插件保存 hosts 失败',
        error: error,
        stackTrace: stackTrace,
      );
      return PluginActionResult(
        state: <String, Object?>{'saving': false},
        message: '保存 hosts 文件失败：$error',
        code: 'hosts_failed',
      );
    }
  }
}

/// 对编辑器文本做结构化的启用/停用、删除、新增、编辑。
///
/// 只修改传入的文本，不直接写磁盘；页面再调 `hosts.save` 落盘。这样行内操作
/// 与源码编辑共用同一份未保存内容，也不会接受任意路径参数。
final class HostsApplyHandler extends HostsActionHandler {
  const HostsApplyHandler({super.service});

  @override
  String get id => 'hosts.apply';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final text = params['text'];
    if (text is! String) {
      return const PluginActionResult.failure(
        'hosts 文本参数不合法',
        code: 'bad_params',
      );
    }
    if (text.length > 1024 * 1024) {
      return const PluginActionResult.failure(
        'hosts 内容过大（上限 1 MiB）',
        code: 'bad_params',
      );
    }
    final op = params['op'];
    if (op is! String) {
      return const PluginActionResult.failure(
        '缺少 hosts 操作类型',
        code: 'bad_params',
      );
    }

    final updated = switch (op) {
      'toggle' => _toggle(text, params),
      'delete' => _delete(text, params),
      'add' => _add(text, params),
      'update' => _update(text, params),
      _ => null,
    };
    if (updated == null) {
      return const PluginActionResult.failure(
        'hosts 操作参数不合法，请重新加载后再试',
        code: 'bad_params',
      );
    }

    final entries = HostsService.parse(updated);
    return PluginActionResult(
      state: <String, Object?>{
        ..._hostsState(
          entries: entries,
          text: updated,
          filePath: null,
          exists: true,
        ),
        'dirty': true,
      },
      form: <String, Object?>{
        'text': updated,
        'addOpen': false,
        'editOpen': false,
        'dirty': true,
      },
      toast: '已修改，保存后才会写入系统 hosts 文件',
    );
  }
}

String? _toggle(String text, Map<String, Object?> params) {
  final entry = _entryFromParams(params['entry']);
  final enabled = params['enabled'];
  if (entry == null || enabled is! bool) {
    return null;
  }
  final current = _findEntry(text, entry);
  if (current == null) {
    return null;
  }
  return HostsService.setEntryEnabled(text, current, enabled);
}

String? _delete(String text, Map<String, Object?> params) {
  final entry = _entryFromParams(params['entry']);
  if (entry == null) {
    return null;
  }
  final current = _findEntry(text, entry);
  if (current == null) {
    return null;
  }
  return HostsService.removeEntry(text, current);
}

String? _add(String text, Map<String, Object?> params) {
  final draft = _draftFromParams(params);
  if (draft == null) {
    return null;
  }
  return HostsService.appendEntry(
    text,
    ip: draft.ip,
    hostnames: draft.hostnames,
    comment: draft.comment,
  );
}

String? _update(String text, Map<String, Object?> params) {
  final entry = _entryFromParams(params['entry']);
  final draft = _draftFromParams(params);
  if (entry == null || draft == null) {
    return null;
  }
  final current = _findEntry(text, entry);
  if (current == null) {
    return null;
  }
  return HostsService.replaceEntry(
    text,
    current,
    ip: draft.ip,
    hostnames: draft.hostnames,
    comment: draft.comment,
  );
}

HostsEntry? _findEntry(String text, HostsEntry target) {
  for (final entry in HostsService.parse(text)) {
    if (entry.lineIndex == target.lineIndex &&
        entry.ip == target.ip &&
        entry.hostnameText == target.hostnameText) {
      return entry;
    }
  }
  return null;
}

HostsEntry? _entryFromParams(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final lineIndex = raw['lineIndex'];
  final ip = raw['ip'];
  if (lineIndex is! int || ip is! String) {
    return null;
  }
  final hostnames = _hostnames(raw['hostnames'] ?? raw['hostnameText']);
  if (hostnames.isEmpty) {
    return null;
  }
  final enabled = raw['enabled'] == true;
  final comment = raw['comment'];
  return HostsEntry(
    lineIndex: lineIndex,
    ip: ip,
    hostnames: hostnames,
    enabled: enabled,
    comment: comment is String && comment.trim().isNotEmpty
        ? comment.trim()
        : null,
  );
}

_HostsDraft? _draftFromParams(Map<String, Object?> params) {
  final ip = params['ip'];
  if (ip is! String) {
    return null;
  }
  final hostnames = _hostnames(params['hostnames']);
  final comment = params['comment'];
  return _validatedDraft(
    ip: ip,
    hostnames: hostnames,
    comment: comment is String ? comment : '',
  );
}

_HostsDraft? _validatedDraft({
  required String ip,
  required List<String> hostnames,
  required String comment,
}) {
  final trimmedIp = ip.trim();
  if (trimmedIp.isEmpty ||
      trimmedIp.length > 64 ||
      InternetAddress.tryParse(trimmedIp) == null) {
    return null;
  }
  if (hostnames.isEmpty || hostnames.length > 32) {
    return null;
  }
  for (final hostname in hostnames) {
    if (hostname.isEmpty ||
        hostname.length > 253 ||
        hostname.contains('#') ||
        hostname.contains('/') ||
        hostname.contains(r'\') ||
        hostname.contains('\n') ||
        hostname.contains('\r')) {
      return null;
    }
  }
  final trimmedComment = comment.trim();
  if (trimmedComment.length > 200 ||
      trimmedComment.contains('\n') ||
      trimmedComment.contains('\r')) {
    return null;
  }
  return _HostsDraft(
    ip: trimmedIp,
    hostnames: hostnames,
    comment: trimmedComment.isEmpty ? null : trimmedComment,
  );
}

List<String> _hostnames(Object? raw) {
  if (raw is List) {
    return <String>[
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }
  if (raw is String) {
    return raw
        .split(RegExp(r'[\s,，]+'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
  }
  return const <String>[];
}

Map<String, Object?> _hostsState({
  required List<HostsEntry> entries,
  required String? filePath,
  required bool exists,
  String? text,
  bool? elevated,
}) {
  final enabledCount = entries.where((entry) => entry.enabled).length;
  final state = <String, Object?>{
    'entries': <Map<String, Object?>>[
      for (final entry in entries)
        <String, Object?>{
          'lineIndex': entry.lineIndex,
          'ip': entry.ip,
          'hostnames': entry.hostnames,
          'hostnameText': entry.hostnameText,
          'comment': entry.comment ?? '',
          'enabled': entry.enabled,
          'statusLabel': entry.enabled ? '已启用' : '已停用',
        },
    ],
    'count': entries.length,
    'enabledCount': enabledCount,
    'exists': exists,
    'filePath': filePath ?? '',
    'dirty': false,
    'saving': false,
  };
  if (text != null) {
    state['text'] = text;
  }
  if (elevated != null) {
    state['elevated'] = elevated;
    state['elevatedLabel'] = elevated ? '管理员权限' : '保存时需授权';
  }
  return state;
}

final class _HostsDraft {
  const _HostsDraft({
    required this.ip,
    required this.hostnames,
    required this.comment,
  });

  final String ip;
  final List<String> hostnames;
  final String? comment;
}
