import 'dart:io';

import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/bot_write_policy.dart';
import 'package:dobuilder_app_kit/widgets/bot_write_policy_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dataDirectory;
  late BotWritePolicy policy;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_write_dialog_',
    );
    policy = BotWritePolicy();
    await policy.init(dataDirectory);
  });

  tearDown(() async {
    // Windows 上刚写完策略文件就删目录会撞到短暂的文件占用（杀软/重命名句柄），
    // 重试几次，别把清理失败算成用例失败。
    for (var attempt = 0; attempt < 20; attempt++) {
      try {
        if (await dataDirectory.exists()) {
          await dataDirectory.delete(recursive: true);
        }
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<void> openDialog(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showBotWritePolicyDialog(
                  context,
                  members: const <ChatMember>[
                    ChatMember(id: 'term_win', name: 'Win'),
                  ],
                  selfId: 'term_mac',
                  policy: policy,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('可选免确认方式，信任成员与动作后即时生效', (tester) async {
    await openDialog(tester);

    expect(find.text('写操作权限'), findsOneWidget);
    expect(find.text('每次确认'), findsOneWidget);
    expect(find.text('确认一次后限时免确认'), findsOneWidget);
    expect(find.text('信任成员免确认'), findsOneWidget);

    final modeTile = find.widgetWithText(
      RadioListTile<BotWriteApprovalMode>,
      '信任成员免确认',
    );
    await tester.ensureVisible(modeTile);
    await tester.pumpAndSettle();
    await tester.tap(modeTile);
    await tester.pumpAndSettle();
    expect(policy.mode, BotWriteApprovalMode.alwaysAllow);

    final memberTile = find.widgetWithText(CheckboxListTile, 'Win');
    await tester.ensureVisible(memberTile);
    await tester.pumpAndSettle();
    await tester.tap(memberTile);
    await tester.pumpAndSettle();
    expect(policy.isTrusted('term_win'), isTrue);

    final actionTile = find.widgetWithText(CheckboxListTile, '创建提醒');
    await tester.ensureVisible(actionTile);
    await tester.pumpAndSettle();
    await tester.tap(actionTile);
    await tester.pumpAndSettle();
    expect(policy.approvableActionIds, contains('reminder.create'));
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
      ),
      isTrue,
    );
  });

  testWidgets('高风险动作始终不允许免确认', (tester) async {
    // 免确认动作列表只在非「每次确认」模式下渲染；写盘走真实 IO，必须在
    // runAsync 里推进，否则测试会卡在写配置的 await 上。
    await tester.runAsync(
      () => policy.setMode(BotWriteApprovalMode.alwaysAllow),
    );
    await openDialog(tester);

    for (final label in <String>['执行自动化任务', '推送工程']) {
      final tile = find.widgetWithText(CheckboxListTile, label);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(tile).onChanged, isNull);
      expect(tester.widget<CheckboxListTile>(tile).value, isFalse);
    }
  });

  testWidgets('恢复默认清掉策略', (tester) async {
    await tester.runAsync(
      () => policy.setMode(BotWriteApprovalMode.alwaysAllow),
    );
    await openDialog(tester);

    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    // 让 resetToDefaults 里的持久化 IO 跑完，避免留下悬着的写文件 Future。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    expect(policy.mode, BotWriteApprovalMode.alwaysConfirm);
    expect(policy.trustedRequesterIds, isEmpty);
  });
}
