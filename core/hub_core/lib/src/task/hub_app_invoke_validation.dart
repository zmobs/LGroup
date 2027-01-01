import 'package:lgroup_app_core/app_core.dart' show validateInvokeArguments;

import '../roster/hub_device_store.dart';

Map<String, dynamic>? _toMap(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  return <String, dynamic>{
    for (final entry in raw.entries) '${entry.key}': entry.value,
  };
}

/// 远程应用会话派发前的动作资格与运行参数校验（对齐 Room）：
/// 从设备上报的 `app.invoke` 能力规格解析目标动作，要求动作属于就绪应用
/// （或启用的默认对话兜底引擎）、声明 `instruction` 必填与会话三标记，
/// 再用 `validateInvokeArguments` 校验任务级 `invokeArgs`。
/// 返回 null 表示通过；否则返回可直接写进 `task.dispatch_failed` 的文案。
String? remoteAppInvokeError(
  HubDevice device, {
  required String actionId,
  required Map<String, dynamic> invokeArgs,
}) {
  final label = device.name.trim().isEmpty ? device.botId : device.name.trim();
  if (!device.capabilities.contains('app.invoke')) {
    return '$label 没有开放「调用应用」能力：请先在分身上开启 app.invoke';
  }
  Map<String, dynamic>? appInvokeSpec;
  for (final raw in device.capabilitySpecs) {
    final spec = _toMap(raw);
    if (spec != null && '${spec['id'] ?? ''}'.trim() == 'app.invoke') {
      appInvokeSpec = spec;
      break;
    }
  }
  if (appInvokeSpec == null) {
    return '$label 没有上报 app.invoke 能力规格：请升级执行端后重新连接';
  }
  if (!_supportsPlatform(appInvokeSpec, device.platform)) {
    final platform = device.platform.trim().isEmpty
        ? '当前'
        : device.platform.trim();
    return '$label：$platform 平台不支持应用调用';
  }

  Map<String, dynamic>? action;
  final fallback = _toMap(appInvokeSpec['fallbackEngine']);
  if (fallback != null &&
      fallback['enabled'] == true &&
      '${fallback['actionId'] ?? ''}'.trim() == actionId) {
    action = <String, dynamic>{
      'id': actionId,
      'parameters': fallback['parameters'],
      'remoteSession': true,
      'sessionResume': true,
      'projectDirectory': true,
    };
  } else {
    final apps = appInvokeSpec['apps'];
    if (apps is List) {
      for (final rawApp in apps) {
        final app = _toMap(rawApp);
        if (app == null) {
          continue;
        }
        final actions = app['actions'];
        if (actions is! List) {
          continue;
        }
        Map<String, dynamic>? hit;
        for (final rawAction in actions) {
          final item = _toMap(rawAction);
          if (item != null && '${item['id'] ?? ''}'.trim() == actionId) {
            hit = item;
            break;
          }
        }
        if (hit == null) {
          continue;
        }
        final status = '${app['status'] ?? ''}'.trim();
        if (status != 'ready') {
          final appLabel = '${app['name'] ?? ''}'.trim().isEmpty
              ? '${app['appId'] ?? ''}'.trim()
              : '${app['name']}'.trim();
          final detail = '${app['detail'] ?? ''}'.trim();
          final detailText = detail.isEmpty ? '' : '（$detail）';
          return '应用「$appLabel」当前状态为 $status$detailText，不能作为远程应用会话';
        }
        action = hit;
        break;
      }
    }
  }
  if (action == null) {
    return '那台分身上没有动作 $actionId：请先在分身上装好对应应用';
  }

  final parameters = _toMap(action['parameters']) ?? const <String, dynamic>{};
  final required = parameters['required'];
  if (required is! List || !required.contains('instruction')) {
    return '动作 $actionId 不接受 instruction 参数，不能作为远程应用会话';
  }
  if (action['remoteSession'] != true) {
    return '动作 $actionId 没有适配远程应用会话（remoteSession）';
  }
  if (action['sessionResume'] != true &&
      action['supportsSessionResume'] != true) {
    return '动作 $actionId 不支持会话续接（sessionResume）';
  }
  if (action['projectDirectory'] != true &&
      action['supportsProjectDirectory'] != true) {
    return '动作 $actionId 不支持工程目录（projectDirectory）';
  }

  if (invokeArgs.containsKey('instruction')) {
    return '运行参数无效：instruction 由每条消息提供，不能写入运行参数';
  }
  final normalizedParameters = _withoutInstructionRequired(parameters);
  final error = validateInvokeArguments(normalizedParameters, invokeArgs);
  if (error != null) {
    return '运行参数无效：$error';
  }
  return null;
}

bool _supportsPlatform(Map<String, dynamic> spec, String platform) {
  final declared = spec['platforms'];
  if (declared is! List || declared.isEmpty) {
    return true;
  }
  final target = platform.trim().toLowerCase();
  if (target.isEmpty) {
    return true;
  }
  for (final item in declared) {
    if ('$item'.trim().toLowerCase() == target) {
      return true;
    }
  }
  return false;
}

Map<String, dynamic> _withoutInstructionRequired(
  Map<String, dynamic> parameters,
) {
  final required = parameters['required'];
  if (required is! List) {
    return parameters;
  }
  final filtered = <dynamic>[
    for (final item in required)
      if (item != 'instruction') item,
  ];
  if (filtered.length == required.length) {
    return parameters;
  }
  return <String, dynamic>{...parameters, 'required': filtered};
}
