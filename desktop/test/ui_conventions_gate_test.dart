import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/ui_conventions_scanner.dart';

void main() {
  test('lib/ 下没有新的 UI 规范违规', () {
    final violations = scanUiConventions(Directory('lib'));
    final report = violations
        .map((violation) => violation.toString())
        .join('\n');
    expect(report, isEmpty);
  });

  test('../core/app_kit/lib 下没有新的 UI 规范违规', () {
    final violations = scanUiConventions(Directory('../core/app_kit/lib'));
    final report = violations
        .map((violation) => violation.toString())
        .join('\n');
    expect(report, isEmpty);
  });

  test('扫描器能抓到各类违规', () {
    const sample = '''
import 'package:flutter/material.dart';

void bad(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(content: Text('x')),
  );
  final label = const Text('取消 Segment');
  showDialog<bool>(context: context, builder: (_) => const AlertDialog());
  const Text('保险库未解锁');
  const padding = EdgeInsets.fromLTRB(30, 24, 30, 24);
  print('x');
}
''';
    final violations = scanSource('lib/widgets/sample.dart', sample);
    final rules = violations.map((violation) => violation.rule).toSet();
    expect(rules, contains('snackbar-bypass'));
    expect(rules, contains('deprecated-term'));
    expect(rules, contains('confirm-dialog'));
    expect(rules, contains('print-statement'));
    expect(rules, contains('page-padding-literal'));
  });

  test('白名单里的文件允许保留 showDialog<bool>', () {
    const sample = '''
void bad(BuildContext context) {
  showDialog<bool>(context: context, builder: (_) => const AlertDialog());
}
''';
    expect(
      scanSource(
        'lib/screens/cleaner_page.dart',
        sample,
      ).where((violation) => violation.rule == 'confirm-dialog'),
      isEmpty,
    );
    expect(
      scanSource(
        'lib/screens/other_page.dart',
        sample,
      ).where((violation) => violation.rule == 'confirm-dialog'),
      hasLength(1),
    );
  });

  test('硬编码字号会被门禁拦下', () {
    const one = 'const t = TextStyle(fontSize: 12);';
    const three = '''
const a = TextStyle(fontSize: 12);
const b = TextStyle(fontSize: 13);
const c = TextStyle(fontSize: 14);
''';
    final oneHit = scanSource(
      'lib/widgets/chat_emoji_panel.dart',
      one,
    ).where((violation) => violation.rule == 'hardcoded-font-size').toList();
    expect(oneHit, hasLength(1));
    final threeHits = scanSource(
      'lib/widgets/chat_emoji_panel.dart',
      three,
    ).where((violation) => violation.rule == 'hardcoded-font-size').toList();
    expect(threeHits, hasLength(1));
  });

  test('字号基线已清零：任何硬编码字号都会报错', () {
    expect(hardcodedFontSizeBaseline, isEmpty);
    final violations = scanSource(
      'lib/widgets/any_widget.dart',
      'const t = TextStyle(fontSize: 12);',
    ).where((violation) => violation.rule == 'hardcoded-font-size');
    expect(violations, hasLength(1));
  });

  test('原生 Loading 指示器不超过预算，统一走 app_loading（只许下降）', () {
    final actual = sumRawLoadingIndicators([
      Directory('lib'),
      Directory('../core/app_kit/lib'),
    ]);
    final budget = uiLoadingBudget['raw-loading-indicator'] ?? 0;
    expect(
      actual,
      lessThanOrEqualTo(budget),
      reason:
          '实际 $actual 处，预算 $budget 处；'
          '新代码请用 AppLoadingIndicator / AppLinearProgress / AppBusyButton',
    );
    expect(
      countRawLoadingIndicatorsInSource(
        'lib/widgets/app_loading.dart',
        'const LinearProgressIndicator();',
      ),
      0,
    );
    expect(
      countRawLoadingIndicatorsInSource(
        'lib/screens/other_page.dart',
        'const LinearProgressIndicator();',
      ),
      1,
    );
  });

  test('内联样式字面量不超过预算（只许下降）', () {
    final actual = sumStyleLiterals([
      Directory('lib'),
      Directory('../core/app_kit/lib'),
    ]);
    final overBudget = <String>[];
    for (final entry in uiStyleBudget.entries) {
      final value = actual[entry.key] ?? 0;
      if (value > entry.value) {
        overBudget.add(
          '${entry.key}: 实际 $value 处，预算 ${entry.value} 处，'
          '新增 ${value - entry.value} 处',
        );
      }
    }
    expect(
      overBudget.join('\n'),
      isEmpty,
      reason:
          'TextStyle( 用 AppTextStyles，SizedBox 数字用 AppGap / AppSpacing；'
          '确实清理了存量就把 tool/ui_conventions_scanner.dart 的 uiStyleBudget 调小',
    );
  });
}
