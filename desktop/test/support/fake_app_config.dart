import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';

/// 测试用的配置：历史只存在内存里。
///
/// `testWidgets` 运行在受控的异步环境里，真实文件 IO 可能永远不完成，
/// 所以控制台相关测试统一用这个实现。
class FakeAppConfig extends AppConfig {
  FakeAppConfig() : super(rootDirectory: Directory.systemTemp);

  final List<String> storedHistory = [];

  @override
  Future<List<String>> readConsoleHistory() async => List.of(storedHistory);

  @override
  Future<void> writeConsoleHistory(List<String> history) async {
    storedHistory
      ..clear()
      ..addAll(history);
  }
}
