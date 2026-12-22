import 'package:lgroup_app_kit/models/terminal_slot.dart';
import 'package:lgroup_app_kit/widgets/terminal_slot_editor_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _openDialog(
  WidgetTester tester,
  TerminalSlotEditorDialog dialog,
  void Function(TerminalSlotFormResult?) onResult,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final result = await showDialog<TerminalSlotFormResult>(
                context: context,
                builder: (_) => dialog,
              );
              onResult(result);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('新建分身实例：选择分身实现，不再出现构建产物选项', (tester) async {
    TerminalSlotFormResult? result;
    await _openDialog(
      tester,
      const TerminalSlotEditorDialog(initialPlatform: 'macos'),
      (value) => result = value,
    );

    expect(find.text('新增分身实例'), findsOneWidget);
    expect(find.text('分身实现'), findsOneWidget);
    // 旧版的「分身构建产物」选项整体退场。
    expect(find.text('分身构建产物'), findsNothing);
    expect(find.text('不指定（安装时取最新）'), findsNothing);
    expect(find.textContaining('保存后不可更改'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Mac mini');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.implId, 'official');
    expect(result!.platform, 'macos');
    expect(result!.arch, '');
  });

  testWidgets('平台由实现决定：Windows 只有 x64，不出现架构选项', (tester) async {
    await _openDialog(
      tester,
      const TerminalSlotEditorDialog(initialPlatform: 'macos'),
      (_) {},
    );

    // macOS 有两个架构产物，架构选项出现。
    expect(find.text('架构'), findsOneWidget);

    await tester.tap(find.text('macOS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Windows').last);
    await tester.pumpAndSettle();

    // 官方实现只有 windows x64 一份产物，架构不占位。
    expect(find.text('架构'), findsNothing);
  });

  testWidgets('编辑实例：实现锁定，架构沿用手选值', (tester) async {
    final slot = TerminalSlot.tryParse(<String, dynamic>{
      'id': 'slot-1',
      'label': 'Mac mini',
      'platform': 'macos',
      'isPrimary': false,
      'extra': <String, dynamic>{'impl': 'official', 'arch': 'arm64'},
    });
    expect(slot, isNotNull);

    TerminalSlotFormResult? result;
    await _openDialog(
      tester,
      TerminalSlotEditorDialog(initial: slot),
      (value) => result = value,
    );

    expect(find.text('编辑分身实例'), findsOneWidget);
    expect(find.text('实现已固定；如需更换，请删除后重建实例。'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.implId, 'official');
    expect(result!.platform, 'macos');
    expect(result!.arch, 'arm64');
  });
}
