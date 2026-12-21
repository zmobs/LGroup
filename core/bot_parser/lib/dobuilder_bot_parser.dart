/// DoBuilder 机器人任务解析：prompt 构造、模型返回解析与校验。
///
/// 主终端 `RemoteBotAgent` 与替身网页共用这一份，避免两套 prompt 漂移。
/// 纯 Dart：不依赖 Flutter、不依赖 `dart:io`，Web 与 daemon 都能用。
library;

export 'src/decision.dart';
export 'src/parser.dart';
export 'src/prompts.dart';
export 'src/risk_scan.dart';
