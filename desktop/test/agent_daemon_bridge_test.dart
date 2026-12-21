import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/agent_task_record.dart';
import 'package:dobuilder_app_kit/services/agent/agent_daemon_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// 最小控制面服务端：只实现 UI 控制台用到的那几条命令。
///
/// 用它替代真实 daemon，就能在没有 daemon 的机器上验证 bridge 的探测、
/// 快照解析与事件订阅；协议本身另有 agent 包的测试覆盖。
class _FakeControlServer {
  _FakeControlServer(this.socketPath);

  final String socketPath;
  ServerSocket? _server;
  final Set<Socket> _subscribers = <Socket>{};

  Future<void> start() async {
    _server = await ServerSocket.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    _server!.listen(_onClient);
  }

  Future<void> stop() async {
    for (final socket in _subscribers) {
      socket.destroy();
    }
    _subscribers.clear();
    await _server?.close();
    _server = null;
  }

  /// 给所有订阅者推一帧。
  void push(Map<String, Object?> frame) {
    for (final socket in _subscribers) {
      socket.writeln(jsonEncode(frame));
    }
  }

  void _onClient(Socket client) {
    const LineSplitter()
        .bind(utf8.decoder.bind(client))
        .listen(
          (line) {
            final trimmed = line.trim();
            if (trimmed.isEmpty) {
              return;
            }
            final decoded = jsonDecode(trimmed);
            final request = decoded is Map
                ? Map<String, dynamic>.from(decoded)
                : <String, dynamic>{};
            final response = _respond(request, client);
            if (response != null) {
              client.writeln(jsonEncode(response));
            }
          },
          onError: (Object _) {},
          cancelOnError: true,
        );
  }

  Map<String, dynamic>? _respond(Map<String, dynamic> request, Socket client) {
    Map<String, dynamic> ok(Object? data) => <String, dynamic>{
      'ok': true,
      'version': '1',
      'data': data,
    };
    switch (request['cmd']) {
      case 'ping':
        return ok(<String, Object?>{'pong': true});
      case 'status':
        return ok(<String, Object?>{
          'connected': true,
          'terminalId': 'term_1',
          'serverUrl': 'https://worker.example',
          'displayName': '小助手',
          'capabilities': <String>['runtime.run', 'tasks.list'],
        });
      case 'tasks':
        return ok(<String, Object?>{
          'counts': <String, int>{'all': 1, 'running': 1},
          'tasks': <Object?>[
            <String, Object?>{
              'id': 'task_1',
              'sourceId': 'runtime.run',
              'label': 'runtime.run',
              'status': '运行中',
              'detail': 'run_9',
              'startedAt': '2026-12-11T12:00:00.000Z',
              'finishedAt': null,
            },
          ],
        });
      case 'logs.tail':
        return ok(<String, Object?>{
          'lines': <String>['20:00 [INFO] a', '20:01 [WARN] b'],
        });
      case 'settings.get':
        return ok(<String, Object?>{'displayName': '小助手', 'logLevel': 'info'});
      case 'events.subscribe':
        _subscribers.add(client);
        return ok(<String, Object?>{'subscribed': true});
      default:
        return <String, dynamic>{
          'ok': false,
          'version': '1',
          'error': '未知命令：${request['cmd']}',
        };
    }
  }
}

