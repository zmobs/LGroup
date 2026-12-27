import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

import 'ctl_command_registry.dart';

class DebugCtlSources {
  const DebugCtlSources({
    required this.appVersion,
    required this.statusExtra,
    this.checks,
  });

  final String appVersion;
  final Map<String, Object?> Function() statusExtra;
  final Future<List<Map<String, Object?>>> Function()? checks;
}

List<CtlCommand> buildDebugCtlCommands(DebugCtlSources sources) {
  const emptySchema = <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{},
    'additionalProperties': false,
  };
  return <CtlCommand>[
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'debug.status',
        domain: 'debug',
        action: 'status',
        summary: '应用版本、数据目录、保险箱/账号状态与各模块运行态',
        params: emptySchema,
        risk: CtlRisk.read,
      ),
      handler: (context) async => <String, Object?>{
        'app': <String, Object?>{
          'name': 'LGroup',
          'artifact': 'primary',
          'version': sources.appVersion,
        },
        'dataDirectory': context.dataDirectory.path,
        'vault': <String, Object?>{'unlocked': context.vaultUnlocked},
        'account': <String, Object?>{'loggedIn': context.accountLoggedIn},
        'runtime': sources.statusExtra(),
      },
    ),
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'debug.doctor',
        domain: 'debug',
        action: 'doctor',
        summary: '本机数据、日志、端点与模块自检',
        params: emptySchema,
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final checks = sources.checks != null
            ? await sources.checks!()
            : await collectDefaultCtlChecks(context.dataDirectory);
        return <String, Object?>{
          'degraded': false,
          'appRunning': true,
          'appVersion': sources.appVersion,
          'dataDirectory': context.dataDirectory.path,
          'generatedAt': DateTime.now().toIso8601String(),
          'checks': checks,
        };
      },
    ),
  ];
}

Future<List<Map<String, Object?>>> collectDefaultCtlChecks(
  Directory dataDirectory,
) async {
  final checks = <Map<String, Object?>>[];
  void add(String name, String status, String detail) {
    checks.add(<String, Object?>{
      'name': name,
      'status': status,
      'detail': detail,
    });
  }

  if (await dataDirectory.exists()) {
    add('data_dir', 'ok', dataDirectory.path);
  } else {
    add('data_dir', 'fail', '数据目录不存在：${dataDirectory.path}');
  }
  final logsDir = Directory(p.join(dataDirectory.path, 'logs'));
  if (await logsDir.exists()) {
    add('logs_dir', 'ok', logsDir.path);
  } else {
    add('logs_dir', 'warn', '日志目录不存在：${logsDir.path}');
  }
  final endpoint = ctlEndpointFileForDataDirectory(dataDirectory);
  if (await endpoint.exists()) {
    add('ctl_endpoint', 'ok', endpoint.path);
  } else {
    add('ctl_endpoint', 'warn', '控制端点文件不存在：${endpoint.path}');
  }
  final audit = ctlAuditFileForDataDirectory(dataDirectory);
  if (await audit.exists()) {
    add('audit_log', 'ok', audit.path);
  } else {
    add('audit_log', 'ok', '尚未产生 CLI 调用审计');
  }
  return checks;
}
