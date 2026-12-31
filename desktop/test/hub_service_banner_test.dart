import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup/screens/hub_service_banner.dart';
import 'package:lgroup_app_kit/core/theme.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_process_launcher.dart';

class _CountingLauncher extends HubProcessLauncher {
  _CountingLauncher(this.result);

  final HubLaunchResult result;
  int calls = 0;

  @override
  Future<HubLaunchResult> ensureRunning(Directory dataDirectory) async {
    calls += 1;
    return result;
  }
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('hub_banner_test_');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  testWidgets('Hub 未安装时主界面引导条给出安装提示并支持重试', (tester) async {
    final launcher = _CountingLauncher(
      const HubLaunchResult(
        status: HubLaunchStatus.notInstalled,
        message: '主终端服务未运行：未找到 lgroup-hub 可执行文件。请先构建并安装主终端服务。',
      ),
    );
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      launcher: launcher,
    );
    addTearDown(controller.dispose);
    await tester.runAsync(controller.connect);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: HubServiceBanner(controller: controller, onOpenTerminal: () {}),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('主终端服务未安装'), findsOneWidget);
    expect(find.textContaining('未找到 lgroup-hub'), findsOneWidget);
    expect(find.text('重新检测'), findsOneWidget);
    expect(find.text('终端管理'), findsOneWidget);

    await tester.tap(find.text('重新检测'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(launcher.calls, 2);
  });
}
