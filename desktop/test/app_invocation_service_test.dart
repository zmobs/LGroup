import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/services/apps/app_invocation_service.dart';
import 'package:dobuilder_app_kit/services/apps/app_manager_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_catalog_fixture.dart';

void main() {
  late Directory dataDirectory;
  late AppManagerService apps;
  late ManagedApp workbuddy;
  late AppInvokeSpec spec;

  ProcessResult fakeResult(int exitCode, String stdout, String stderr) =>
      ProcessResult(1, exitCode, stdout, stderr);

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_invoke_');
    apps = AppManagerService(dataDirectory);
    workbuddy = testCatalog().firstWhere((app) => app.id == 'workbuddy');
    spec = workbuddy.invokeSpec('workbuddy.run')!;
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  AppInvocationService serviceWith({
    required ProcessInvoker invoker,
    InstallProbe? probe,
    ExecutableResolver? resolver,
  }) {
    return AppInvocationService(
      apps,
      invoker: invoker,
      probe: probe ?? (app) async => const AppInstallStatus(installed: true),
      resolver: resolver ?? (app, {configuredPath}) async => '/fake/app',
    );
  }

  group('参数校验', () {
    test('缺少必填参数时直接拒绝，不启动进程', () async {
      var called = 0;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              called++;
              return fakeResult(0, '', '');
            },
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{});
      expect(result.outcome, AppInvokeOutcome.invalidArguments);
      expect(called, 0);
    });

    test('拒绝 schema 之外的参数与白名单之外的工具', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(0, '', ''),
      );
      expect(
        (await service.invoke(workbuddy, spec, <String, dynamic>{
          'instruction': '任务',
          'unknown': 'x',
        })).outcome,
        AppInvokeOutcome.invalidArguments,
      );
      expect(
        (await service.invoke(workbuddy, spec, <String, dynamic>{
          'instruction': '任务',
          'allowedTools': <String>['Write'],
        })).outcome,
        AppInvokeOutcome.invalidArguments,
      );
    });

    test('超长指令被拒绝', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(0, '', ''),
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': 'x' * 4001,
      });
      expect(result.outcome, AppInvokeOutcome.invalidArguments);
    });

    test('跨应用调用被拒绝', () async {
      final rustdesk = testCatalog().firstWhere((app) => app.id == 'rustdesk');
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(0, '', ''),
      );
      final result = await service.invoke(rustdesk, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(result.outcome, AppInvokeOutcome.invalidArguments);
    });
  });

  group('未安装是一等公民失败', () {
    test('可执行文件解析不到时返回 notInstalled，不抛异常', () async {
      var called = 0;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              called++;
              return fakeResult(0, '', '');
            },
        resolver: (app, {configuredPath}) async => null,
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(result.outcome, AppInvokeOutcome.notInstalled);
      expect(result.message, contains('未安装'));
      expect(result.ok, isFalse);
      expect(called, 0);
    });
  });

  group('执行与结果分类', () {
    test('退出码 0 返回 launched，参数作为独立 argv 元素', () async {
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(0, '{"result":"ok"}', '');
            },
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '总结周报',
        'allowedTools': <String>['Read', 'Grep'],
      });
      expect(result.outcome, AppInvokeOutcome.launched);
      expect(result.ok, isTrue);
      expect(result.stdout, '{"result":"ok"}');
      expect(captured, contains('总结周报'));
      expect(captured, contains('Read,Grep'));
      expect(captured, isNot(contains('总结周报 --allowedTools')));
    });

    test('非 0 退出码返回 failed', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(2, '', 'something went wrong'),
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(result.outcome, AppInvokeOutcome.failed);
      expect(result.message, contains('退出码 2'));
    });

    test('超时返回 timedOut', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => throw TimeoutException('too slow'),
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(result.outcome, AppInvokeOutcome.timedOut);
    });

    test('输出按上限截断', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(0, 'x' * 10000, ''),
      );
      // 自定义一个带小输出上限的 app + spec，归属校验能通过。
      final smallSpec = AppInvokeSpec(
        id: 'tiny.run',
        label: 'tiny',
        description: '测试截断',
        parameters: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        argvTemplate: const <String>[],
        maxOutputBytes: 100,
      );
      final tinyApp = ManagedApp(
        id: 'tiny',
        name: 'Tiny',
        description: '测试用',
        platforms: <String, AppPlatformSpec>{
          AppPlatforms.win64: AppPlatformSpec(detectPaths: <String>[]),
        },
        invokes: <AppInvokeSpec>[smallSpec],
      );
      final result = await service.invoke(
        tinyApp,
        smallSpec,
        <String, dynamic>{},
      );
      expect(result.outcome, AppInvokeOutcome.launched);
      expect(result.stdout.length, lessThan(200));
      expect(result.stdout, contains('已截断'));
    }, skip: !Platform.isWindows);
  });

  group('owner 运行选项', () {
    test('默认不追加 -y 与 --resume', () async {
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(0, '{}', '');
            },
      );
      await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(captured, isNot(contains('-y')));
      expect(captured, isNot(contains('--resume')));
    });

    test('owner 打开开关后追加 -y 与 --resume，并记下新的 session_id', () async {
      await apps.saveRuntimeOptions(
        'workbuddy',
        const AppRuntimeOptions(
          skipPermissions: true,
          resumeSession: true,
          sessionId: 'sess_old',
        ),
      );
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(
                0,
                '{"result":"ok","session_id":"sess_new"}',
                '',
              );
            },
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '继续上次任务',
      });
      expect(result.ok, isTrue);
      expect(captured, contains('-y'));
      expect(captured, contains('--resume'));
      expect(captured, contains('sess_old'));
      final saved = await apps.loadRuntimeOptions('workbuddy');
      expect(saved.sessionId, 'sess_new');
      expect(saved.skipPermissions, isTrue);
      expect(saved.resumeSession, isTrue);
    });

    test('复杂任务：按任务给的会话续接，不写本机全局会话', () async {
      // 本机「按应用」记住的是 sess_old，但这条是任务调用，必须用任务给的 id。
      await apps.saveRuntimeOptions(
        'workbuddy',
        const AppRuntimeOptions(resumeSession: true, sessionId: 'sess_old'),
      );
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(
                0,
                '{"result":"ok","session_id":"sess_task"}',
                '',
              );
            },
      );
      final result = await service.invoke(
        workbuddy,
        spec,
        <String, dynamic>{'instruction': '第二轮'},
        resumeSessionId: 'sess_task_1',
        sessionScoped: true,
      );
      expect(captured, contains('--resume'));
      expect(captured, contains('sess_task_1'));
      expect(result.sessionId, 'sess_task');
      // 全局会话不被任务覆盖。
      final saved = await apps.loadRuntimeOptions('workbuddy');
      expect(saved.sessionId, 'sess_old');
    });

    test('复杂任务首轮没有会话 id 时开新会话，不续本机全局会话', () async {
      await apps.saveRuntimeOptions(
        'workbuddy',
        const AppRuntimeOptions(resumeSession: true, sessionId: 'sess_old'),
      );
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(0, '{"session_id":"sess_new"}', '');
            },
      );
      await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '第一轮',
      }, sessionScoped: true);
      expect(captured, isNot(contains('--resume')));
      final saved = await apps.loadRuntimeOptions('workbuddy');
      expect(saved.sessionId, 'sess_old');
    });

    test('可选参数按 schema 默认值补齐，占位符不会原样进 argv', () async {
      List<String>? captured;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              captured = args;
              return fakeResult(0, '{}', '');
            },
      );
      // 只传 instruction：allowedTools 走 catalog 的默认值。
      await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '检查依赖',
      });
      expect(captured, contains('Read,Grep,WebSearch'));
      expect(captured, isNot(contains('{allowedTools}')));
    });

    test('stderr 里疑似 token 的行不回传', () async {
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(2, '', 'Authorization: Bearer abc\nbad exit'),
      );
      final result = await service.invoke(workbuddy, spec, <String, dynamic>{
        'instruction': '任务',
      });
      expect(result.outcome, AppInvokeOutcome.failed);
      expect(result.stderr, isNot(contains('Bearer')));
      expect(result.stderr, contains('bad exit'));
    });
  });

  group('工作目录', () {
    ManagedApp wrangler() =>
        testCatalog().firstWhere((app) => app.id == 'wrangler');

    AppInvokeSpec deploySpec() => wrangler().invokeSpec('wrangler.deploy')!;

    test('未设置工作目录时规范失败，不启动进程', () async {
      var called = 0;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              called++;
              return fakeResult(0, '', '');
            },
      );
      final result = await service.invoke(
        wrangler(),
        deploySpec(),
        <String, dynamic>{},
      );
      expect(result.outcome, AppInvokeOutcome.invalidArguments);
      expect(result.message, contains('未设置项目目录'));
      expect(called, 0);
    });

    test('设置的目录不存在时规范失败', () async {
      await apps.saveRuntimeOptions(
        'wrangler',
        const AppRuntimeOptions(workingDirectory: r'Z:\不存在的目录'),
      );
      final service = serviceWith(
        invoker: (
          exe,
          args, {
          Duration timeout = const Duration(seconds: 120),
          String? workingDirectory,
        }) async => fakeResult(0, '', ''),
      );
      final result = await service.invoke(
        wrangler(),
        deploySpec(),
        <String, dynamic>{},
      );
      expect(result.outcome, AppInvokeOutcome.invalidArguments);
      expect(result.message, contains('目录不存在'));
    });

    test('owner 设置的目录存在时传给执行器', () async {
      final projectDir = Directory(p.join(dataDirectory.path, 'worker-app'))
        ..createSync();
      await apps.saveRuntimeOptions(
        'wrangler',
        AppRuntimeOptions(workingDirectory: projectDir.path),
      );
      String? capturedDirectory;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              capturedDirectory = workingDirectory;
              return fakeResult(0, 'deployed', '');
            },
      );
      final result = await service.invoke(
        wrangler(),
        deploySpec(),
        <String, dynamic>{},
      );
      expect(result.outcome, AppInvokeOutcome.launched);
      expect(capturedDirectory, projectDir.path);
    });

    test('不需要工作目录的动作不受影响', () async {
      final whoamiSpec = wrangler().invokeSpec('wrangler.whoami')!;
      String? capturedDirectory;
      final service = serviceWith(
        invoker:
            (
              exe,
              args, {
              Duration timeout = const Duration(seconds: 120),
              String? workingDirectory,
            }) async {
              capturedDirectory = workingDirectory;
              return fakeResult(0, 'account', '');
            },
      );
      final result = await service.invoke(
        wrangler(),
        whoamiSpec,
        <String, dynamic>{},
      );
      expect(result.outcome, AppInvokeOutcome.launched);
      expect(capturedDirectory, isNull);
    });
  });
}