void main() {
  group('AgentTaskRecord.fromControlPlane', () {
    test('动作 id 优先取 sourceId，状态按中文标签映射', () {
      final record = AgentTaskRecord.fromControlPlane(<String, dynamic>{
        'id': 't1',
        'sourceId': 'runtime.run',
        'label': 'runtime.run',
        'status': '运行中',
        'detail': 'run_1',
        'startedAt': '2026-12-11T10:00:00.000Z',
        'finishedAt': null,
      });
      expect(record.taskId, 't1');
      expect(record.actionId, 'runtime.run');
      expect(record.status, AgentTaskStatus.running);
      expect(record.note, 'run_1');
      expect(record.retryable, isFalse, reason: '控制台只读，不提供重试');
      expect(record.isTerminal, isFalse);
      expect(record.updatedAt.toUtc(), DateTime.utc(2026, 12, 11, 10));
    });

    test('终态用 finishedAt 做时间戳，未知标签落到排队中', () {
      final record = AgentTaskRecord.fromControlPlane(<String, dynamic>{
        'id': 't2',
        'label': '远程任务',
        'status': '估算中',
        'startedAt': '2026-12-11T10:00:00.000Z',
        'finishedAt': '2026-12-11T11:30:00.000Z',
      });
      expect(record.status, AgentTaskStatus.queued);
      expect(record.actionId, isEmpty, reason: '「远程任务」是兜底标签，不算动作 id');
      expect(record.updatedAt.toUtc(), DateTime.utc(2026, 12, 11, 11, 30));
    });

    test('成功/失败/超时/已取消都能识别', () {
      AgentTaskStatus statusOf(String label) =>
          AgentTaskRecord.fromControlPlane(<String, dynamic>{
            'id': 't',
            'status': label,
          }).status;
      expect(statusOf('成功'), AgentTaskStatus.success);
      expect(statusOf('失败'), AgentTaskStatus.failed);
      expect(statusOf('超时'), AgentTaskStatus.timeout);
      expect(statusOf('已取消'), AgentTaskStatus.canceled);
      expect(statusOf('已完成'), AgentTaskStatus.success);
    });
  });

  test('Windows 上不做控制面探测（Unix socket 不可用）', () async {
    if (!Platform.isWindows) {
      return;
    }
    expect(await AgentDaemonBridge.detect(), isNull);
  });

  test('探测到 daemon 后能读状态、任务、日志并订阅事件（非 Windows）', () async {
    if (Platform.isWindows) {
      return;
    }
    final temp = await Directory.systemTemp.createTemp('daemon-bridge-');
    final socketPath = '${temp.path}/worker.sock';
    final fake = _FakeControlServer(socketPath);
    AgentDaemonSubscription? subscription;
    try {
      await fake.start();
      final bridge = await AgentDaemonBridge.detect(
        environment: <String, String>{
          'DOBUILDER_AGENT_CONTROL_SOCKET': socketPath,
        },
      );
      expect(bridge, isNotNull);
      expect(bridge!.socketPath, socketPath);

      final status = await bridge.status();
      expect(status['connected'], isTrue);
      expect(status['terminalId'], 'term_1');
      expect(status['capabilities'], contains('runtime.run'));

      final tasks = await bridge.tasks(limit: 5);
      expect(tasks, hasLength(1));
      expect(tasks.single.actionId, 'runtime.run');
      expect(tasks.single.status, AgentTaskStatus.running);

      expect(await bridge.logLines(limit: 2), hasLength(2));
      expect((await bridge.settings())['displayName'], '小助手');

      subscription = await bridge.subscribe();
      final nextFrame = subscription.events.first;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      fake.push(<String, Object?>{
        'event': 'task',
        'data': <String, Object?>{
          'task': <String, Object?>{'id': 'task_1'},
        },
      });
      final frame = await nextFrame.timeout(const Duration(seconds: 3));
      expect(frame['event'], 'task');
    } finally {
      await subscription?.close();
      await fake.stop();
      await temp.delete(recursive: true);
    }
  });

  test('没有 daemon 时探测返回 null（不阻塞启动）', () async {
    if (Platform.isWindows) {
      return;
    }
    final temp = await Directory.systemTemp.createTemp('daemon-bridge-empty-');
    try {
      final bridge = await AgentDaemonBridge.detect(
        environment: <String, String>{
          'DOBUILDER_AGENT_CONTROL_SOCKET': '${temp.path}/missing.sock',
        },
      );
      expect(bridge, isNull);
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
