import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/test_report.dart';

void main() {
  test('解析 Flutter JSON 事件流并生成 JUnit、HTML、摘要与截图归档', () {
    final temp = Directory.systemTemp.createTempSync('test_report_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final testRoot = Directory('${temp.path}/test')..createSync();
    final failureDir = Directory('${testRoot.path}/failures')
      ..createSync(recursive: true);
    File('${failureDir.path}/a_masterImage.png').writeAsBytesSync(<int>[1, 2]);
    final goldenDir = Directory('${testRoot.path}/goldens')..createSync();
    File('${goldenDir.path}/ok.png').writeAsBytesSync(<int>[3]);
    File('${goldenDir.path}/a_testImage.png').writeAsBytesSync(<int>[4]);
    final actualFile = File('${temp.path}/actual-left.png')
      ..writeAsBytesSync(<int>[5]);
    final diffFile = File('${temp.path}/left-diff.png')
      ..writeAsBytesSync(<int>[6]);
    final output = Directory('${temp.path}/out');

    final lines = <Map<String, Object?>>[
      <String, Object?>{
        'protocol': 'stream',
        'type': 'suite',
        'time': 0,
        'suite': <String, Object?>{
          'id': 0,
          'path': 'test/a_test.dart',
          'platform': 'vm',
        },
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'suite',
        'time': 0,
        'suite': <String, Object?>{'id': 1, 'path': 'test/b_test.dart'},
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 10,
        'test': <String, Object?>{'id': 2, 'name': '分组 通过用例', 'suiteID': 0},
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'print',
        'time': 20,
        'testID': 2,
        'message': 'hello output',
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testDone',
        'time': 60,
        'testID': 2,
        'result': 'success',
        'skipped': false,
        'hidden': false,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 70,
        'test': <String, Object?>{'id': 3, 'name': '断言的失败用例', 'suiteID': 0},
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'error',
        'time': 90,
        'testID': 3,
        'error': 'Expected: <1>\nActual: <2>',
        'stackTrace': 'test/a_test.dart 12:5',
        'isFailure': true,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testDone',
        'time': 120,
        'testID': 3,
        'result': 'failure',
        'skipped': false,
        'hidden': false,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 130,
        'test': <String, Object?>{'id': 4, 'name': '跳过用例', 'suiteID': 1},
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testDone',
        'time': 130,
        'testID': 4,
        'result': 'success',
        'skipped': true,
        'hidden': false,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 5,
        'test': <String, Object?>{
          'id': 5,
          'name': 'loading test/a_test.dart',
          'suiteID': 1,
        },
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testDone',
        'time': 6,
        'testID': 5,
        'result': 'success',
        'skipped': false,
        'hidden': true,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 140,
        'test': <String, Object?>{'id': 6, 'name': '运行错误用例', 'suiteID': 1},
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'error',
        'time': 160,
        'testID': 6,
        'error': 'boom <xml> & stuff',
        'stackTrace': 'line1\nline2',
        'isFailure': false,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'testDone',
        'time': 200,
        'testID': 6,
        'result': 'error',
        'skipped': false,
        'hidden': false,
      },
      <String, Object?>{
        'protocol': 'stream',
        'type': 'done',
        'time': 250,
        'success': false,
      },
    ];
    final jsonContent = '${lines.map(jsonEncode).join('\n')}\nnot-json-line\n';
    final visualJson = jsonEncode(<Map<String, Object?>>[
      <String, Object?>{
        'region': 'left',
        'matched': false,
        'skipped': false,
        'diffPixels': 12,
        'diffRatio': 0.0015,
        'baseline': 'test/visual_baselines/left.png',
        'actual': actualFile.path,
        'diffPath': diffFile.path,
        'reason': '差异像素占比超过容差',
      },
    ]);

    final data = generateReportData(
      jsonContent: jsonContent,
      testRoot: testRoot,
      outputDir: output,
      visualJsonContent: visualJson,
      now: DateTime.utc(2026, 12, 28, 1, 2, 3),
    );

    expect(data.totalCount, 4);
    expect(data.passedCount, 1);
    expect(data.failureCount, 1);
    expect(data.errorCount, 1);
    expect(data.failedCount, 2);
    expect(data.skippedCount, 1);
    expect(data.totalDurationMs, 250);
    expect(data.success, isFalse);
    expect(data.suites.keys, <String>['test/a_test.dart', 'test/b_test.dart']);
    expect(data.cases[0].output, 'hello output');
    expect(data.cases[1].durationMs, 50);
    // 隐藏的 loading 用例不出现在结果里。
    expect(data.cases.any((c) => c.name.startsWith('loading ')), isFalse);
    // golden 失败图与实机截图都被复制到报告目录。
    expect(data.goldenArtifacts.length, 2);
    expect(data.visualArtifacts.length, 1);
    expect(
      File('${output.path}/screenshots/golden/failures/a_masterImage.png')
          .existsSync(),
      isTrue,
    );
    expect(
      File('${output.path}/screenshots/golden/goldens/a_testImage.png')
          .existsSync(),
      isTrue,
    );
    expect(
      File('${output.path}/screenshots/visual/left.png').existsSync(),
      isTrue,
    );
    expect(
      File('${output.path}/screenshots/visual/left-diff.png').existsSync(),
      isTrue,
    );

    final junit = renderJunitXml(data);
    expect(
      junit,
      contains(
        '<testsuites tests="4" failures="1" errors="1" skipped="1" time="0.250">',
      ),
    );
    expect(junit, contains('<testsuite name="test/a_test.dart" tests="2"'));
    expect(junit, contains('<testcase classname="test/a_test.dart"'));
    expect(junit, contains('<failure message="'));
    expect(junit, contains('<error message="boom &lt;xml&gt; &amp; stuff"'));
    expect(junit, contains('<skipped />'));
    expect(junit, contains('<system-out>hello output</system-out>'));
    expect(junit, isNot(contains('loading test/a_test.dart')));

    final html = renderHtml(data);
    expect(html, isNot(contains('全部用例通过')));
    expect(html, contains('测试未通过'));
    expect(html, contains('断言的失败用例'));
    expect(html, contains('screenshots/golden/failures/a_masterImage.png'));
    expect(html, contains('screenshots/visual/left.png'));
    expect(html, contains('差异像素 12'));
    expect(html, contains('boom &lt;xml&gt; &amp; stuff'));

    final summary = jsonDecode(renderSummaryJson(data)) as Map<String, Object?>;
    expect(summary['total'], 4);
    expect(summary['passed'], 1);
    expect(summary['failed'], 2);
    expect(summary['skipped'], 1);
    expect(summary['success'], false);
    expect((summary['failedCases'] as List).length, 2);
    expect((summary['screenshots'] as List).length, 3);

    final markdown = renderSummaryMarkdown(data);
    expect(markdown, contains('LGroup 桌面主终端测试报告'));
    expect(markdown, contains('失败用例'));
    expect(markdown, contains('断言的失败用例'));
    expect(markdown, contains('实机截图冒烟'));
    expect(markdown, contains('存在差异'));
  });

  test('缺少 done 与未结束用例会记录告警或错误', () {
    final content = <String>[
      jsonEncode(<String, Object?>{
        'protocol': 'stream',
        'type': 'suite',
        'time': 0,
        'suite': <String, Object?>{'id': 0, 'path': 'test/x_test.dart'},
      }),
      jsonEncode(<String, Object?>{
        'protocol': 'stream',
        'type': 'testStart',
        'time': 5,
        'test': <String, Object?>{'id': 1, 'name': '卡住的用例', 'suiteID': 0},
      }),
    ].join('\n');
    final data = parseTestEvents(content);
    expect(data.cases.length, 1);
    expect(data.cases.first.status, 'error');
    expect(data.cases.first.message, contains('缺少 testDone'));
    expect(data.warnings.any((w) => w.contains('done')), isTrue);
    expect(data.totalDurationMs, 5);
    expect(data.success, isFalse);
  });

  test('空日志输出空报告与告警', () {
    final data = parseTestEvents('');
    expect(data.totalCount, 0);
    expect(data.warnings, isNotEmpty);
    expect(renderJunitXml(data), contains('tests="0"'));
    expect(renderHtml(data), contains('测试未通过'));
  });
}
