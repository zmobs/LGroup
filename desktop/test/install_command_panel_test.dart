import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/services/chat/pairing_service.dart';
import 'package:dobuilder_app_kit/widgets/install_command_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

PairingCode _code({required Duration expiresIn, String code = '428137'}) {
  return PairingCode(
    code: code,
    room: 'lobby',
    slotId: 'slot_linux',
    expiresAt: DateTime.now().add(expiresIn),
  );
}

Widget _host(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

void main() {
  testWidgets('把配对码内嵌进一键安装命令，复制与手动配对兜底都可用', (tester) async {
    final copied = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    var regenerated = 0;
    await tester.pumpWidget(
      _host(
        InstallCommandPanel(
          code: _code(expiresIn: const Duration(minutes: 5)),
          slotLabel: '云服务器',
          serverUrl: 'https://chat.test.dev/',
          platform: 'linux',
          arch: 'x64',
          onRegenerate: () => regenerated++,
        ),
      ),
    );

    expect(find.text('「云服务器」一键安装'), findsOneWidget);
    expect(
      find.text(
        "curl -fsSL 'https://chat.test.dev/api/artifacts/install.sh' | "
        "bash -s -- --server 'https://chat.test.dev' "
        "--code '428137' --platform 'linux' --arch 'x64'",
      ),
      findsOneWidget,
    );
    expect(find.text('复制安装命令'), findsOneWidget);
    expect(find.text('换一条'), findsOneWidget);
    expect(find.text('428 137'), findsNothing);

    await tester.tap(find.text('复制安装命令'));
    await tester.pump();
    expect(copied, hasLength(1));
    expect(copied.single, contains("--code '428137'"));
    expect(copied.single, contains("--arch 'x64'"));
    expect(find.text('安装命令已复制，在目标机器终端执行即可。'), findsOneWidget);

    await tester.tap(find.text('换一条'));
    await tester.pump();
    expect(regenerated, 1);

    await tester.tap(find.text('手动配对（没有一键安装时）'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('428 137'), findsOneWidget);
    expect(find.text('复制配对串'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('过期后只给重新生成，不再展示命令与复制入口', (tester) async {
    var regenerated = 0;
    await tester.pumpWidget(
      _host(
        InstallCommandPanel(
          code: _code(expiresIn: const Duration(days: -1)),
          slotLabel: '云服务器',
          serverUrl: 'https://chat.test.dev',
          platform: 'linux',
          onRegenerate: () => regenerated++,
        ),
      ),
    );

    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('重新生成'), findsOneWidget);
    expect(find.textContaining('428137'), findsNothing);
    expect(find.text('复制安装命令'), findsNothing);

    await tester.tap(find.text('重新生成'));
    await tester.pump();
    expect(regenerated, 1);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('不支持一键安装的平台退回手动配对面板', (tester) async {
    await tester.pumpWidget(
      _host(
        InstallCommandPanel(
          code: _code(expiresIn: const Duration(minutes: 5)),
          slotLabel: '旧设备',
          serverUrl: 'https://chat.test.dev',
          platform: 'freebsd',
          onRegenerate: () {},
        ),
      ),
    );

    expect(find.text('该平台暂不支持一键安装命令，请手动配对。'), findsOneWidget);
    expect(find.text('复制安装命令'), findsNothing);
    expect(find.text('428 137'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
