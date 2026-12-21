import 'package:dobuilder_runtime_core/dobuilder_runtime_core.dart';
import 'package:test/test.dart';

/// 迁移护栏：帧形状与迁移前逐字段一致。
///
/// 这些断言在 `runtime_core` 抽出来之前就成立（原 `agent/test/protocol_test.dart`
/// 覆盖同样的结构）。保持它们原样，迁移才算「只搬实现、不改协议」。
void main() {
  const endpoint = RuntimeEndpointInfo(
    version: '0.1.0+abc1234.20261218',
    artifact: 'satellite',
    platform: 'linux',
  );

  test('auth 帧字段与迁移前完全一致', () {
    final frame = buildAuthFrame(
      terminalId: 'term_1',
      token: 'tok_1',
      room: 'lobby',
      displayName: '',
      endpoint: endpoint,
      capabilities: const <String>['tasks.list'],
      hostname: 'debian-box',
      ips: const <String>['192.168.1.8'],
    );

    expect(frame, <String, dynamic>{
      'type': 'auth',
      'terminalId': 'term_1',
      'token': 'tok_1',
      'room': 'lobby',
      'displayName': '',
      'avatar': '',
      'role': 'agent',
      'roles': <String>['agent'],
      'purpose': 'executor',
      'device': <String, dynamic>{
        'name': '',
        'platform': 'linux',
        'artifact': 'satellite',
        'version': '0.1.0+abc1234.20261218',
        'hostname': 'debian-box',
        'ips': <String>['192.168.1.8'],
        'capabilities': <String>['tasks.list'],
        'capabilitySpecs': <Map<String, dynamic>>[],
        'writeCapabilities': <String>[],
        'rustdeskId': '',
      },
    });
  });

  test('主终端身份只换 artifact 与 version，不新增字段', () {
    final frame = buildAuthFrame(
      terminalId: 'term_p',
      token: 'tok_p',
      room: 'lobby',
      displayName: '我的电脑',
      endpoint: const RuntimeEndpointInfo(
        version: '1.4.2',
        artifact: 'primary',
        platform: 'windows',
      ),
    );
    final device = frame['device'] as Map<String, dynamic>;
    expect(device['artifact'], 'primary');
    expect(device['version'], '1.4.2');
    expect(device['platform'], 'windows');
    expect(frame.keys, containsAll(<String>['type', 'role', 'purpose']));
  });

  test('relay 用途随 endpoint 下发', () {
    final frame = buildAuthFrame(
      terminalId: 'term_r',
      token: 'tok_r',
      room: 'lobby',
      displayName: '',
      endpoint: endpoint.copyWith(purpose: 'relay'),
    );
    expect(frame['purpose'], 'relay');
    expect(frame['roles'], <String>['agent']);
  });

  test('任务状态帧与查询帧类型不变', () {
    expect(
      buildTaskStatusFrame(taskId: 't1', status: 'running')['type'],
      'bot_task_status',
    );
    expect(dataQueryFrameType('diary'), 'diary.query');
    expect(dataQueryResultFrameType('diary'), 'diary.query.result');
    expect(dataQueryDomainFromFrameType('diary.query.result'), 'diary');
    expect(isDataQueryDomain('diary'), isTrue);
  });

  test('配对码与地址规范化口径不变', () {
    expect(normalizePairingCode('１２３４５６'), '123456');
    expect(normalizePairingCode('12345'), '');
    expect(
      agentWsUrl(serverUrl: 'https://example.com', room: 'lobby'),
      'wss://example.com/ws?room=lobby',
    );
  });
}
