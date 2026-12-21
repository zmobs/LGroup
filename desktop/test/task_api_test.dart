import 'dart:io';

import 'package:dobuilder_app_kit/services/apps/app_invocation_service.dart';
import 'package:dobuilder_app_kit/services/apps/app_manager_service.dart';
import 'package:dobuilder_app_kit/services/automation/task_api.dart';
import 'package:dobuilder_app_kit/services/automation/url_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_catalog_fixture.dart';

Matcher throwsTaskApi(String code) {
  return throwsA(
    isA<TaskApiException>().having((error) => error.code, 'code', code),
  );
}

TaskApiHost buildApi({
  Set<TaskCapability> capabilities = const <TaskCapability>{
    TaskCapability.http,
    TaskCapability.storage,
    TaskCapability.notify,
  },
  Set<String> hosts = const <String>{'example.com'},
  http.Client? client,
  Future<List<InternetAddress>> Function(String host)? resolver,
  void Function(String title, String body)? notifier,
  Map<String, String>? storage,
  Future<String> Function(String dateKey)? diaryContentReader,
  Future<List<Map<String, Object?>>> Function(int limit)? taskRecordsReader,
  AppInvocationService? Function()? appInvocationProvider,
  int maxResponseBytes = 2 * 1024 * 1024,
  Duration requestTimeout = const Duration(seconds: 2),
}) {
  final api = TaskApiHost(
    permissions: TaskPermissions(capabilities: capabilities, httpHosts: hosts),
    urlPolicy: UrlPolicy(allowedHosts: hosts),
    client: client ?? MockClient((_) async => http.Response('{}', 200)),
    resolver:
        resolver ??
        ((host) async => <InternetAddress>[InternetAddress('93.184.216.34')]),
    notifier: notifier,
    storage: storage,
    diaryContentReader: diaryContentReader,
    taskRecordsReader: taskRecordsReader,
    appInvocationProvider: appInvocationProvider,
    maxResponseBytes: maxResponseBytes,
    requestTimeout: requestTimeout,
  );
  addTearDown(api.dispose);
  return api;
}

Future<Object?> invoke(
  TaskApiHost api,
  String op, [
  Map<String, Object?> args = const <String, Object?>{},
]) {
  return api.dispatch(<String, Object?>{'op': op, 'args': args});
}

/// 不启真进程、不扫磁盘的应用调用服务；[argv] 记录每次传给进程的独立参数。
AppInvocationService fakeInvocation({
  List<String>? argv,
  void Function()? onInvoke,
  ExecutableResolver? resolver,
  Future<AppInstallStatus> Function(ManagedApp app)? probe,
}) {
  return AppInvocationService(
    AppManagerService(Directory.systemTemp),
    catalogProvider: () => testCatalog(),
    invoker:
        (
          executable,
          arguments, {
          timeout = const Duration(seconds: 120),
          workingDirectory,
        }) async {
          onInvoke?.call();
          argv?.addAll(arguments);
          return ProcessResult(0, 0, 'ok', '');
        },
    resolver: resolver ?? ((app, {configuredPath}) async => '/fake/${app.id}'),
    probe:
        probe ??
        ((app) async => const AppInstallStatus(
          installed: true,
          location: '/fake/location',
        )),
  );
}

