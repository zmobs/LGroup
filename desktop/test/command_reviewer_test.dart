import 'package:dobuilder_app_kit/services/chat/command_reviewer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const approve = CommandReview(verdict: 'approve', reason: '只读');

  test('没有 dryRun 事实时不改复核结论', () {
    expect(
      enforceDryRunGrade(
        approve,
        const <String, Object?>{},
        allowMediumAuto: false,
      ),
      approve,
    );
  });

  test('L0/L1 保留模型结论，L2/L3 强制转人工', () {
    expect(
      enforceDryRunGrade(approve, <String, Object?>{
        'dryRun': <String, Object?>{'ok': true, 'grade': 'L1'},
      }, allowMediumAuto: false).verdict,
      'approve',
    );
    for (final grade in <String>['L2', 'L3', '']) {
      final review = enforceDryRunGrade(approve, <String, Object?>{
        'dryRun': <String, Object?>{
          'ok': true,
          'grade': grade,
          'summary': '执行 1 条命令（不可回滚）',
        },
      }, allowMediumAuto: false);
      expect(review.verdict, 'confirm', reason: 'grade=$grade');
      expect(review.reason, contains('预演'));
    }
  });

  test('L2 在名额打开时保留模型结论', () {
    final review = enforceDryRunGrade(approve, <String, Object?>{
      'dryRun': <String, Object?>{
        'ok': true,
        'grade': 'L2',
        'summary': '新建 1 个目录',
      },
    }, allowMediumAuto: true);
    expect(review.verdict, 'approve');
  });

  test('预演失败强制转人工', () {
    final review = enforceDryRunGrade(approve, <String, Object?>{
      'dryRun': <String, Object?>{'ok': false, 'error': '超时'},
    }, allowMediumAuto: false);
    expect(review.verdict, 'confirm');
    expect(review.reason, contains('超时'));
  });
}
