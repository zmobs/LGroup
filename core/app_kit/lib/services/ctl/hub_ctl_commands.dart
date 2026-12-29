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
      name: 'hub.peers',
      action: 'peers',
      summary: '列出已配对终端 pin 与当前在线链路（LAN / relay）',
      risk: CtlRisk.read,
      params: _schema(<String, Object?>{
        'includeRevoked': <String, Object?>{'type': 'boolean'},
      }),
      run: (client, context) async {
        final trusted = await client.invoke(
          'hub.peers.list',
          args: <String, dynamic>{
            'includeRevoked': context.boolArg('includeRevoked'),
          },
        );
        final links = await client.invoke('hub.link.status');
        return <String, Object?>{
          'peers': trusted['peers'] ?? <Object?>[],
          'links': links['peers'] ?? <Object?>[],
        };
      },
    ),
    command(
      name: 'hub.pair',
      action: 'pair',
      summary:
          '写入已配对终端 pin（peerId / kind / publicKey，可选 name / platform / profile）',
      risk: CtlRisk.write,
      params: _schema(
        <String, Object?>{
          'peerId': <String, Object?>{'type': 'string', 'minLength': 1},
          'kind': <String, Object?>{'type': 'string', 'minLength': 1},
          'publicKey': <String, Object?>{'type': 'string', 'minLength': 1},
          'keyId': <String, Object?>{'type': 'string'},
          'name': <String, Object?>{'type': 'string'},
          'platform': <String, Object?>{'type': 'string'},
          'profile': <String, Object?>{
            'type': 'object',
            'additionalProperties': true,
          },
        },
        required: <String>['peerId', 'kind', 'publicKey'],
      ),
      run: (client, context) async {
        final args = <String, dynamic>{
          'peerId': context.stringArg('peerId') ?? '',
          'kind': context.stringArg('kind') ?? '',
          'publicKey': context.stringArg('publicKey') ?? '',
        };
        for (final key in const <String>['keyId', 'name', 'platform']) {
          final value = context.stringArg(key);
          if (value != null && value.trim().isNotEmpty) {
            args[key] = value;
          }
        }
        final profile = context.args['profile'];
        if (profile is Map) {
          args['profile'] = Map<String, dynamic>.from(profile);
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.peers.pair', args: args),
        );
      },
    ),
    command(
      name: 'hub.revoke',
      action: 'revoke',
      summary: '撤销已配对终端 pin 并立刻断开其链路',
      risk: CtlRisk.destructive,
      params: _schema(
        <String, Object?>{
          'peerId': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['peerId'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.peers.revoke',
            args: <String, dynamic>{
              'peerId': context.stringArg('peerId') ?? '',
            },
          ),
        );
      },
    ),
    command(
      name: 'hub.devices',
      action: 'devices',
      summary: '列出主终端本地设备名册（在线状态由 HubLink 派生）',
      risk: CtlRisk.read,
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke('hub.devices.list'),
        );
      },
    ),
    command(
      name: 'hub.device.upsert',
      action: 'device.upsert',
      summary: '新增或更新本地设备名册条目（审批模式 / 能力 / slot 等）',
      risk: CtlRisk.write,
      params: _schema(
        <String, Object?>{
          'botId': <String, Object?>{'type': 'string'},
          'terminalId': <String, Object?>{'type': 'string', 'minLength': 1},
          'name': <String, Object?>{'type': 'string'},
          'slotId': <String, Object?>{'type': 'string'},
          'platform': <String, Object?>{'type': 'string'},
          'kind': <String, Object?>{'type': 'string'},
          'version': <String, Object?>{'type': 'string'},
          'capabilities': <String, Object?>{
            'type': 'array',
            'items': <String, Object?>{'type': 'string'},
          },
          'writeCapabilities': <String, Object?>{
            'type': 'array',
            'items': <String, Object?>{'type': 'string'},
          },
          'approvalMode': <String, Object?>{
            'type': 'string',
            'enum': <String>['confirm', 'auto', 'trust'],
          },
          'allowWriteAuto': <String, Object?>{'type': 'boolean'},
          'allowMediumAuto': <String, Object?>{'type': 'boolean'},
          'lastSeenAt': <String, Object?>{'type': 'integer'},
        },
        required: <String>['terminalId'],
      ),
      run: (client, context) async {
        final args = <String, dynamic>{
          'terminalId': context.stringArg('terminalId') ?? '',
        };
        for (final key in const <String>[
          'botId',
          'name',
          'slotId',
          'platform',
          'kind',
          'version',
          'approvalMode',
        ]) {
          final value = context.stringArg(key);
          if (value != null && value.trim().isNotEmpty) {
            args[key] = value;
          }
        }
        for (final key in const <String>['capabilities', 'writeCapabilities']) {
          final raw = context.args[key];
          if (raw is List) {
            args[key] = <String>[
              for (final item in raw)
                if (item is String && item.trim().isNotEmpty) item.trim(),
            ];
          }
        }
        for (final key in const <String>['allowWriteAuto', 'allowMediumAuto']) {
          if (context.args.containsKey(key)) {
            args[key] = context.boolArg(key);
          }
        }
        final lastSeen = context.intArg('lastSeenAt');
        if (lastSeen != null) {
          args['lastSeenAt'] = lastSeen;
        }
        return Map<String, Object?>.from(
          await client.invoke('hub.device.upsert', args: args),
        );
      },
    ),
    command(
      name: 'hub.device.remove',
      action: 'device.remove',
      summary: '删除本地设备名册条目',
      risk: CtlRisk.destructive,
      params: _schema(
        <String, Object?>{
          'botId': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['botId'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.device.remove',
            args: <String, dynamic>{'botId': context.stringArg('botId') ?? ''},
          ),
        );
      },
    ),
    command(
      name: 'hub.remove',
      action: 'remove',
      summary: '删除已配对终端 pin（含撤销记录）并立刻断开其链路',
      risk: CtlRisk.destructive,
      params: _schema(
        <String, Object?>{
          'peerId': <String, Object?>{'type': 'string', 'minLength': 1},
        },
        required: <String>['peerId'],
      ),
      run: (client, context) async {
        return Map<String, Object?>.from(
          await client.invoke(
            'hub.peers.remove',
            args: <String, dynamic>{
              'peerId': context.stringArg('peerId') ?? '',
            },
          ),
        );
      },
    ),
  ];
}
