import 'package:do_builder/screens/topics_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('复杂任务默认名称', () {
    test('应用 + 项目直接拼成「应用 · 项目」', () {
      expect(
        buildComplexTaskName(appName: 'WorkBuddy', projectName: 'DoBuilder'),
        'WorkBuddy · DoBuilder',
      );
    });

    test('缺少项目时只留应用名，全空兜底成「远程应用会话」', () {
      expect(
        buildComplexTaskName(appName: 'OpenCode', projectName: '  '),
        'OpenCode',
      );
      expect(buildComplexTaskName(appName: '', projectName: ''), '远程应用会话');
    });

    test('撞名时补序号，同名也能区分', () {
      expect(
        buildComplexTaskName(
          appName: 'WorkBuddy',
          projectName: 'DoBuilder',
          existingNames: const <String>{'WorkBuddy · DoBuilder'},
        ),
        'WorkBuddy · DoBuilder（2）',
      );
      expect(
        buildComplexTaskName(
          appName: 'WorkBuddy',
          projectName: 'DoBuilder',
          existingNames: const <String>{
            'WorkBuddy · DoBuilder',
            'WorkBuddy · DoBuilder（2）',
          },
        ),
        'WorkBuddy · DoBuilder（3）',
      );
    });

    test('长名字撞名时先截短主名，再加序号，整体不超 24 字', () {
      const base = 'WorkBuddy · InputStoryClientWithAVeryLongName';
      final name = buildComplexTaskName(
        appName: 'WorkBuddy',
        projectName: 'InputStoryClientWithAVeryLongName',
        existingNames: const <String>{base},
      );
      expect(name.length, 24);
      expect(name, endsWith('（2）'));
    });

    test('超过 24 字按服务端上限截断', () {
      final name = buildComplexTaskName(
        appName: 'WorkBuddy',
        projectName: 'InputStoryClientWithAVeryLongName',
      );
      expect(name.length, 24);
      expect(name, 'WorkBuddy · InputStoryCl');
    });
  });
}
