import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/core/artifact_resolver.dart';
import 'package:dobuilder_app_kit/core/theme.dart';
import 'package:dobuilder_app_kit/models/build_record.dart';
import 'package:dobuilder_app_kit/widgets/artifact_history_dialog.dart';

BuildRecord _record({
  required int finishedAt,
  String commit = 'abc1234',
  bool dirty = false,
  List<BuildArtifact> artifacts = const <BuildArtifact>[],
}) {
  return BuildRecord(
    projectPath: 'D:/p/demo',
    capabilityId: 'build.debug',
    finishedAt: finishedAt,
    fingerprint: 'fp',
    fingerprintVersion: 2,
    commit: commit,
    dirty: dirty,
    artifacts: artifacts,
  );
}

void main() {
  testWidgets('构建记录按批次展示时间、commit 与脏标记', (tester) async {
    final record = _record(
      finishedAt: DateTime(2026, 12, 11, 9, 30).millisecondsSinceEpoch,
      dirty: true,
      artifacts: const [
        BuildArtifact(path: 'D:/p/demo/dist/debug/app.exe', size: 10),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ArtifactHistoryDialog(
          appName: 'demo',
          buildLabel: '打包调试版',
          artifacts: const [],
          builds: [record],
          onOpen: (_) async {},
          onReveal: (_) async {},
        ),
      ),
    );

    expect(find.text('构建记录'), findsOneWidget);
    expect(find.textContaining('abc1234'), findsOneWidget);
    expect(find.text('含未提交改动'), findsOneWidget);
    expect(find.text('app.exe'), findsOneWidget);
    expect(find.text('最新'), findsOneWidget);
  });

  testWidgets('没有构建记录时回退到产物文件列表', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ArtifactHistoryDialog(
          appName: 'demo',
          buildLabel: '打包调试版',
          artifacts: [
            ArtifactInfo(
              path: 'D:/p/demo/dist/app.zip',
              modified: DateTime(2026, 12, 11),
            ),
          ],
          onOpen: (_) async {},
          onReveal: (_) async {},
        ),
      ),
    );

    expect(find.text('构建记录'), findsNothing);
    expect(find.text('更早的产物'), findsOneWidget);
    expect(find.text('app.zip'), findsOneWidget);
  });
}
