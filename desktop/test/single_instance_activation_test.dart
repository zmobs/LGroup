import 'dart:io';
import 'dart:math';

import 'package:dobuilder_app_kit/services/single_instance_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 端口固定在 47811 会和本机正在运行的 DoBuilder 抢监听，测试里改用随机高位端口。
int _freePort() => 30000 + Random().nextInt(20000);

Future<void> _waitUntil(bool Function() condition) async {
  for (var attempt = 0; attempt < 50; attempt++) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('单实例转发的窗口激活通知', () {
    late Directory stateDirectory;
    late SingleInstanceService primary;
    late SingleInstanceService secondary;

    setUp(() async {
      stateDirectory = await Directory.systemTemp.createTemp(
        'dobuilder-single-instance-',
      );
      final port = _freePort();
      primary = SingleInstanceService(stateDirectory, port);
      secondary = SingleInstanceService(stateDirectory, port);
      expect(await primary.tryStartPrimary(), isTrue);
    });

    tearDown(() async {
      await primary.dispose();
      if (stateDirectory.existsSync()) {
        stateDirectory.deleteSync(recursive: true);
      }
    });

    test('不带文件的启动请求（点击任务栏图标）也会通知主实例显示窗口', () async {
      var activations = 0;
      primary.setActivationHandler(() => activations++);

      final forwarded = await secondary.forwardToRunning(const <String>[]);

      expect(forwarded, isTrue);
      await _waitUntil(() => activations > 0);
      expect(activations, 1);
    });

    test('带文件的启动请求同时分发文件并通知显示窗口', () async {
      final opened = <List<String>>[];
      var activations = 0;
      primary.setOpenFilesHandler(opened.add);
      primary.setActivationHandler(() => activations++);

      final forwarded = await secondary.forwardToRunning(const <String>[
        'C:/tmp/notes.txt',
      ]);

      expect(forwarded, isTrue);
      await _waitUntil(() => opened.isNotEmpty && activations > 0);
      expect(opened, hasLength(1));
      expect(opened.single, const <String>['C:/tmp/notes.txt']);
      expect(activations, 1);
    });

    test('激活回调登记较晚时也不会漏掉这次启动请求', () async {
      final forwarded = await secondary.forwardToRunning(const <String>[]);
      expect(forwarded, isTrue);
      // forwardToRunning 返回时服务端已经记录过这次激活（先激活、后回 ok），
      // 因此这里不需要 sleep，登记回调就会补发。
      var activations = 0;
      primary.setActivationHandler(() => activations++);

      expect(activations, 1);
    });
  });
}
