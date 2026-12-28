import 'dart:io';
import 'dart:ui' show Rect;

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

import 'ctl_command_registry.dart';

class DebugCtlSources {
  const DebugCtlSources({
    required this.appVersion,
    required this.statusExtra,
    this.checks,
    this.screenshot,
  });

  final String appVersion;
  final Map<String, Object?> Function() statusExtra;
  final Future<List<Map<String, Object?>>> Function()? checks;

  /// 截取主窗口当前画面；为空表示当前宿主不支持截图。
  final Future<Map<String, Object?>> Function({
    required Directory dataDirectory,
    String? outputPath,
    double scale,
    String region,
    Rect? regionRect,
    String? baselinePath,
    String? diffPath,
    double tolerance,
  })?
  screenshot;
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
    CtlCommand(
      descriptor: const CtlCommandDescriptor(
        name: 'debug.screenshot',
        domain: 'debug',
        action: 'screenshot',
        summary: '截取主窗口当前界面并保存为 PNG（region=all|left|right 或 rect=x,y,w,h；可 baseline 比对）',
        params: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'path': <String, Object?>{'type': 'string'},
            'scale': <String, Object?>{
              'type': 'number',
              'minimum': 0.5,
              'maximum': 4,
            },
            'region': <String, Object?>{
              'type': 'string',
              'enum': <String>['all', 'left', 'right'],
            },
            'rect': <String, Object?>{'type': 'string'},
            'baseline': <String, Object?>{'type': 'string'},
            'diffPath': <String, Object?>{'type': 'string'},
            'tolerance': <String, Object?>{
              'type': 'number',
              'minimum': 0,
              'maximum': 1,
            },
          },
          'additionalProperties': false,
        },
        risk: CtlRisk.read,
      ),
      handler: (context) async {
        final screenshot = sources.screenshot;
        if (screenshot == null) {
          throw const CtlException(CtlErrorCodes.unsupported, '当前宿主不支持界面截图');
        }
        final rawScale = context.args['scale'];
        var scale = 1.0;
        if (rawScale is num) {
          scale = rawScale.toDouble();
        }
        if (scale < 0.5 || scale > 4) {
          throw const CtlException(
            CtlErrorCodes.invalidArgs,
            'scale 必须在 0.5 到 4 之间',
          );
        }
        final region = context.stringArg('region')?.trim() ?? 'all';
        if (region != 'all' && region != 'left' && region != 'right') {
          throw const CtlException(
            CtlErrorCodes.invalidArgs,
            'region 只能是 all / left / right',
          );
        }
        Rect? regionRect;
        final rawRect = context.stringArg('rect')?.trim();
        if (rawRect != null && rawRect.isNotEmpty) {
          if (region != 'all') {
            throw const CtlException(
              CtlErrorCodes.invalidArgs,
              'region 与 rect 不能同时指定',
            );
          }
          regionRect = parseCtlScreenshotRect(rawRect);
          if (regionRect == null) {
            throw const CtlException(
              CtlErrorCodes.invalidArgs,
              'rect 格式应为 x,y,w,h（逻辑像素，相对窗口左上角）',
            );
          }
        }
        final rawTolerance = context.args['tolerance'];
        var tolerance = 0.002;
        if (rawTolerance is num) {
          tolerance = rawTolerance.toDouble();
        }
        if (tolerance < 0 || tolerance > 1) {
          throw const CtlException(
            CtlErrorCodes.invalidArgs,
            'tolerance 必须在 0 到 1 之间',
          );
        }
        try {
          return await screenshot(
            dataDirectory: context.dataDirectory,
            outputPath: context.stringArg('path'),
            scale: scale,
            region: region,
            regionRect: regionRect,
            baselinePath: context.stringArg('baseline'),
            diffPath: context.stringArg('diffPath'),
            tolerance: tolerance,
          );
        } on Object catch (error) {
          throw CtlException(CtlErrorCodes.internal, '截图失败：$error');
        }
      },
    ),
  ];
}

Rect? parseCtlScreenshotRect(String raw) {
  final parts = raw.split(',');
  if (parts.length != 4) {
    return null;
  }
  final values = <double>[];
  for (final part in parts) {
    final value = double.tryParse(part.trim());
    if (value == null || !value.isFinite) {
      return null;
    }
    values.add(value);
  }
  if (values[0] < 0 || values[1] < 0) {
    return null;
  }
  if (values[2] <= 0 || values[3] <= 0) {
    return null;
  }
  return Rect.fromLTWH(values[0], values[1], values[2], values[3]);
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
