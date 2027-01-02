import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:lgroup_hub_core/hub_core.dart';

import 'ctl_command_registry.dart';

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

/// 访问主终端 Hub daemon 回环控制端点的 CLI 命令（`lgctl hub ...`）。
///
/// 通过 `context.dataDirectory` 现算端点文件，不缓存目录；Hub 未运行时返回
/// `not_ready`（提示先启动主终端服务）。
List<CtlCommand> buildHubCtlCommands() {
  CtlCommand command({
    required String name,
    required String action,
    required String summary,
    required CtlRisk risk,
    Map<String, Object?>? params,
    bool supportsDryRun = false,
    required Future<Map<String, Object?>> Function(
      HubControlClient client,
      CtlInvokeContext context,
    )
    run,
  }) {
    return CtlCommand(
      descriptor: CtlCommandDescriptor(
        name: name,
        domain: 'hub',
        action: action,
        summary: summary,
        params: params ?? _schema(const <String, Object?>{}),
        risk: risk,
        supportsDryRun: supportsDryRun,
      ),
      handler: (context) async {
        final client = HubControlClient(
          HubPaths(context.dataDirectory.path),
          timeout: const Duration(seconds: 3),
        );
        try {
          return await run(client, context);
        } on HubNotRunningException catch (error) {
          throw CtlException(
            CtlErrorCodes.notReady,
            error.message,
            hint: '请先启动主终端服务（登录自启或运行部署脚本）',
          );
        } on HubControlException catch (error) {
          throw CtlException(
            error.code == 'not_running' || error.code == 'unknown_command'
                ? CtlErrorCodes.notReady
                : CtlErrorCodes.badResponse,
            error.message,
          );
        } finally {
          client.close();
        }
      },
    );
  }

  return <CtlCommand>[
    command(
      name: 'hub.status',
      action: 'status',
      summary: '查看主终端服务状态（hubId / 设备公钥 / 链路 / 任务计数 / 模型配置）',
      risk: CtlRisk.read,
      run: (client, context) async {
        final result = await client.status();
        return Map<String, Object?>.from(result);
      },
    ),
    command(
      name: 'hub.sync',
      action: 'sync',
      summary: '与主终端 Hub 对账并补拉链路/设备/任务状态；--flush 重放待处理任务并收敛过期项',
      risk: CtlRisk.read,
      params: _schema(<String, Object?>{
        'flush': <String, Object?>{'type': 'boolean'},
      }),
      run: (client, context) async {
        final flush = context.boolArg('flush');
        final status = await client.status();
        final satellites = await client.invoke('hub.satellites.list');
        final links = await client.invoke('hub.link.status');
        final tasks = await client.invoke(
          'task.list',
          args: <String, dynamic>{'limit': 100},
        );
        final pending = await client.invoke('task.confirm.pending');
        final rawLinks = links['peers'];
        Map<String, Object?>? flushResult;
        if (flush) {
          final sweep = await client.invoke('task.sweep');
          final redispatched = <String, Object?>{};
          if (rawLinks is List) {
            for (final item in rawLinks) {
              if (item is! Map) {
                continue;
              }
              final peerId = '${item['peerId'] ?? ''}'.trim();
              if (peerId.isEmpty) {
                continue;
              }
              final result = await client.invoke(
                'task.redispatch',
                args: <String, dynamic>{'peerId': peerId},
              );
              redispatched[peerId] = result['count'] ?? 0;
            }
          }
          flushResult = <String, Object?>{
            'sweep': sweep,
            'redispatched': redispatched,
          };
        }
        return <String, Object?>{
          'synced': true,
          'hubId': status['hubId'] ?? '',
          'alive': status['alive'] ?? true,
          'satellites': satellites['satellites'] ?? <Object?>[],
          'links': rawLinks ?? <Object?>[],
          'tasks': tasks['tasks'] ?? <Object?>[],
          'pendingConfirmations': pending['confirmations'] ?? <Object?>[],
          'flushed': flushResult != null,
          'flush': ?flushResult,
        };
      },
    ),
    command(
      name: 'hub.backup.status',
      action: 'backup.status',
      summary:
          '查看可选加密备份状态（enabled / cloudReachable / outboxPending / lastAckAt）',
      risk: CtlRisk.read,
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.status'),
        );
      },
    ),
    command(
      name: 'hub.backup.run',
      action: 'backup.run',
      summary: '立即执行一次增量加密快照并入队（可选随后上传云端）',
      risk: CtlRisk.write,
      params: _schema(<String, Object?>{
        'upload': <String, Object?>{'type': 'boolean'},
      }),
      run: (client, context) async {
        final args = <String, dynamic>{};
        if (context.args.containsKey('upload')) {
          args['upload'] = context.boolArg('upload');
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.run', args: args),
        );
      },
    ),
    command(
      name: 'hub.backup.push',
      action: 'backup.push',
      summary: '把 backup_outbox 中待发送的密文块上传云端暂存（失败自动退避重试）',
      risk: CtlRisk.write,
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.push'),
        );
      },
    ),
    command(
      name: 'hub.backup.verify',
      action: 'backup.verify',
      summary: '恢复前校验：解密校验本地 outbox 或云端密文块，可选导出明文逻辑行',
      risk: CtlRisk.read,
      params: _schema(<String, Object?>{
        'source': <String, Object?>{
          'type': 'string',
          'enum': <String>['outbox', 'cloud'],
        },
        'exportPath': <String, Object?>{'type': 'string'},
      }),
      run: (client, context) async {
        final args = <String, dynamic>{};
        final source = context.stringArg('source');
        if (source != null && source.trim().isNotEmpty) {
          args['source'] = source.trim();
        }
        final exportPath = context.stringArg('exportPath');
        if (exportPath != null && exportPath.trim().isNotEmpty) {
          args['exportPath'] = exportPath.trim();
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.verify', args: args),
        );
      },
    ),
    command(
      name: 'hub.backup.restore',
      action: 'backup.restore',
      summary: '用户发起恢复写回：解密校验 outbox/cloud 密文块并按 entity/entity_id/rev 单调写回 hub.db（支持 --dry-run / 指定目标库 / 失败回滚）',
      risk: CtlRisk.destructive,
      supportsDryRun: true,
      params: _schema(<String, Object?>{
        'source': <String, Object?>{
          'type': 'string',
          'enum': <String>['outbox', 'cloud'],
        },
        'hubId': <String, Object?>{'type': 'string'},
        'token': <String, Object?>{'type': 'string'},
        'targetPath': <String, Object?>{'type': 'string'},
        'dryRun': <String, Object?>{'type': 'boolean'},
        'conflictPolicy': <String, Object?>{
          'type': 'string',
          'enum': <String>['monotonic_rev'],
        },
      }),
      run: (client, context) async {
        final args = <String, dynamic>{};
        for (final key in const <String>[
          'source',
          'hubId',
          'token',
          'targetPath',
          'conflictPolicy',
        ]) {
          final value = context.stringArg(key);
          if (value != null && value.trim().isNotEmpty) {
            args[key] = value.trim();
          }
        }
        if (context.args.containsKey('dryRun')) {
          args['dryRun'] = context.boolArg('dryRun');
        } else if (context.dryRun) {
          args['dryRun'] = true;
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.restore', args: args),
        );
      },
    ),
    command(
      name: 'hub.backup.restoreAttachments',
      action: 'backup.restoreAttachments',
      summary: '用户发起附件加密备份恢复：按 sha256 解密校验云端/出站附件清单与分块并原子写回附件仓（已存在跳过、损坏拒绝，支持 --dry-run）',
      risk: CtlRisk.destructive,
      supportsDryRun: true,
      params: _schema(<String, Object?>{
        'source': <String, Object?>{
          'type': 'string',
          'enum': <String>['outbox', 'cloud'],
        },
        'hubId': <String, Object?>{'type': 'string'},
        'token': <String, Object?>{'type': 'string'},
        'dryRun': <String, Object?>{'type': 'boolean'},
      }),
      run: (client, context) async {
        final args = <String, dynamic>{};
        for (final key in const <String>['source', 'hubId', 'token']) {
          final value = context.stringArg(key);
          if (value != null && value.trim().isNotEmpty) {
            args[key] = value.trim();
          }
        }
        if (context.args.containsKey('dryRun')) {
          args['dryRun'] = context.boolArg('dryRun');
        } else if (context.dryRun) {
          args['dryRun'] = true;
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.backup.restore-attachments', args: args),
        );
      },
    ),
    command(
      name: 'hub.satellites',
      action: 'satellites',
      summary: '列出 Hub 本地分身/设备统一记录（状态/在线/传输/版本/审批策略）',
      risk: CtlRisk.read,
      params: _schema(<String, Object?>{
        'includeRevoked': <String, Object?>{'type': 'boolean'},
      }),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.satellites.list',
            args: <String, dynamic>{
              'includeRevoked': context.boolArg('includeRevoked'),
            },
          ),
        );
      },
    ),
    command(
      name: 'hub.satellite.create',
      action: 'satellite.create',
      summary: '新建待安装分身记录并生成一次性 join code（明文只返回这一次）',
      risk: CtlRisk.write,
      params: _schema(
        <String, Object?>{
          'label': <String, Object?>{'type': 'string', 'minLength': 1},
          'platform': <String, Object?>{'type': 'string', 'minLength': 1},
          'arch': <String, Object?>{'type': 'string'},
        },
        required: <String>['label', 'platform'],
      ),
      run: (client, context) async {
        final args = <String, dynamic>{
          'label': context.stringArg('label') ?? '',
          'platform': context.stringArg('platform') ?? '',
        };
        final arch = context.stringArg('arch');
        if (arch != null && arch.trim().isNotEmpty) {
          args['arch'] = arch.trim();
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.satellites.create', args: args),
        );
      },
    ),
    command(
      name: 'hub.satellite.rotate',
      action: 'satellite.rotate',
      summary: '为分身记录换一条一次性 join code（旧码立即失效）',
      risk: CtlRisk.write,
      params: _schema(
        <String, Object?>{
          'id': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['id'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.satellites.rotate',
            args: <String, dynamic>{'id': context.stringArg('id') ?? ''},
          ),
        );
      },
    ),
    command(
      name: 'hub.satellite.revoke',
      action: 'satellite.revoke',
      summary: '撤销分身/设备信任并断开链路（保留记录与审计）',
      risk: CtlRisk.destructive,
      params: _schema(
        <String, Object?>{
          'id': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['id'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.satellites.revoke',
            args: <String, dynamic>{'id': context.stringArg('id') ?? ''},
          ),
        );
      },
    ),
    command(
      name: 'hub.satellite.restore',
      action: 'satellite.restore',
      summary: '恢复被撤销的分身/设备信任',
      risk: CtlRisk.write,
      params: _schema(
        <String, Object?>{
          'id': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['id'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.satellites.restore',
            args: <String, dynamic>{'id': context.stringArg('id') ?? ''},
          ),
        );
      },
    ),
    command(
      name: 'hub.satellite.remove',
      action: 'satellite.remove',
      summary: '删除分身记录、对应设备名册行与信任 pin 并断开链路',
      risk: CtlRisk.destructive,
      params: _schema(
        <String, Object?>{
          'id': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['id'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.satellites.remove',
            args: <String, dynamic>{'id': context.stringArg('id') ?? ''},
          ),
        );
      },
    ),
  ];
}
