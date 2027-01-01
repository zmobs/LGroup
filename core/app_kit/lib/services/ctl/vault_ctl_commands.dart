import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

import '../../models/password_entry.dart';
import '../../models/vault_folder.dart';
import '../vault/vault_folder_service.dart';
import '../vault/vault_gateway.dart';
import 'ctl_command_registry.dart';

class VaultCtlSources {
  const VaultCtlSources({required this.folders, this.gateway});

  final VaultFolderService? Function() folders;
  final VaultGateway? gateway;
}

Map<String, Object?> _schema(
  Map<String, Object?> properties, {
  List<String> required = const <String>[],
}) {
  return <String, Object?>{
    'type': 'object',
    'properties': properties,
    'required': required,
    'additionalProperties': false,
  };
}

Map<String, Object?> _str() => <String, Object?>{'type': 'string'};
Map<String, Object?> _bool() => <String, Object?>{'type': 'boolean'};
Map<String, Object?> _pos() => <String, Object?>{
  'type': 'array',
  'items': <String, Object?>{'type': 'string'},
};

T _require<T>(T? value, String service) {
  if (value == null) {
    throw CtlException(CtlErrorCodes.notReady, '$service 尚未就绪（保险箱未解锁或未登录）');
  }
  return value;
}

String _argument(
  CtlInvokeContext context,
  String key,
  int position, {
  bool required = true,
}) {
  final direct = context.stringArg(key);
  if (direct != null && direct.trim().isNotEmpty) {
    return direct.trim();
  }
  final positional = context.positional();
  if (positional.length > position && positional[position].trim().isNotEmpty) {
    return positional[position].trim();
  }
  if (required) {
    throw CtlException(CtlErrorCodes.invalidArgs, '缺少必填参数：$key（或位置参数）');
  }
  return '';
}

int _entryId(CtlInvokeContext context) {
  final raw = _argument(context, 'id', 0);
  final parsed = int.tryParse(raw);
  if (parsed == null) {
    throw CtlException(CtlErrorCodes.invalidArgs, '凭据 id 必须是整数：$raw');
  }
  return parsed;
}

Map<String, Object?> _folderJson(
  VaultFolderService service,
  VaultFolder folder,
) {
  final mounted = service.isMountedFolder(folder.id);
  final until = service.plaintextUntilFor(folder.id);
  return <String, Object?>{
    'id': folder.id,
    'name': folder.name,
    'slug': folder.slug,
    'createdAt': folder.createdAt.toIso8601String(),
    'mounted': mounted,
    'fileCount': service.fileCountFor(folder.id),
    if (mounted) 'path': service.pathFor(folder.id),
    if (until != null) 'plaintextUntil': until.toIso8601String(),
  };
}

/// 需要明文阶段的操作先给出明确提示，而不是让底层报「未挂载」。
void _requirePlaintext(VaultFolderService service, String folderId) {
  if (!service.isMountedFolder(folderId)) {
    throw CtlException(
      CtlErrorCodes.notReady,
      '文件夹凭据未进入明文阶段：$folderId',
      hint: '先执行 vault.folders.mount $folderId（默认 60 分钟后自动加密）',
    );
  }
}

Map<String, Object?> _entrySummary(PasswordEntry entry) {
  return <String, Object?>{
    'id': entry.id,
    'title': entry.title,
    'username': entry.username,
    'website': entry.website,
    'email': entry.email,
    'phone': entry.phone,
    'group': entry.group,
    'hasPassword': entry.password.isNotEmpty,
    'optionCount': entry.options.length,
    'createdAt': entry.createdAt.toIso8601String(),
    'updatedAt': entry.updatedAt.toIso8601String(),
  };
}

Map<String, Object?> _entryFull(PasswordEntry entry, {required bool reveal}) {
  return <String, Object?>{
    ..._entrySummary(entry),
    'password': reveal ? entry.password : '***',
    'notes': reveal ? entry.notes : (entry.notes.isEmpty ? '' : '***'),
    'options': <Object?>[
      for (final option in entry.options)
        <String, Object?>{
          'key': option.key,
          'secret': option.secret,
          'cliReadable': option.cliReadable,
          'value': reveal ? option.value : '***',
        },
    ],
  };
}

