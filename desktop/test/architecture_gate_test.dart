import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/architecture_guard.dart';

void main() {
  test('lib/ 没有新的架构违规', () {
    final violations = scanArchitecture(Directory('lib'));
    final report = violations
        .map((violation) => violation.toString())
        .join('\n');
    expect(report, isEmpty);
  });

  test('../core/app_kit/lib 没有新的架构违规', () {
    final violations = scanArchitecture(
      Directory('../core/app_kit/lib'),
      reportPrefix: '../core/app_kit/lib/',
    );
    final report = violations
        .map((violation) => violation.toString())
        .join('\n');
    expect(report, isEmpty);
  });

  test('共享层不得反向依赖主应用', () {
    final violations = scanForbiddenImports(
      Directory('../core/app_kit/lib'),
      packages: const <String>{'do_builder'},
      reportPrefix: '../core/app_kit/lib/',
    );
    final report = violations
        .map((violation) => violation.toString())
        .join('\n');
    expect(report, isEmpty);
  });

  test('反向依赖基线没有虚高：修掉的就该下调', () {
    expect(architectureBurnDown(Directory('lib')), isEmpty);
    expect(
      architectureBurnDown(
        Directory('../core/app_kit/lib'),
        reportPrefix: '../core/app_kit/lib/',
      ),
      isEmpty,
    );
  });

  test('转发文件白名单已清空：任何新的 export 垫片都会被拦下', () {
    expect(reexportShimAllowList, isEmpty);
  });

  test('门禁覆盖了全部 5 条规则', () {
    expect(
      architectureRules.keys,
      containsAll(<String>[
        'layer-direction',
        'reexport-shim',
        'module-purity',
        'layer-pure-dart',
        'package-boundary',
      ]),
    );
  });

  group('扫描器能抓到各类违规', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('arch_gate_');
    });

    tearDown(() {
      root.deleteSync(recursive: true);
    });

    void write(String relative, String source) {
      final file = File('${root.path}/$relative');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(source);
    }

    List<ArchitectureViolation> scan() => scanArchitecture(
      root,
      directionBaseline: const <String, int>{},
      shimAllowList: const <String>{},
      pureDartAllowList: const <String>{},
    );

    test('组件反向依赖页面会被拦下', () {
      write('screens/home.dart', "import '../widgets/bar.dart';\n");
      write('widgets/bar.dart', "import '../screens/home.dart';\n");
      final violations = scan();
      expect(violations, hasLength(1));
      expect(violations.single.rule, 'layer-direction');
      expect(violations.single.file, 'widgets/bar.dart');
      expect(violations.single.line, 1);
    });

    test('页面依赖组件、组件依赖 core 都算正常方向', () {
      write('screens/home.dart', "import '../widgets/bar.dart';\n");
      write('widgets/bar.dart', "import '../core/log.dart';\n");
      write('core/log.dart', 'void log() {}\n');
      expect(scan(), isEmpty);
    });

    test('modules/presentation 与 widgets 同层，允许互相引用', () {
      write(
        'modules/dashboard/presentation/cards/card.dart',
        "import '../../../../widgets/empty_state.dart';\n",
      );
      write('widgets/empty_state.dart', 'class EmptyState {}\n');
      expect(scan(), isEmpty);
    });

    test('models 里 import Flutter 会被拦下', () {
      write('models/thing.dart', "import 'package:flutter/material.dart';\n");
      final violations = scan();
      expect(violations, hasLength(1));
      expect(violations.single.rule, 'layer-pure-dart');
    });

    test('只含 export 的转发文件会被拦下', () {
      write('models/thing.dart', 'class Thing {}\n');
      write('services/thing_shim.dart', "export '../models/thing.dart';\n");
      final violations = scan();
      expect(violations, hasLength(1));
      expect(violations.single.rule, 'reexport-shim');
    });

    test('modules/task 不得依赖 dashboard 的界面', () {
      write(
        'modules/task/scheduler/job.dart',
        "import '../../dashboard/app.dart';\n",
      );
      write('modules/dashboard/app.dart', 'class App {}\n');
      final violations = scan();
      expect(violations, hasLength(1));
      expect(violations.single.rule, 'module-purity');
    });

    test('modules/task 可以依赖 models 与 data', () {
      write(
        'modules/task/scheduler/job.dart',
        "import '../../../models/thing.dart';\n",
      );
      write('models/thing.dart', 'class Thing {}\n');
      expect(scan(), isEmpty);
    });

    test('基线能吸收存量反向依赖', () {
      write('screens/home.dart', "import '../widgets/bar.dart';\n");
      write('widgets/bar.dart', "import '../screens/home.dart';\n");
      final violations = scanArchitecture(
        root,
        directionBaseline: const <String, int>{'widgets/bar.dart': 1},
        shimAllowList: const <String>{},
        pureDartAllowList: const <String>{},
      );
      expect(violations, isEmpty);
      expect(
        architectureBurnDown(
          root,
          directionBaseline: const <String, int>{'widgets/bar.dart': 1},
        ),
        isEmpty,
      );
    });
  });
}
