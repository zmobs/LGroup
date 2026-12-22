import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/models/terminal_slot.dart';
import 'package:dobuilder_app_kit/widgets/terminal_slot_editor_dialog.dart';
import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const String _sha = 'abcdef1234567890abcdef1234567890abcdef12';

List<SatelliteArtifact> _artifacts() {
  return <SatelliteArtifact>[
    SatelliteArtifact(
      platform: 'macos',
      arch: 'arm64',
      kind: 'agent',
      sha: _sha,
      file: 'DoBuilder-Agent-macos-headless-abcdef1.zip',
      size: 1024,
      sha256: 'aa',
      builtAt: DateTime(2026, 12, 20, 10, 30).millisecondsSinceEpoch,
      runner: 'macos-14',
    ),
    SatelliteArtifact(
      platform: 'linux',
      arch: 'x64',
      kind: 'agent',
      sha: _sha,
      file: 'DoBuilder-Agent-linux-abcdef1.tar.gz',
      size: 1024,
      sha256: 'aa',
      builtAt: DateTime(2026, 12, 20, 10, 30).millisecondsSinceEpoch,
      runner: 'ubuntu-22.04',
    ),
  ];
}

Future<void> _openDialog(
  WidgetTester tester,
  TerminalSlotEditorDialog dialog,
  void Function(TerminalSlotFormResult?) onResult,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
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
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('新建分身实例时可选当前平台的分身构建产物', (tester) async {
    TerminalSlotFormResult? result;
    await _openDialog(
      tester,
      TerminalSlotEditorDialog(
        initialPlatform: 'macos',
        artifacts: _artifacts(),
      ),
      (value) => result = value,
    );

    expect(find.text('新增分身实例'), findsOneWidget);
    expect(find.text('不指定（安装时取最新）'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Mac mini');
    await tester.tap(find.byKey(const ValueKey<String>('artifact-macos-')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ARM64 · abcdef1 · 2026-12-20'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.label, 'Mac mini');
    expect(result!.platform, 'macos');
    expect(result!.expectedArtifact?.platform, 'macos');
    expect(result!.expectedArtifact?.arch, 'arm64');
    expect(result!.expectedArtifact?.kind, 'agent');
    expect(result!.expectedArtifact?.sha, _sha);
  });

  testWidgets('编辑分身实例预选已记录的预期产物，保存时原样带回', (tester) async {
    TerminalSlotFormResult? result;
    final slot = TerminalSlot.tryParse(<String, dynamic>{
      'id': 'slot_mac',
      'label': 'Mac mini',
      'platform': 'macos',
      'terminalId': 'term_mac',
      'status': 'offline',
      'extra': <String, String>{
        'artifact.platform': 'macos',
        'artifact.arch': 'arm64',
        'artifact.kind': 'agent',
        'artifact.sha': _sha,
        'rustdesk.id': '123456789',
      },
    })!;
    await _openDialog(
      tester,
      TerminalSlotEditorDialog(initial: slot, artifacts: _artifacts()),
      (value) => result = value,
    );

    expect(find.text('编辑分身实例'), findsOneWidget);
    expect(find.text('ARM64 · abcdef1 · 2026-12-20'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.expectedArtifact?.arch, 'arm64');
    expect(result!.expectedArtifact?.sha, _sha);
  });

  testWidgets('已不在服务器最新列表里的预期产物仍能显示并保持选中', (tester) async {
    TerminalSlotFormResult? result;
    final slot = TerminalSlot.tryParse(<String, dynamic>{
      'id': 'slot_mac',
      'label': 'Mac mini',
      'platform': 'macos',
      'terminalId': 'term_mac',
      'status': 'offline',
      'extra': <String, String>{
        'artifact.platform': 'macos',
        'artifact.arch': 'arm64',
        'artifact.kind': 'agent',
        'artifact.sha': '1111111222222222222222222222222222222222',
      },
    })!;
    await _openDialog(
      tester,
      TerminalSlotEditorDialog(initial: slot, artifacts: _artifacts()),
      (value) => result = value,
    );

    expect(find.text('ARM64 · 1111111（已不在服务器最新列表）'), findsOneWidget);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.expectedArtifact?.sha, startsWith('1111111'));
  });
}
