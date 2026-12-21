import 'dart:io';

import 'package:dobuilder_agent_protocol/dobuilder_agent_protocol.dart'
    show kConfigDirEnvVar, kInstanceEnvVar, resolveAgentInstance;
import 'package:path/path.dart' as p;

import '../../data/app_config.dart';

/// Flutter 分身自己的数据目录。
///
/// 默认是 `<主数据目录>/agent`：
/// - 与主力端数据隔离（分身不落用户数据）；
/// - 不和 daemon 的 `~/.dobuilder-agent` 抢同一份 `config.json`——那份是 worker
///   的终端身份，UI 往里写偏好会直接把配对信息覆盖掉。
///
/// 显式给了 `DOBUILDER_AGENT_CONFIG_DIR` / `DOBUILDER_AGENT_INSTANCE` 时改成跟
/// daemon 相同的实例布局：一台机器要并排放多套分身（不同账号/房间）时，让 UI 与
/// worker 指向同一个实例根。UI 自己的偏好写在 `<根>/ui.json`，不会碰
/// `config.json`，因此共用目录是安全的。
Directory resolveSatelliteRoot({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final explicitDir = (env[kConfigDirEnvVar] ?? '').trim();
  final instance = (env[kInstanceEnvVar] ?? '').trim();
  final fallback = Directory(
    p.join(AppConfig.instance.rootDirectory.path, 'agent'),
  );
  if (explicitDir.isEmpty && instance.isEmpty) {
    return fallback;
  }
  try {
    return resolveAgentInstance(environment: env).root;
  } on FormatException {
    // 实例名写错时退回 UI 自己的默认目录：worker 那边会对同一个非法名字
    // 直接按参数错误退出，运维能看到明确报错；UI 没必要因为一个环境变量打不开。
    return fallback;
  }
}