CtlException _mapVaultError(Object error) {
  if (error is CtlException) {
    return error;
  }
  if (error is VaultApiException) {
    final code = switch (error.code) {
      'vault_locked' => CtlErrorCodes.vaultLocked,
      'not_found' => CtlErrorCodes.notFound,
      'bad_params' || 'invalid_arguments' => CtlErrorCodes.invalidArgs,
      'forbidden' || 'denied' => CtlErrorCodes.grantScopeDenied,
      _ => CtlErrorCodes.internal,
    };
    return CtlException(code, error.message);
  }
  if (error is ArgumentError) {
    return CtlException(CtlErrorCodes.invalidArgs, '${error.message}');
  }
  if (error is FileSystemException) {
    final message = error.message;
    final code = message.contains('不存在')
        ? CtlErrorCodes.notFound
        : (message.contains('已存在')
              ? CtlErrorCodes.conflict
              : CtlErrorCodes.invalidArgs);
    return CtlException(code, message);
  }
  if (error is StateError) {
    return CtlException(CtlErrorCodes.notReady, error.message);
  }
  return CtlException(CtlErrorCodes.internal, '保险箱操作失败：$error');
}

const bool _unlock = true;
const bool _account = true;
const bool _grant = true;

List<CtlCommand> buildVaultCtlCommands(VaultCtlSources sources) {
  VaultFolderService folders() => _require(sources.folders(), '文件夹凭据服务');
  final gateway = sources.gateway ?? VaultGateway.instance;
  final cliCaller = VaultCaller.cli('ctl');

  return <CtlCommand>[
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.folders.list',
        domain: 'vault',
        action: 'folders.list',
        summary: '列出文件夹凭据（需登录 + 用户授权）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
          'additionalProperties': false,
        },
        risk: CtlRisk.read,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
      ),
      handler: (context) async {
        final service = folders();
        return <String, Object?>{
          'folders': <Object?>[
            for (final folder in service.folders) _folderJson(service, folder),
          ],
        };
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.create',
        domain: 'vault',
        action: 'folders.create',
        summary: '新建空文件夹凭据',
        params: _schema(
          <String, Object?>{'name': _str()},
          required: <String>['name'],
        ),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final name = context.stringArg('name')?.trim() ?? '';
        if (context.dryRun) {
          return <String, Object?>{'dryRun': true, 'name': name};
        }
        try {
          final service = folders();
          final folder = await service.createFolder(name);
          return _folderJson(service, folder);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.import',
        domain: 'vault',
        action: 'folders.import',
        summary: '把本机目录导入为文件夹凭据（源目录保留）',
        params: _schema(<String, Object?>{
          'sourcePath': _str(),
          'name': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final sourcePath = _argument(context, 'sourcePath', 0);
        final name = context.stringArg('name');
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'sourcePath': sourcePath,
            'name': ?name,
          };
        }
        try {
          final service = folders();
          final folder = await service.importDirectory(sourcePath, name: name);
          return _folderJson(service, folder);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.mount',
        domain: 'vault',
        action: 'folders.mount',
        summary: '让文件夹凭据进入明文阶段（默认 60 分钟后自动加密）',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final service = folders();
        final folder = service.folderById(folderId);
        if (folder == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folder': _folderJson(service, folder),
            'plaintextDurationMinutes':
                service.defaultPlaintextDuration.inMinutes,
          };
        }
        try {
          await service.mountFolder(folderId);
          return _folderJson(service, folder);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.lock',
        domain: 'vault',
        action: 'folders.lock',
        summary: '立即结束明文阶段，强制落盘加密并删除明文工作目录',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final service = folders();
        final folder = service.folderById(folderId);
        if (folder == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folder': _folderJson(service, folder),
          };
        }
        try {
          await service.lockFolder(folderId);
          final updated = service.folderById(folderId);
          return updated == null
              ? <String, Object?>{'locked': folderId}
              : _folderJson(service, updated);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.extend',
        domain: 'vault',
        action: 'folders.extend',
        summary: '给明文阶段续期（倒计时重置为默认 60 分钟）',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final service = folders();
        final folder = service.folderById(folderId);
        if (folder == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folder': _folderJson(service, folder),
            'plaintextDurationMinutes':
                service.defaultPlaintextDuration.inMinutes,
          };
        }
        try {
          await service.extendPlaintext(folderId);
          final updated = service.folderById(folderId);
          return updated == null
              ? <String, Object?>{'folderId': folderId}
              : _folderJson(service, updated);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.putFile',
        domain: 'vault',
        action: 'folders.putFile',
        summary: '往文件夹凭据放入单个文件并立即同步密文',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'sourcePath': _str(),
          'relativePath': _str(),
          'overwrite': _bool(),
          'positional': _pos(),
        }),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final sourcePath = _argument(context, 'sourcePath', 1);
        final relativePath = context.stringArg('relativePath');
        final overwrite = context.boolArg('overwrite');
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folderId': folderId,
            'sourcePath': sourcePath,
            'relativePath': ?relativePath,
            'overwrite': overwrite,
          };
        }
        try {
          final service = folders();
          _requirePlaintext(service, folderId);
          await service.putFile(
            folderId,
            sourcePath,
            relativePath: relativePath,
            overwrite: overwrite,
          );
          final target = relativePath == null || relativePath.trim().isEmpty
              ? p.basename(sourcePath)
              : relativePath.trim().replaceAll('\\', '/');
          return <String, Object?>{
            'folderId': folderId,
            'path': target,
            'stored': true,
          };
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.listFiles',
        domain: 'vault',
        action: 'folders.listFiles',
        summary: '列出文件夹凭据里的文件',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.read,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final service = folders();
        if (service.folderById(folderId) == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        try {
          _requirePlaintext(service, folderId);
          return <String, Object?>{
            'folderId': folderId,
            'files': service.listFiles(folderId),
          };
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.getFile',
        domain: 'vault',
        action: 'folders.getFile',
        summary: '从文件夹凭据导出文件到本机路径',
        params: _schema(
          <String, Object?>{
            'folderId': _str(),
            'relativePath': _str(),
            'out': _str(),
            'positional': _pos(),
          },
          required: <String>['out'],
        ),
        risk: CtlRisk.read,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final relativePath = _argument(context, 'relativePath', 1);
        final out = context.stringArg('out')?.trim() ?? '';
        try {
          final service = folders();
          _requirePlaintext(service, folderId);
          final bytes = await service.exportFile(folderId, relativePath, out);
          return <String, Object?>{
            'folderId': folderId,
            'path': relativePath,
            'out': out,
            'bytes': bytes,
          };
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.rename',
        domain: 'vault',
        action: 'folders.rename',
        summary: '修改文件夹凭据显示名称（稳定路径不变）',
        params: _schema(
          <String, Object?>{
            'folderId': _str(),
            'name': _str(),
            'positional': _pos(),
          },
          required: <String>['name'],
        ),
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final name = context.stringArg('name')?.trim() ?? '';
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folderId': folderId,
            'name': name,
          };
        }
        try {
          final service = folders();
          await service.renameFolder(folderId, name);
          final folder = service.folderById(folderId);
          if (folder == null) {
            throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
          }
          return _folderJson(service, folder);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: 'vault.folders.remove',
        domain: 'vault',
        action: 'folders.remove',
        summary: '删除文件夹凭据（高危，需 --yes --force）',
        params: _schema(<String, Object?>{
          'folderId': _str(),
          'positional': _pos(),
        }),
        risk: CtlRisk.destructive,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final folderId = _argument(context, 'folderId', 0);
        final service = folders();
        final folder = service.folderById(folderId);
        if (folder == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'folder': _folderJson(service, folder),
          };
        }
        try {
          await service.removeFolder(folderId);
          return <String, Object?>{'removed': folderId};
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.items.list',
        domain: 'vault',
        action: 'items.list',
        summary: '列出密码凭据（不返回密码与备注）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'query': <String, Object?>{'type': 'string'},
          },
          'additionalProperties': false,
        },
        risk: CtlRisk.read,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
      ),
      handler: (context) async {
        final query = context.stringArg('query') ?? '';
        try {
          final entries = await gateway.listEntries(cliCaller, query: query);
          return <String, Object?>{
            'items': <Object?>[
              for (final entry in entries) _entrySummary(entry),
            ],
          };
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.items.show',
        domain: 'vault',
        action: 'items.show',
        summary: '查看密码凭据详情（默认脱敏；明文加 --reveal --yes）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'reveal': <String, Object?>{'type': 'boolean'},
            'positional': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
            },
          },
          'additionalProperties': false,
        },
        risk: CtlRisk.read,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
      ),
      handler: (context) async {
        final id = _entryId(context);
        final reveal = context.boolArg('reveal');
        if (reveal && !context.confirmed) {
          throw const CtlException(
            CtlErrorCodes.confirmationRequired,
            '输出凭据明文需要确认',
            hint: '请在命令末尾加 --yes',
          );
        }
        final PasswordEntry? entry;
        try {
          entry = await gateway.findEntry(cliCaller, id);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
        if (entry == null) {
          throw CtlException(CtlErrorCodes.notFound, '凭据不存在：$id');
        }
        return _entryFull(entry, reveal: reveal);
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.items.add',
        domain: 'vault',
        action: 'items.add',
        summary: '新增密码凭据',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'title': <String, Object?>{'type': 'string'},
            'username': <String, Object?>{'type': 'string'},
            'password': <String, Object?>{'type': 'string', 'secret': true},
            'notes': <String, Object?>{'type': 'string', 'secret': true},
            'email': <String, Object?>{'type': 'string'},
            'phone': <String, Object?>{'type': 'string'},
            'website': <String, Object?>{'type': 'string'},
            'group': <String, Object?>{'type': 'string'},
            'folderId': <String, Object?>{'type': 'string'},
          },
          'required': <String>['title'],
          'additionalProperties': false,
        },
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final title = context.stringArg('title')?.trim() ?? '';
        final folderId = context.stringArg('folderId')?.trim() ?? '';
        if (folderId.isNotEmpty && folders().folderById(folderId) == null) {
          throw CtlException(CtlErrorCodes.notFound, '文件夹凭据不存在：$folderId');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'title': title,
            if (folderId.isNotEmpty) 'folderId': folderId,
          };
        }
        final now = DateTime.now();
        final entry = PasswordEntry(
          id: null,
          title: title,
          username: context.stringArg('username') ?? '',
          password: context.stringArg('password') ?? '',
          notes: context.stringArg('notes') ?? '',
          phone: context.stringArg('phone') ?? '',
          email: context.stringArg('email') ?? '',
          website: context.stringArg('website') ?? '',
          group: context.stringArg('group') ?? '',
          options: <PasswordOption>[
            if (folderId.isNotEmpty) PasswordOption.folder(folderId),
          ],
          ownerPlugin: '',
          createdAt: now,
          updatedAt: now,
        );
        try {
          final id = await gateway.addCliEntry(cliCaller, entry);
          return <String, Object?>{
            'id': id,
            ..._entrySummary(entry.copyWith(id: id)),
          };
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.items.update',
        domain: 'vault',
        action: 'items.update',
        summary: '修改密码凭据（未提供的字段保持不变）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'title': <String, Object?>{'type': 'string'},
            'username': <String, Object?>{'type': 'string'},
            'password': <String, Object?>{'type': 'string', 'secret': true},
            'notes': <String, Object?>{'type': 'string', 'secret': true},
            'email': <String, Object?>{'type': 'string'},
            'phone': <String, Object?>{'type': 'string'},
            'website': <String, Object?>{'type': 'string'},
            'group': <String, Object?>{'type': 'string'},
            'positional': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
            },
          },
          'required': <String>['id'],
          'additionalProperties': false,
        },
        risk: CtlRisk.write,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final id = _entryId(context);
        final PasswordEntry? existing;
        try {
          existing = await gateway.findEntry(cliCaller, id);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
        if (existing == null) {
          throw CtlException(CtlErrorCodes.notFound, '凭据不存在：$id');
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'id': id,
            'title': context.stringArg('title') ?? existing.title,
          };
        }
        final updated = existing.copyWith(
          title: context.stringArg('title'),
          username: context.stringArg('username'),
          password: context.stringArg('password'),
          notes: context.stringArg('notes'),
          email: context.stringArg('email'),
          phone: context.stringArg('phone'),
          website: context.stringArg('website'),
          group: context.stringArg('group'),
          updatedAt: DateTime.now(),
        );
        try {
          await gateway.updateCliEntry(cliCaller, updated);
          return _entrySummary(updated);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'vault.items.delete',
        domain: 'vault',
        action: 'items.delete',
        summary: '删除密码凭据（高危，需 --yes --force）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
            'positional': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
            },
          },
          'additionalProperties': false,
        },
        risk: CtlRisk.destructive,
        requiresUnlock: _unlock,
        requiresAccount: _account,
        requiresVaultGrant: _grant,
        supportsDryRun: true,
      ),
      handler: (context) async {
        final id = _entryId(context);
        final PasswordEntry? existing;
        try {
          existing = await gateway.findEntry(cliCaller, id);
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
        if (existing == null) {
          throw CtlException(CtlErrorCodes.notFound, '凭据不存在：$id');
        }
        if (existing.hasFolder) {
          throw CtlException(
            CtlErrorCodes.conflict,
            '该凭据挂载了文件夹凭据，请先移除文件夹凭据才能删除凭据',
            hint: '先执行 vault.folders.remove ${existing.folderId}',
          );
        }
        if (context.dryRun) {
          return <String, Object?>{
            'dryRun': true,
            'item': _entrySummary(existing),
          };
        }
        try {
          await gateway.deleteCliEntry(cliCaller, id);
          return <String, Object?>{'deleted': id};
        } on Object catch (error) {
          throw _mapVaultError(error);
        }
      },
    ),
  ];
}
