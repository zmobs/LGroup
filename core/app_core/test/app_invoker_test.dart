import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  ProcessResult result(int exitCode, String stdout, String stderr) =>
      ProcessResult(1, exitCode, stdout, stderr);

  AppInvokeSpec spec({
    bool supportsProjectDirectory = false,
    bool supportsWorkingDirectory = false,
    bool supportsSessionResume = true,
  }) {
    return AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试用动作',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['--run', '{instruction}'],
      supportsSessionResume: supportsSessionResume,
      supportsProjectDirectory: supportsProjectDirectory,
      supportsWorkingDirectory: supportsWorkingDirectory,
    );
  }

  ManagedApp appFor(AppInvokeSpec value) {
    return ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: '测试应用',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.win64: const AppPlatformSpec(detectPaths: <String>[]),
        AppPlatforms.mac64: const AppPlatformSpec(detectPaths: <String>[]),
        AppPlatforms.linux64: const AppPlatformSpec(detectPaths: <String>[]),
      },
      invokes: <AppInvokeSpec>[value],
    );
  }

  AppInvoker invoker({
    required AppProcessRunner runner,
    AppExecutableResolver? resolver,
    AppRuntimeOptions options = const AppRuntimeOptions(),
    void Function(String appId, AppRuntimeOptions options)? onSave,
  }) {
    return AppInvoker(
      runner: runner,
      resolver: resolver ?? (app, {configuredPath}) async => '/fake/demo',
      loadRuntimeOptions: (appId) async => options,
      saveRuntimeOptions: (appId, next) async => onSave?.call(appId, next),
    );
  }

  test('boolean 参数通过校验，非布尔值被拒绝且不启动进程', () async {
    final value = AppInvokeSpec(
      id: 'deskflow.client',
      label: 'Deskflow 被控',
      description: '测试布尔参数',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'remoteHost': <String, dynamic>{'type': 'string'},
          'enabled': <String, dynamic>{'type': 'boolean'},
        },
        'required': <String>['enabled'],
      },
      argvTemplate: const <String>['client'],
    );
    final demo = appFor(value);
    var calls = 0;
    final testInvoker = invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async {
            calls++;
            return result(0, '', '');
          },
    );

    final invalid = await testInvoker.invoke(demo, value, <String, dynamic>{
      'enabled': 'true',
    });
    expect(invalid.outcome, AppInvokeOutcome.invalidArguments);
    expect(invalid.message, contains('enabled 必须是布尔值'));
    expect(calls, 0);

    final ok = await testInvoker.invoke(demo, value, <String, dynamic>{
      'enabled': true,
    });
    expect(ok.outcome, AppInvokeOutcome.launched);
    expect(calls, 1);
  });

  test('缺少必填参数时拒绝，不启动进程', () async {
    var calls = 0;
    final value = spec();
    final demo = appFor(value);
    final resultValue = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async {
            calls++;
            return result(0, '', '');
          },
    ).invoke(demo, value, const <String, dynamic>{});

    expect(resultValue.outcome, AppInvokeOutcome.invalidArguments);
    expect(calls, 0);
  });

  test('可执行文件缺失时返回 notInstalled', () async {
    final value = spec();
    final demo = appFor(value);
    final resultValue = await invoker(
      runner: (
        exe,
        args, {
        Duration timeout = const Duration(seconds: 120),
        String? workingDirectory,
      }) async => result(0, '', ''),
      resolver: (app, {configuredPath}) async => null,
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(resultValue.outcome, AppInvokeOutcome.notInstalled);
    expect(resultValue.ok, isFalse);
  });

  test('参数作为独立 argv 元素传入，成功返回 stdout', () async {
    final value = spec();
    final demo = appFor(value);
    List<String>? captured;
    final resultValue = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async {
            captured = args;
            return result(0, '{"result":"ok"}', '');
          },
    ).invoke(demo, value, <String, dynamic>{'instruction': '总结周报'});

    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.stdout, '{"result":"ok"}');
    expect(captured, <String>['--run', '总结周报']);
  });

  test('超时返回 timedOut', () async {
    final value = spec();
    final demo = appFor(value);
    final resultValue = await invoker(
      runner: (
        exe,
        args, {
        Duration timeout = const Duration(seconds: 120),
        String? workingDirectory,
      }) async => throw TimeoutException('slow'),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(resultValue.outcome, AppInvokeOutcome.timedOut);
  });

  test('任务会话优先于本机全局会话，且不写回全局会话', () async {
    final value = spec();
    final demo = appFor(value);
    List<String>? captured;
    AppRuntimeOptions? saved;
    final resultValue =
        await invoker(
          runner:
              (
                exe,
                args, {
                Duration timeout = const Duration(seconds: 120),
                String? workingDirectory,
              }) async {
                captured = args;
                return result(0, '{"session_id":"sess_new"}', '');
              },
          options: const AppRuntimeOptions(
            resumeSession: true,
            sessionId: 'sess_global',
          ),
          onSave: (appId, next) => saved = next,
        ).invoke(
          demo,
          value,
          <String, dynamic>{'instruction': '第二轮'},
          resumeSessionId: 'sess_task',
          sessionScoped: true,
        );

    expect(captured, containsAllInOrder(<String>['--resume', 'sess_task']));
    expect(resultValue.sessionId, 'sess_new');
    expect(saved, isNull);
  });

  test('需要项目目录但未设置时规范失败', () async {
    final value = spec(supportsWorkingDirectory: true);
    final demo = appFor(value);
    var calls = 0;
    final resultValue = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async {
            calls++;
            return result(0, '', '');
          },
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(resultValue.outcome, AppInvokeOutcome.invalidArguments);
    expect(calls, 0);
  });

  test('stderr 中疑似凭据的行被过滤', () async {
    final value = spec();
    final demo = appFor(value);
    final resultValue = await invoker(
      runner: (
        exe,
        args, {
        Duration timeout = const Duration(seconds: 120),
        String? workingDirectory,
      }) async => result(2, '', 'Authorization: Bearer abc\nbad exit'),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(resultValue.outcome, AppInvokeOutcome.failed);
    expect(resultValue.stderr, contains('bad exit'));
    expect(resultValue.stderr, isNot(contains('Bearer')));
  });

  test('可选参数组未填时整组省略，填写后按独立 argv 追加', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试可选参数',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
          'model': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}'],
      optionalArgvGroups: const <List<String>>[
        <String>['-m', '{model}'],
      ],
    );
    final demo = appFor(value);
    final captured = <List<String>>[];
    final testInvoker = invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async {
            captured.add(List<String>.from(args));
            return result(0, 'ok', '');
          },
    );
    await testInvoker.invoke(demo, value, <String, dynamic>{
      'instruction': '任务',
    });
    await testInvoker.invoke(demo, value, <String, dynamic>{
      'instruction': '任务',
      'model': 'provider/model',
    });
    expect(captured[0], <String>['run', '任务']);
    expect(captured[1], <String>['run', '任务', '-m', 'provider/model']);
  });

  test('OpenCode 事件流提取会话与回复，续接用 --session', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试事件流',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      resumeFlag: '--session',
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    List<String>? captured;
    final resultValue =
        await invoker(
          runner:
              (
                exe,
                args, {
                Duration timeout = const Duration(seconds: 120),
                String? workingDirectory,
              }) async {
                captured = args;
                return result(
                  0,
                  <String>[
                    '{"type":"step_start","sessionID":"ses_abc"}',
                    '{"type":"text","text":"第一段"}',
                    '{"type":"text","text":"最终回复"}',
                  ].join('\n'),
                  '',
                );
              },
        ).invoke(
          demo,
          value,
          <String, dynamic>{'instruction': '任务'},
          resumeSessionId: 'ses_abc',
          sessionScoped: true,
        );

    expect(captured, containsAllInOrder(<String>['--session', 'ses_abc']));
    expect(captured, isNot(contains('--resume')));
    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.sessionId, 'ses_abc');
    expect(resultValue.reply, '最终回复');
  });

  test('WorkBuddy JSON 输出提取 result 作为回复', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试 JSON 输出',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      supportsSessionResume: true,
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    final resultValue =
        await invoker(
          runner: (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async => result(0, '{"result":"完成","session_id":"sess_new"}', ''),
        ).invoke(demo, value, <String, dynamic>{
          'instruction': '任务',
        }, sessionScoped: true);

    expect(resultValue.sessionId, 'sess_new');
    expect(resultValue.reply, '完成');
  });

  test('脚本入口交给解释器启动并注入固定环境变量', () async {
    final directory = await Directory.systemTemp.createTemp(
      'app_invoker_node_',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final script = File(p.join(directory.path, 'codebuddy'))
      ..writeAsStringSync('#!/usr/bin/env node\n');
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试解释器启动',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      interpreter: 'node',
      environment: const <String, String>{
        'CODEBUDDY_FORCE_LITE_WB_BUNDLE': '1',
      },
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    String? seenExecutable;
    List<String>? seenArguments;
    Map<String, String>? seenEnvironment;
    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => script.path,
      environmentRunner:
          (
            executable,
            arguments, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
            Map<String, String>? environment,
          }) async {
            seenExecutable = executable;
            seenArguments = arguments;
            seenEnvironment = environment;
            return result(0, '{"result":"完成"}', '');
          },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final invocation = await testInvoker.invoke(demo, value, <String, dynamic>{
      'instruction': '任务',
    });

    expect(invocation.outcome, AppInvokeOutcome.launched);
    expect(seenExecutable, 'node');
    expect(seenArguments, <String>[script.path, '-p', '任务']);
    expect(seenEnvironment, <String, String>{
      'CODEBUDDY_FORCE_LITE_WB_BUNDLE': '1',
    });
    expect(invocation.reply, '完成');
  });

  test('动作环境变量里的 {home} 占位符在启动前展开为用户目录', () async {
    final dir = await Directory.systemTemp.createTemp('app-invoker-home-');
    addTearDown(() => dir.delete(recursive: true));
    final script = File('${dir.path}/script.js')..writeAsStringSync('// demo');
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试 {home} 展开',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      environment: const <String, String>{
        'CODEBUDDY_AUTH_FILE_PATH':
            '{home}/.lgroup/workbuddy-cli/auth/workbuddy-desktop.info',
      },
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    Map<String, String>? seenEnvironment;
    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => script.path,
      environmentRunner:
          (
            executable,
            arguments, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
            Map<String, String>? environment,
          }) async {
            seenEnvironment = environment;
            return result(0, '{"result":"完成"}', '');
          },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    await testInvoker.invoke(demo, value, <String, dynamic>{
      'instruction': '任务',
    });

    final rawHome = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'])
        : Platform.environment['HOME'];
    expect(
      seenEnvironment?['CODEBUDDY_AUTH_FILE_PATH'],
      '${rawHome!.replaceAll(r'\', '/')}/.lgroup/workbuddy-cli/auth/workbuddy-desktop.info',
    );
  });

  test('CLI 未登录（退出码 0、stdout 为空、stderr 提示登录）返回明确失败', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试未登录',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    final invocation = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async => result(
            0,
            '',
            'Authentication required. Please use /login command to sign in to your account',
          ),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(invocation.outcome, AppInvokeOutcome.failed);
    expect(invocation.message, contains('未登录'));
    expect(invocation.message, contains('/login'));
  });

  test('结构化输出动作误启动桌面端启动器时判失败，不静默成功', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试启动器激活日志',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    final invocation = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async => result(
            0,
            'activation-log launch version=5.13.2 pendingRevision=0\n'
                'activation-log launch child-started pid=39536\n',
            '',
          ),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(invocation.outcome, AppInvokeOutcome.failed);
    expect(invocation.message, contains('桌面端启动器'));
    expect(invocation.message, contains('没有真正执行'));
  });

  test('结构化输出动作退出码 0 但没有可解析结果时判失败', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试空回复',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    final invocation = await invoker(
      runner: (
        exe,
        args, {
        Duration timeout = const Duration(seconds: 120),
        String? workingDirectory,
      }) async => result(0, '', ''),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(invocation.outcome, AppInvokeOutcome.failed);
    expect(invocation.message, contains('没有返回结果'));
  });

  test('jsonObject 输出前有日志行时，仍能从最后一个 JSON 对象提取结果', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试带前缀日志的 JSON 输出',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['-p', '{instruction}'],
      supportsSessionResume: true,
      outputFormat: AppInvokeOutputFormat.jsonObject,
    );
    final demo = appFor(value);
    final invocation =
        await invoker(
          runner:
              (
                exe,
                args, {
                Duration timeout = const Duration(seconds: 120),
                String? workingDirectory,
              }) async => result(
                0,
                'debug: starting cli\n{"result":"完成","session_id":"sess_log"}\n',
                '',
              ),
        ).invoke(demo, value, <String, dynamic>{
          'instruction': '任务',
        }, sessionScoped: true);

    expect(invocation.outcome, AppInvokeOutcome.launched);
    expect(invocation.reply, '完成');
    expect(invocation.sessionId, 'sess_log');
  });

  test('streaming 动作逐行提取 phase 并按 seq 单调上报', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试流式进度',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      streaming: true,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    final phases = <String>[];
    final seqs = <int>[];
    final notes = <String>[];

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async =>
          _FakeProcess(stdout: stdout.stream, exitCode: exit.future),
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '任务'},
      sessionScoped: true,
      onPhase: (phase, seq, note) {
        phases.add(phase);
        seqs.add(seq);
        notes.add(note);
      },
    );

    stdout.add(
      utf8.encode(
        <String>[
              '{"type":"step_start","sessionID":"ses_stream"}',
              '{"type":"tool_use","part":{"type":"tool_use","tool":"bash"}}',
              '{"type":"step_finish"}',
              '{"type":"session.idle"}',
              '{"type":"text","text":"最终回复"}',
            ].join('\n') +
            '\n',
      ),
    );
    await stdout.close();
    exit.complete(0);
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.sessionId, 'ses_stream');
    expect(resultValue.reply, '最终回复');
    expect(phases, <String>['thinking', 'tool_call', 'working', 'done']);
    expect(seqs, <int>[1, 2, 3, 4]);
    expect(notes[1], 'bash');
  });

  test('WorkBuddy stream-json 逐行解析阶段、会话与最终回复', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试 WorkBuddy 事件流',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>[
        '-p',
        '{instruction}',
        '--output-format',
        'stream-json',
      ],
      supportsSessionResume: true,
      streaming: true,
      outputFormat: AppInvokeOutputFormat.jsonEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    final phases = <String>[];
    final notes = <String>[];

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/codebuddy',
      processStarter: (exe, args, {String? workingDirectory}) async =>
          _FakeProcess(stdout: stdout.stream, exitCode: exit.future),
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '任务'},
      sessionScoped: true,
      onPhase: (phase, seq, note) {
        phases.add(phase);
        notes.add(note);
      },
    );

    stdout.add(
      utf8.encode(
        <String>[
              '{"type":"system","subtype":"init","session_id":"sess_wb"}',
              '{"type":"assistant","session_id":"sess_wb","message":{"role":"assistant","content":[{"type":"thinking","thinking":"想一下"}]}}',
              '{"type":"assistant","session_id":"sess_wb","message":{"role":"assistant","content":[{"type":"tool_use","name":"Read","input":{}}]}}',
              '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}',
              '{"type":"assistant","session_id":"sess_wb","message":{"role":"assistant","content":[{"type":"text","text":"最终回答"}]}}',
              '{"type":"result","subtype":"success","is_error":false,"result":"最终回答","session_id":"sess_wb"}',
            ].join('\n') +
            '\n',
      ),
    );
    await stdout.close();
    exit.complete(0);
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.sessionId, 'sess_wb');
    expect(resultValue.reply, '最终回答');
    expect(phases, <String>['thinking', 'tool_call', 'working', 'done']);
    expect(notes, contains('Read'));
  });

  test('WorkBuddy stream-json 终态为错误事件时判失败，不把错误文本当回复', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试 WorkBuddy 事件流错误终态',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>[
        '-p',
        '{instruction}',
        '--output-format',
        'stream-json',
      ],
      supportsSessionResume: true,
      outputFormat: AppInvokeOutputFormat.jsonEvents,
    );
    final demo = appFor(value);
    final invocation =
        await invoker(
          runner:
              (
                exe,
                args, {
                Duration timeout = const Duration(seconds: 120),
                String? workingDirectory,
              }) async => result(
                0,
                '{"type":"system","subtype":"init","session_id":"sess_err"}\n'
                    '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"模型额度不足","session_id":"sess_err"}\n',
                '',
              ),
        ).invoke(demo, value, <String, dynamic>{
          'instruction': '任务',
        }, sessionScoped: true);

    expect(invocation.outcome, AppInvokeOutcome.failed);
    expect(invocation.message, contains('模型额度不足'));
  });

  test('WorkBuddy stream-json 错误原因在 errors 数组且未登录时给出可操作提示', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试 WorkBuddy 事件流 errors 数组',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>[
        '-p',
        '{instruction}',
        '--output-format',
        'stream-json',
      ],
      outputFormat: AppInvokeOutputFormat.jsonEvents,
    );
    final demo = appFor(value);
    final invocation = await invoker(
      runner:
          (
            exe,
            args, {
            Duration timeout = const Duration(seconds: 120),
            String? workingDirectory,
          }) async => result(
            0,
            '{"type":"result","subtype":"error_during_execution","is_error":true,'
                '"errors":["Authentication required. Please use /login command to sign in to your account"]}\n',
            '',
          ),
    ).invoke(demo, value, <String, dynamic>{'instruction': '任务'});

    expect(invocation.outcome, AppInvokeOutcome.failed);
    expect(invocation.message, contains('CLI 未登录'));
    expect(invocation.message, contains('/login'));
    expect(invocation.message, isNot(contains('error_during_execution')));
  });

  test('streaming 结构化事件不被提前丢弃且 seq 单调递增', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试结构化运行事件',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      streaming: true,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    final events = <AppRunEvent>[];

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async =>
          _FakeProcess(stdout: stdout.stream, exitCode: exit.future),
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '任务'},
      sessionScoped: true,
      onEvent: events.add,
    );

    stdout.add(
      utf8.encode(
        <String>[
              '{"type":"step_start","sessionID":"ses_ev"}',
              '{"type":"text","part":{"type":"text","text":"中间文本"}}',
              '{"type":"text","part":{"type":"text","text":"中间文本"}}',
              '{"type":"permission.asked","interactionId":"int_ev_1","prompt":"允许？"}',
              '{"type":"artifact","artifact":{"name":"report.txt","path":"/tmp/report.txt"}}',
              '{"type":"tool_use","part":{"tool":"bash"}}',
              '{"type":"text","text":"最终回复"}',
            ].join('\n') +
            '\n',
      ),
    );
    await stdout.close();
    exit.complete(0);
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.reply, '最终回复');
    expect(events.map((e) => e.seq), <int>[
      for (var i = 1; i <= events.length; i++) i,
    ]);
    expect(
      events.map((e) => e.kind),
      containsAllInOrder(<String>[
        'phase',
        'assistant_text',
        'assistant_text',
        'interaction',
        'artifact',
        'tool_call',
      ]),
    );
    expect(
      events
          .firstWhere((e) => e.kind == 'interaction')
          .interaction
          ?.interactionId,
      'int_ev_1',
    );
    expect(
      events.firstWhere((e) => e.kind == 'artifact').artifact?.name,
      'report.txt',
    );
  });

  test('取消探针命中时终止进程并返回 canceled', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试取消',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      streaming: true,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    var canceled = false;
    var killed = false;

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async =>
          _FakeProcess(
            stdout: stdout.stream,
            exitCode: exit.future,
            onKill: () {
              killed = true;
              stdout.close();
              if (!exit.isCompleted) {
                exit.complete(-1);
              }
            },
          ),
      processKiller: (process) async {
        if (process is _FakeProcess) {
          process.onKill?.call();
        }
      },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '任务'},
      sessionScoped: true,
      onPhase: (phase, seq, note) {},
      isCanceled: () => canceled,
    );

    stdout.add(utf8.encode('{"type":"step_start","sessionID":"ses_x"}\n'));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    canceled = true;
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.canceled);
    expect(killed, isTrue);
  });

  test('交互过期事件匹配当前交互时终止进程并返回 timedOut', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试交互过期',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      streaming: true,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    var killed = false;
    final channel = AppInvokeInputChannel();
    addTearDown(channel.close);

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async =>
          _FakeProcess(
            stdout: stdout.stream,
            exitCode: exit.future,
            onKill: () {
              killed = true;
              if (!stdout.isClosed) {
                stdout.close();
              }
              if (!exit.isCompleted) {
                exit.complete(-1);
              }
            },
          ),
      processKiller: (process) async {
        if (process is _FakeProcess) {
          process.onKill?.call();
        }
      },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '任务'},
      sessionScoped: true,
      inputChannel: channel,
      onEvent: (_) {},
    );

    stdout.add(
      utf8.encode('{"type":"permission.asked","interactionId":"int_exp"}\n'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    channel.expire(interactionId: 'int_exp');
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.timedOut);
    expect(resultValue.message, '交互已过期');
    expect(killed, isTrue);
  });

  test('resumeFallback 收到回答后终止本轮并续接，最终返回结果', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试续接回退',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: true,
      streaming: true,
      interactionTransport: AppInteractionTransport.resumeFallback,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout1 = StreamController<List<int>>();
    final exit1 = Completer<int>();
    final stdout2 = StreamController<List<int>>();
    final exit2 = Completer<int>();
    final capturedArgs = <List<String>>[];
    var startCount = 0;
    final channel = AppInvokeInputChannel();
    addTearDown(channel.close);

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async {
        capturedArgs.add(List<String>.from(args));
        startCount++;
        if (startCount == 1) {
          return _FakeProcess(
            stdout: stdout1.stream,
            exitCode: exit1.future,
            onKill: () {
              if (!stdout1.isClosed) {
                stdout1.close();
              }
              if (!exit1.isCompleted) {
                exit1.complete(-1);
              }
            },
          );
        }
        return _FakeProcess(
          stdout: stdout2.stream,
          exitCode: exit2.future,
          onKill: () {
            if (!stdout2.isClosed) {
              stdout2.close();
            }
            if (!exit2.isCompleted) {
              exit2.complete(-1);
            }
          },
        );
      },
      processKiller: (process) async {
        if (process is _FakeProcess) {
          process.onKill?.call();
        }
      },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '原任务'},
      sessionScoped: true,
      inputChannel: channel,
      onEvent: (_) {},
    );

    stdout1.add(
      utf8.encode(
        '{"type":"step_start","sessionID":"ses_r"}\n'
        '{"type":"permission.asked","interactionId":"int_r"}\n',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    channel.answer(interactionId: 'int_r', answer: '选 A');

    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (startCount < 2) {
      if (DateTime.now().isAfter(deadline)) {
        fail('等待续接进程启动超时');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    stdout2.add(
      utf8.encode(
        '{"type":"step_start","sessionID":"ses_r"}\n'
        '{"type":"text","text":"完成"}\n',
      ),
    );
    await stdout2.close();
    exit2.complete(0);
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.launched);
    expect(resultValue.reply, '完成');
    expect(startCount, 2);
    expect(capturedArgs[0], <String>['run', '原任务', '--format', 'json']);
    expect(capturedArgs[1], <String>[
      'run',
      '用户回答：选 A\n请基于该回答继续完成原任务',
      '--format',
      'json',
      '--resume',
      'ses_r',
    ]);
  });

  test('resumeFallback 不支持会话续接时返回失败并说明原因', () async {
    final value = AppInvokeSpec(
      id: 'demo.run',
      label: '执行 Demo 任务',
      description: '测试无法续接',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'instruction': <String, dynamic>{'type': 'string'},
        },
        'required': <String>['instruction'],
      },
      argvTemplate: const <String>['run', '{instruction}', '--format', 'json'],
      supportsSessionResume: false,
      streaming: true,
      interactionTransport: AppInteractionTransport.resumeFallback,
      outputFormat: AppInvokeOutputFormat.opencodeEvents,
    );
    final demo = appFor(value);
    final stdout = StreamController<List<int>>();
    final exit = Completer<int>();
    var startCount = 0;
    final channel = AppInvokeInputChannel();
    addTearDown(channel.close);

    final testInvoker = AppInvoker(
      resolver: (app, {configuredPath}) async => '/fake/opencode',
      processStarter: (exe, args, {String? workingDirectory}) async {
        startCount++;
        return _FakeProcess(
          stdout: stdout.stream,
          exitCode: exit.future,
          onKill: () {
            if (!stdout.isClosed) {
              stdout.close();
            }
            if (!exit.isCompleted) {
              exit.complete(-1);
            }
          },
        );
      },
      processKiller: (process) async {
        if (process is _FakeProcess) {
          process.onKill?.call();
        }
      },
      loadRuntimeOptions: (appId) async => const AppRuntimeOptions(),
      saveRuntimeOptions: (appId, options) async {},
    );

    final pending = testInvoker.invoke(
      demo,
      value,
      <String, dynamic>{'instruction': '原任务'},
      sessionScoped: true,
      inputChannel: channel,
      onEvent: (_) {},
    );

    stdout.add(
      utf8.encode('{"type":"permission.asked","interactionId":"int_n"}\n'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    channel.answer(interactionId: 'int_n', answer: '选 A');
    final resultValue = await pending;

    expect(resultValue.outcome, AppInvokeOutcome.failed);
    expect(resultValue.message, contains('无法继续'));
    expect(startCount, 1);
  });
}

/// 流式执行测试替身：只提供 invoker 读取的 stdout / stderr / exitCode / kill。
class _FakeProcess implements Process {
  _FakeProcess({
    required this.stdout,
    required this.exitCode,
    Stream<List<int>>? stderrStream,
    this.onKill,
  }) : stderr = stderrStream ?? const Stream<List<int>>.empty();

  @override
  int get pid => 999999;

  @override
  final Stream<List<int>> stdout;

  @override
  final Stream<List<int>> stderr;

  @override
  final Future<int> exitCode;

  final void Function()? onKill;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    onKill?.call();
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