void main() {
  group('app.http.get', () {
    test('返回状态、响应头和文本 body', () async {
      final client = MockClient(
        (_) async => http.Response(
          '{"stock":3}',
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      final api = buildApi(client: client);
      final result = await invoke(api, 'http.get', <String, Object?>{
        'url': 'https://example.com/api/stock',
      });
      final map = result as Map<String, Object?>;
      expect(map['status'], 200);
      expect(map['body'], '{"stock":3}');
      final headers = map['headers'] as Map<String, String>;
      expect(headers['content-type'], 'application/json');
    });

    test('未授权 http 能力时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.storage},
      );
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/api',
        }),
        throwsTaskApi('permission_denied'),
      );
    });

    test('主机不在白名单时拒绝', () async {
      final api = buildApi();
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://evil.test/api',
        }),
        throwsTaskApi('url_denied'),
      );
    });

    test('解析到私网地址时拒绝', () async {
      final api = buildApi(
        resolver: (host) async => <InternetAddress>[
          InternetAddress('10.0.0.5'),
        ],
      );
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/api',
        }),
        throwsTaskApi('private_address'),
      );
    });

    test('字面量私网地址被 URL 策略拒绝', () async {
      final api = buildApi(hosts: <String>{'127.0.0.1'});
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'http://127.0.0.1/api',
        }),
        throwsTaskApi('url_denied'),
      );
    });

    test('响应超过上限时失败', () async {
      final client = MockClient(
        (_) async => http.Response(
          'x' * 200,
          200,
          headers: <String, String>{'content-type': 'text/plain'},
        ),
      );
      final api = buildApi(client: client, maxResponseBytes: 64);
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/big',
        }),
        throwsTaskApi('response_too_large'),
      );
    });

    test('只接受文本响应', () async {
      final client = MockClient(
        (_) async => http.Response(
          'binary',
          200,
          headers: <String, String>{'content-type': 'application/octet-stream'},
        ),
      );
      final api = buildApi(client: client);
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/file',
        }),
        throwsTaskApi('unsupported_content_type'),
      );
    });

    test('拒绝自动重定向，避免跳到未校验的主机', () async {
      final client = MockClient(
        (_) async => http.Response(
          '',
          302,
          headers: <String, String>{'location': 'http://127.0.0.1/'},
        ),
      );
      final api = buildApi(client: client);
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/api',
        }),
        throwsTaskApi('redirect_denied'),
      );
    });

    test('请求超时', () async {
      final client = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        return http.Response('{}', 200);
      });
      final api = buildApi(
        client: client,
        requestTimeout: const Duration(milliseconds: 5),
      );
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/slow',
        }),
        throwsTaskApi('timeout'),
      );
    });

    test('拒绝危险请求头与换行注入', () async {
      final api = buildApi();
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/api',
          'headers': <String, Object?>{'host': 'evil.test'},
        }),
        throwsTaskApi('invalid_argument'),
      );
      await expectLater(
        invoke(api, 'http.get', <String, Object?>{
          'url': 'https://example.com/api',
          'headers': <String, Object?>{'x-note': 'a\r\nb'},
        }),
        throwsTaskApi('invalid_argument'),
      );
    });
  });

  group('app.storage', () {
    test('set 后 get 能读到，缺省返回 null', () async {
      final api = buildApi();
      expect(await invoke(api, 'storage.get', {'key': 'last'}), isNull);
      expect(
        await invoke(api, 'storage.set', {'key': 'last', 'value': '3'}),
        isTrue,
      );
      expect(await invoke(api, 'storage.get', {'key': 'last'}), '3');
    });

    test('未授权 storage 能力时拒绝', () async {
      final api = buildApi(capabilities: <TaskCapability>{TaskCapability.http});
      await expectLater(
        invoke(api, 'storage.get', {'key': 'last'}),
        throwsTaskApi('permission_denied'),
      );
    });

    test('非法键被拒绝', () async {
      final api = buildApi();
      await expectLater(
        invoke(api, 'storage.get', {'key': 'bad key'}),
        throwsTaskApi('invalid_argument'),
      );
    });
  });

  group('app.notify', () {
    test('有权限且配置了通道时通知到宿主', () async {
      String? title;
      String? body;
      final api = buildApi(
        notifier: (value, detail) {
          title = value;
          body = detail;
        },
      );
      expect(
        await invoke(api, 'notify', {'title': '有货了', 'body': '库存 3'}),
        isTrue,
      );
      expect(title, '有货了');
      expect(body, '库存 3');
    });

    test('未授权 notify 能力时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.storage},
      );
      await expectLater(
        invoke(api, 'notify', {'title': 'a', 'body': 'b'}),
        throwsTaskApi('permission_denied'),
      );
    });

    test('没有通知通道时给出明确错误', () async {
      final api = buildApi();
      await expectLater(
        invoke(api, 'notify', {'title': 'a', 'body': 'b'}),
        throwsTaskApi('notify_unavailable'),
      );
    });
  });

  group('app.diary.read', () {
    test('未授权 diary 能力时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.http},
        diaryContentReader: (_) async => '内容',
      );
      await expectLater(
        invoke(api, 'diary.read', <String, Object?>{
          'from': '2026-01-01',
          'to': '2026-01-02',
        }),
        throwsTaskApi('permission_denied'),
      );
    });

    test('没有注入数据源时给出明确错误', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
      );
      await expectLater(
        invoke(api, 'diary.read', <String, Object?>{
          'from': '2026-01-01',
          'to': '2026-01-02',
        }),
        throwsTaskApi('capability_unavailable'),
      );
    });

    test('逐天读取并跳过无内容的天', () async {
      final requested = <String>[];
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
        diaryContentReader: (dateKey) async {
          requested.add(dateKey);
          return dateKey == '2026-01-02' ? '碎片正文' : '';
        },
      );
      final result = await invoke(api, 'diary.read', <String, Object?>{
        'from': '2026-01-01',
        'to': '2026-01-03',
      });
      final map = result as Map<String, Object?>;
      expect(map['days'], <Map<String, Object?>>[
        <String, Object?>{'date': '2026-01-02', 'content': '碎片正文'},
      ]);
      expect(map['truncated'], isFalse);
      expect(requested, <String>['2026-01-01', '2026-01-02', '2026-01-03']);
    });

    test('非法日期与倒序区间拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
        diaryContentReader: (_) async => 'x',
      );
      await expectLater(
        invoke(api, 'diary.read', {'from': '2026-13-01', 'to': '2026-01-02'}),
        throwsTaskApi('invalid_argument'),
      );
      await expectLater(
        invoke(api, 'diary.read', {'from': '2026-01-05', 'to': '2026-01-02'}),
        throwsTaskApi('invalid_argument'),
      );
    });

    test('超过 92 天跨度时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
        diaryContentReader: (_) async => 'x',
      );
      await expectLater(
        invoke(api, 'diary.read', {'from': '2026-01-01', 'to': '2026-04-04'}),
        throwsTaskApi('range_too_large'),
      );
    });

    test('单日超长时截断并标记', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
        diaryContentReader: (dateKey) async =>
            dateKey == '2026-01-01' ? 'a' * 20001 : 'b',
      );
      final result = await invoke(api, 'diary.read', <String, Object?>{
        'from': '2026-01-01',
        'to': '2026-01-01',
      });
      final map = result as Map<String, Object?>;
      expect(map['truncated'], isTrue);
      final days = map['days'] as List;
      final first = days.first as Map<String, Object?>;
      expect((first['content'] as String).length, 20000);
    });

    test('数据源抛错时转成稳定错误', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.diary},
        diaryContentReader: (_) async => throw StateError('disk gone'),
      );
      await expectLater(
        invoke(api, 'diary.read', {'from': '2026-01-01', 'to': '2026-01-01'}),
        throwsTaskApi('diary_read_failed'),
      );
    });
  });

  group('app.tasks.list', () {
    test('未授权 tasks 能力时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.storage},
        taskRecordsReader: (_) async => <Map<String, Object?>>[],
      );
      await expectLater(
        invoke(api, 'tasks.list'),
        throwsTaskApi('permission_denied'),
      );
    });

    test('默认取 50 条并透传 limit', () async {
      final limits = <int>[];
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.tasks},
        taskRecordsReader: (limit) async {
          limits.add(limit);
          return <Map<String, Object?>>[
            <String, Object?>{'id': 'r1', 'label': '检测库存'},
          ];
        },
      );
      final result = await invoke(api, 'tasks.list');
      expect(result, <Map<String, Object?>>[
        <String, Object?>{'id': 'r1', 'label': '检测库存'},
      ]);
      await invoke(api, 'tasks.list', <String, Object?>{'limit': 10});
      expect(limits, <int>[50, 10]);
    });

    test('limit 非法时拒绝', () async {
      final api = buildApi(
        capabilities: <TaskCapability>{TaskCapability.tasks},
        taskRecordsReader: (_) async => <Map<String, Object?>>[],
      );
      await expectLater(
        invoke(api, 'tasks.list', <String, Object?>{'limit': 0}),
        throwsTaskApi('invalid_argument'),
      );
      await expectLater(
        invoke(api, 'tasks.list', <String, Object?>{'limit': 201}),
        throwsTaskApi('invalid_argument'),
      );
      await expectLater(
        invoke(api, 'tasks.list', <String, Object?>{'limit': 'x'}),
        throwsTaskApi('invalid_argument'),
      );
    });
  });

  test('未知能力返回 unknown_op', () async {
    final api = buildApi();
    await expectLater(invoke(api, 'fs.read'), throwsTaskApi('unknown_op'));
  });

  test('payload 不是对象时返回 invalid_argument', () async {
    final api = buildApi();
    await expectLater(api.dispatch('nope'), throwsTaskApi('invalid_argument'));
  });

  group('app.invoke / app.status', () {
    const appsOnly = <TaskCapability>{TaskCapability.apps};

    test('未授权 apps 时两类调用都拒绝', () async {
      final api = buildApi(appInvocationProvider: () => fakeInvocation());
      const args = <String, Object?>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, Object?>{'peerId': '12345678'},
      };
      await expectLater(
        invoke(api, 'app.invoke', args),
        throwsTaskApi('permission_denied'),
      );
      await expectLater(
        invoke(api, 'app.status', <String, Object?>{'app': 'rustdesk'}),
        throwsTaskApi('permission_denied'),
      );
    });

    test('授权后 app.invoke 走受控链路，argv 与 spec 一致', () async {
      final argv = <String>[];
      final api = buildApi(
        capabilities: appsOnly,
        appInvocationProvider: () => fakeInvocation(argv: argv),
      );
      final result = await invoke(api, 'app.invoke', <String, Object?>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, Object?>{'peerId': '12345678'},
      });

      final decoded = result as Map;
      expect(decoded['ok'], isTrue);
      expect(decoded['reason'], 'launched');
      expect(decoded['app'], 'rustdesk');
      expect(decoded['action'], 'rustdesk.connect');
      expect(argv, <String>['--connect', '12345678']);
    });

    test('未安装返回规范失败，不抛异常也不启动进程', () async {
      var starts = 0;
      final api = buildApi(
        capabilities: appsOnly,
        appInvocationProvider: () => fakeInvocation(
          onInvoke: () => starts++,
          resolver: (app, {configuredPath}) async => null,
          probe: (app) async => const AppInstallStatus(installed: false),
        ),
      );

      final decoded = await invoke(api, 'app.invoke', <String, Object?>{
        'app': 'rustdesk',
        'action': 'rustdesk.connect',
        'args': <String, Object?>{'peerId': '12345678'},
      }) as Map;
      expect(decoded['ok'], isFalse);
      expect(decoded['reason'], 'notInstalled');
      expect(decoded['message'], contains('未安装'));
      expect(starts, 0);
    });

    test('未知应用、跨应用动作与 schema 外参数都拒绝', () async {
      final api = buildApi(
        capabilities: appsOnly,
        appInvocationProvider: () => fakeInvocation(),
      );
      await expectLater(
        invoke(api, 'app.invoke', <String, Object?>{
          'app': 'ghost',
          'action': 'rustdesk.connect',
        }),
        throwsTaskApi('unknown_app'),
      );
      await expectLater(
        invoke(api, 'app.invoke', <String, Object?>{
          'app': 'rustdesk',
          'action': 'workbuddy.run',
        }),
        throwsTaskApi('unknown_action'),
      );
      await expectLater(
        invoke(api, 'app.invoke', <String, Object?>{
          'app': 'rustdesk',
          'action': 'rustdesk.connect',
          'args': <String, Object?>{
            'peerId': '12345678',
            'path': r'C:\Windows',
          },
        }),
        throwsTaskApi('invalid_argument'),
      );
    });

    test('app.status 只返回 catalog 内应用的安装状态', () async {
      final api = buildApi(
        capabilities: appsOnly,
        appInvocationProvider: () => fakeInvocation(),
      );
      final decoded = await invoke(api, 'app.status', <String, Object?>{
        'app': 'workbuddy',
      }) as Map;
      expect(decoded['app'], 'workbuddy');
      expect(decoded['installed'], isTrue);
      expect(decoded['unsupported'], isFalse);
      expect(decoded['location'], '/fake/location');

      await expectLater(
        invoke(api, 'app.status', <String, Object?>{'app': 'ghost'}),
        throwsTaskApi('unknown_app'),
      );
    });

    test('没有注入调用服务时明确报不可用', () async {
      final api = buildApi(capabilities: appsOnly);
      await expectLater(
        invoke(api, 'app.invoke', <String, Object?>{
          'app': 'rustdesk',
          'action': 'rustdesk.connect',
        }),
        throwsTaskApi('capability_unavailable'),
      );
    });
  });
}
