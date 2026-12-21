import 'package:dobuilder_app_kit/core/trace_reinstall_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('includes command, error and cleanup summary', () {
    final report = buildReinstallFailureReport(
      'winget install example',
      result: {'error': '安装失败', 'exitCode': 1},
      removed: 3,
      failed: 1,
      freed: 2048,
    );

    expect(report, contains('重装命令执行失败'));
    expect(report, contains('winget install example'));
    expect(report, contains('安装失败'));
    expect(report, contains('退出码：1'));
    expect(report, contains('已删除 3 项'));
    expect(report, contains('失败 1 项'));
  });

  test('lists command execution records', () {
    final report = buildReinstallFailureReport(
      'setup.exe',
      result: {
        'error': '退出码异常',
        'results': [
          {
            'command': 'setup.exe /S',
            'exitCode': 2,
            'stdout': 'done',
            'stderr': 'denied',
          },
        ],
      },
      removed: 0,
      failed: 0,
      freed: 0,
    );

    expect(report, contains('执行记录'));
    expect(report, contains('> setup.exe /S'));
    expect(report, contains('标准输出：'));
    expect(report, contains('done'));
    expect(report, contains('错误输出：'));
    expect(report, contains('denied'));
  });
}
