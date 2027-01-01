import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
import 'package:lgroup_app_kit/services/hub/hub_client_cache.dart';
import 'package:lgroup_app_kit/services/hub/hub_process_launcher.dart';
import 'package:path/path.dart' as p;
import 'package:lgroup_hub_core/hub_core.dart';

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 8),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<HttpServer> _startFakeModel(String reply) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    await utf8.decoder.bind(request).join();
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.json;
    response.write(
      jsonEncode(<String, dynamic>{
        'id': 'chatcmpl_hub',
        'object': 'chat.completion',
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'message': <String, dynamic>{'role': 'assistant', 'content': reply},
            'finish_reason': 'stop',
          },
        ],
      }),
    );
    await response.close();
  });
  return server;
}

class _FakeLauncher extends HubProcessLauncher {
  _FakeLauncher(this.result);

  final HubLaunchResult result;

  @override
  Future<HubLaunchResult> ensureRunning(Directory dataDirectory) async {
    return result;
  }
}

class _FakePairingMeeting {
  late HttpServer server;
  final Map<String, Map<String, dynamic>> codes =
      <String, Map<String, dynamic>>{};
  final List<Map<String, dynamic>> createRequests = <Map<String, dynamic>>[];
  int _seq = 0;
  int claimCount = 0;
  bool failCreate = false;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() async {
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      final raw = await utf8.decoder.bind(request).join();
      final body = raw.trim().isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (path == '/api/hub/pair/join' && request.method == 'POST') {
        final entry = codes['${body['code'] ?? ''}'];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
          return;
        }
        entry['peer'] = <String, dynamic>{
          'peerId': body['deviceId'],
          'publicKey': body['deviceKey'],
          'keyId': body['keyId'] ?? '',
          'name': body['name'] ?? '',
          'platform': body['platform'] ?? '',
          'kind': body['kind'] ?? '',
        };
        entry['status'] = 'joined';
        entry['joined'] = true;
        _json(request, 200, <String, dynamic>{
          'hubId': entry['hubId'],
          'hubKey': entry['hubKey'],
        });
        return;
      }
      if (request.headers.value('authorization') != 'Bearer hub-token') {
        _json(request, 401, <String, dynamic>{'code': 'unauthorized'});
        return;
      }
      if (path == '/api/hub/pair/create' && request.method == 'POST') {
        createRequests.add(body);
        if (failCreate) {
          _json(request, 503, <String, dynamic>{
            'code': 'unavailable',
            'message': 'pairing service down',
          });
          return;
        }
        final code = 'CCODE${++_seq}';
        final expiresAt = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 10))
            .toIso8601String();
        codes[code] = <String, dynamic>{
          'hubId': body['hubId'],
          'hubKey': body['hubKey'],
          'expiresAt': expiresAt,
          'status': 'pending',
          'joined': false,
        };
        _json(request, 200, <String, dynamic>{
          'code': code,
          'expiresAt': expiresAt,
          'hubId': body['hubId'],
        });
        return;
      }
      if (path == '/api/hub/pair/status' && request.method == 'GET') {
        final entry = codes[request.uri.queryParameters['code'] ?? ''];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
          return;
        }
        _json(request, 200, <String, dynamic>{
          'status': entry['status'],
          'joined': entry['joined'] == true,
          'expiresAt': entry['expiresAt'],
        });
        return;
      }
      if (path == '/api/hub/pair/claim' && request.method == 'POST') {
        claimCount++;
        final entry = codes['${body['code'] ?? ''}'];
        if (entry == null) {
          _json(request, 404, <String, dynamic>{'code': 'not_found'});
          return;
        }
        if (entry['status'] != 'joined') {
          _json(request, 200, <String, dynamic>{'status': 'pending'});
          return;
        }
        final peer = Map<String, dynamic>.from(entry['peer'] as Map);
        entry['status'] = 'consumed';
        entry['joined'] = true;
        entry.remove('peer');
        _json(request, 200, <String, dynamic>{
          'status': 'approved',
          'peer': peer,
        });
        return;
      }
      _json(request, 404, <String, dynamic>{'code': 'not_found'});
    } finally {
      await request.response.close();
    }
  }

  void _json(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(body));
  }
}

Future<void> _postPairJoin(String baseUrl, Map<String, dynamic> body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(
      Uri.parse('$baseUrl/api/hub/pair/join'),
    );
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    expect(response.statusCode, 200);
    await response.drain<void>();
  } finally {
    client.close(force: true);
  }
}

void main() {
  test('HubChatController：回环连接、历史、本机助手回复、主题与撤回', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_controller_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final model = await _startFakeModel('你好，我是主终端助手。');
    addTearDown(() => model.close(force: true));

    final config = AppConfig(rootDirectory: temp);
    await File(p.join(temp.path, AppConfig.configFileName)).writeAsString(
      jsonEncode(<String, dynamic>{
        'llm': <String, dynamic>{
          'agents': <String, dynamic>{
            'chat': <String, dynamic>{
              'providerId': 'fake',
              'baseUrl': 'http://127.0.0.1:${model.port}/v1',
              'apiKey': 'sk-hub-test',
              'model': 'fake-model',
            },
          },
        },
      }),
    );

    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);

    final controller = HubChatController(
      dataDirectory: temp,
      config: config,
      displayName: '桌面',
    );
    addTearDown(controller.dispose);

    expect(controller.isDaemonBacked, isTrue);
    expect(controller.hasCredentials, isTrue);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(() => controller.bots.isNotEmpty, reason: '助手名册加载');
    await _waitUntil(() {
      final chat = daemon.status()['chat'];
      if (chat is! Map) {
        return false;
      }
      final llm = chat['llm'];
      return llm is Map && llm['configured'] == true;
    }, reason: '模型配置推送到 Hub');
    expect(controller.credentials.terminalId, 'term_primary');
    expect(controller.self?.id, 'term_primary');
    final diagnostics = controller.diagnosticSnapshot();
    expect(diagnostics['alive'], isTrue);
    expect(diagnostics['hubId'], daemon.identity!.hubId);
    expect(diagnostics['pid'], isNotNull);
    expect(diagnostics['dbPath'], paths.databaseFile.path);
    expect(diagnostics['peers'], isA<List<Object?>>());
    expect(diagnostics['tasks'], isA<Map<String, Object?>>());
    expect(controller.bots.single.id, 'bot_assistant');
    expect(controller.localBots.single.name, '助手');

    // 发送 @助手：Hub 侧编排模型并广播回复，客户端只收发消息。
    final sentId = controller.sendText('@助手 你好');
    expect(sentId, isNotNull);
    await _waitUntil(
      () => controller.groupMessages.length >= 2,
      reason: '助手回复消息',
    );
    final sent = controller.groupMessages.firstWhere((m) => m.id == sentId);
    expect(sent.sendState, ChatMessageSendState.sent);
    expect(sent.seq, 1);
    final reply = controller.groupMessages.last;
    expect(reply.from.isBot, isTrue);
    expect(reply.from.id, 'bot_assistant');
    expect(reply.text, '你好，我是主终端助手。');
    expect(controller.latestSeq, 2);

    // 历史来自 Hub 本地库：重连后仍能拉到同一批消息。
    await controller.disconnect();
    expect(controller.isConnected, isFalse);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: '重连 SSE');
    await _waitUntil(
      () => controller.groupMessages.length == 2,
      reason: '重连加载历史',
    );
    expect(controller.groupMessages.first.id, sentId);

    // 主题：创建后自动选中并加载时间线，消息落该主题。
    controller.createTopic(name: '主题一', participants: const <String>['term_a']);
    await _waitUntil(() => controller.activeGroup != null, reason: '创建并选中主题');
    final topic = controller.activeGroup!;
    expect(topic.name, '主题一');
    final topicMsgId = controller.sendText('主题消息');
    expect(topicMsgId, isNotNull);
    await _waitUntil(
      () => controller.topicMessages.length == 1,
      reason: '主题消息落库',
    );
    expect(controller.topicMessages.single.topicId, topic.id);
    expect(controller.groupMessages.single.text, '主题消息');
    controller.renameTopic(topic.id, '主题一改名', byUser: true);
    await _waitUntil(
      () => controller.activeGroup?.name == '主题一改名',
      reason: '主题改名',
    );
    controller.selectGroup(null);
    expect(controller.activeGroup, isNull);
    expect(controller.groupMessages.length, 2);

    // 撤回自己的消息：Hub 落墓碑并经事件广播。
    controller.recallMessage(sentId!);
    await _waitUntil(
      () => controller.groupMessages.first.recalled,
      reason: '撤回消息广播',
    );
    controller.archiveTopic(topic.id);
    await _waitUntil(
      () => controller.allTopics.first.archivedAt != null,
      reason: '归档主题',
    );
    expect(controller.topics, isEmpty);

    await controller.disconnect();
  });

  test('HubChatController：设备名册投影为远程 bot 名册', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_roster_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    daemon.deviceStore!.upsertDevice(
      botId: 'bot_dev_1',
      terminalId: 'dev_1',
      name: '书房分身',
      platform: 'linux',
      kind: 'satellite',
      capabilities: const <String>['diary.list', 'reminder.create'],
      writeCapabilities: const <String>['reminder.create'],
      approvalMode: 'auto',
      slotId: 'slot_1',
    );

    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      displayName: '桌面',
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(
      () => controller.bots.any((bot) => bot.id == 'bot_dev_1'),
      reason: '远程设备 bot 投影',
    );
    final remote = controller.bots.firstWhere((bot) => bot.id == 'bot_dev_1');
    expect(remote.isRemote, isTrue);
    expect(remote.ownerTerminalId, 'dev_1');
    expect(remote.name, '书房分身');
    expect(remote.capabilities, contains('diary.list'));
    expect(remote.writeCapabilities, contains('reminder.create'));
    expect(remote.approvalMode, 'auto');
    expect(remote.slotId, 'slot_1');
    expect(remote.online, isFalse);
    expect(controller.localBots.any((bot) => bot.id == 'bot_dev_1'), isFalse);
    await controller.disconnect();
  });

  test('HubChatController：配对终端列表 / 写入 / 撤销 / 删除', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_peers_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      displayName: '桌面',
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(
      () => controller.hubPublicKey.isNotEmpty,
      reason: '读取 Hub 公钥',
    );
    expect(controller.hubId, daemon.identity!.hubId);
    expect(controller.hubKeyId, daemon.identityKeys!.keyId);

    final paired = await controller.pairHubPeer(
      peerId: 'phone_ui',
      kind: 'mobile',
      publicKey: 'phone-pub',
      keyId: 'k_phone',
      name: '手机',
      platform: 'harmonyos',
      profile: const <String, dynamic>{'version': '0.2.0'},
    );
    expect(paired, isNotNull);
    expect(paired!['peerId'], 'phone_ui');
    final peers = await controller.listHubPeers();
    expect(peers, hasLength(1));
    expect(peers.single['name'], '手机');

    // 控制器状态：配对后自动刷新缓存列表，并合并在线状态 / 传输字段。
    expect(controller.hubPeersLoaded, isTrue);
    expect(controller.hubPeers, hasLength(1));
    expect(controller.hubPeers.single['peerId'], 'phone_ui');
    expect(controller.hubPeers.single['online'], isFalse);
    expect(controller.hubPeers.single['transports'], isEmpty);
    expect(controller.hubPeersError, isNull);
    expect(controller.hubPeerActionError, isNull);

    // 非法参数不调用 daemon，并把错误暴露给 UI。
    expect(
      await controller.pairHubPeer(peerId: '', kind: 'ui', publicKey: 'x'),
      isNull,
    );
    expect(controller.hubPeerActionError, contains('peerId'));

    await controller.refreshHubPeers(includeRevoked: true);
    expect(controller.hubPeers, hasLength(1));

    expect(await controller.revokeHubPeer('phone_ui'), isTrue);
    expect(await controller.listHubPeers(), isEmpty);
    expect(controller.hubPeerActionError, isNull);
    // 控制器保留 includeRevoked 刷新偏好，撤销记录仍可见。
    await controller.refreshHubPeers(includeRevoked: true);
    expect(controller.hubPeers, hasLength(1));
    expect(controller.hubPeers.single['revoked'], isTrue);
    expect(controller.hubPeers.single['online'], isFalse);

    expect(await controller.removeHubPeer('phone_ui'), isTrue);
    expect(await controller.listHubPeers(includeRevoked: true), isEmpty);
    expect(controller.hubPeers, isEmpty);
    expect(await controller.revokeHubPeer('missing'), isFalse);
    expect(controller.hubPeerActionError, isNotNull);
    controller.clearHubPeerActionError();
    expect(controller.hubPeerActionError, isNull);
    await controller.disconnect();
  });

  test('HubChatController：分身列表 / 创建 / 轮换 / 更新 / 撤销 / 恢复 / 移除', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_satellites_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      displayName: '桌面',
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(
      () => controller.hubPublicKey.isNotEmpty,
      reason: '读取 Hub 公钥',
    );

    final created = await controller.createHubSatellite(
      label: 'Mac mini',
      platform: 'macos',
      arch: 'arm64',
    );
    expect(created, isNotNull);
    expect(created!['joinCode'], isNotEmpty);
    final satellite = Map<String, dynamic>.from(created['satellite'] as Map);
    final id = satellite['id'] as String;
    expect(satellite['label'], 'Mac mini');
    expect(controller.hubSatellitesLoaded, isTrue);
    expect(controller.hubSatellites, hasLength(1));
    expect(controller.hubSatellites.single['id'], id);
    expect(controller.hubSatellites.single['state'], 'pending_install');
    expect(controller.hubSatellitesError, isNull);
    expect(controller.hubSatelliteActionError, isNull);

    final rotated = await controller.rotateHubSatelliteJoinCode(id);
    expect(rotated, isNotNull);
    expect(rotated!['joinCode'], isNotEmpty);
    expect(rotated['joinCode'], isNot(created['joinCode']));

    final updated = await controller.updateHubSatellite(
      id: id,
      label: '书房',
      approvalMode: 'auto',
      allowWriteAuto: true,
    );
    expect(updated, isNotNull);
    expect(updated!['label'], '书房');
    expect(updated['approvalMode'], 'auto');
    expect(updated['allowWriteAuto'], isTrue);

    // 未接入设备无法撤销/恢复；非法参数写入 ActionError。
    expect(await controller.revokeHubSatellite(id), isFalse);
    expect(controller.hubSatelliteActionError, isNotNull);
    controller.clearHubSatelliteActionError();
    expect(controller.hubSatelliteActionError, isNull);

    expect(await controller.removeHubSatellite(id), isTrue);
    expect(controller.hubSatellites, isEmpty);
    expect(await controller.removeHubSatellite('missing'), isFalse);
    expect(controller.hubSatelliteActionError, isNotNull);
    await controller.disconnect();
  });

  test('HubChatController：一次性配对码生成 / 轮询认领 / 取消 / 失败提示', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_paircode_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final meeting = _FakePairingMeeting();
    await meeting.start();
    addTearDown(meeting.close);
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(
      paths: paths,
      taskSweepInterval: null,
      pairingEndpoint: Uri.parse(meeting.baseUrl),
      pairingHeaders: <String, dynamic>{'authorization': 'Bearer hub-token'},
      pairingPollInterval: Duration.zero,
    );
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      displayName: '桌面',
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub SSE 就绪');
    await _waitUntil(
      () => controller.hubPublicKey.isNotEmpty,
      reason: '读取 Hub 公钥',
    );

    final generated = await controller.generateHubPairCode(hubName: '桌面 Hub');
    expect(generated, isNotNull);
    expect(generated!['code'], 'CCODE1');
    expect(controller.hubPairCode?['code'], 'CCODE1');
    expect(controller.hubPairBusy, isFalse);
    expect(controller.hubPairError, isNull);
    expect(meeting.createRequests.single['hubName'], '桌面 Hub');

    final pending = await controller.refreshHubPairStatus();
    expect(pending!['status'], 'pending');

    await _postPairJoin(meeting.baseUrl, <String, dynamic>{
      'code': 'CCODE1',
      'deviceId': 'pair_dev',
      'deviceKey': 'pair-dev-key',
      'keyId': 'k_pair',
      'name': '书房分身',
      'platform': 'linux',
      'kind': 'satellite',
    });
    final consumed = await controller.refreshHubPairStatus();
    expect(consumed!['status'], 'consumed');
    expect(consumed['peer'], isA<Map>());
    expect(meeting.claimCount, 1);
    final peer = daemon.peerStore!.find('pair_dev');
    expect(peer, isNotNull);
    expect(peer!.publicKey, 'pair-dev-key');
    await _waitUntil(
      () => controller.hubPeers.any((item) => item['peerId'] == 'pair_dev'),
      reason: '配对完成后刷新已配对列表',
    );

    final second = await controller.generateHubPairCode();
    expect(second!['code'], 'CCODE2');
    expect(await controller.cancelHubPairCode(), isTrue);
    expect(controller.hubPairCode, isNull);
    expect(controller.hubPairError, isNull);

    meeting.failCreate = true;
    expect(await controller.generateHubPairCode(), isNull);
    expect(controller.hubPairError, isNotNull);
    controller.clearHubPairError();
    expect(controller.hubPairError, isNull);
    await controller.disconnect();
  });

  test('Hub 附件上传/下载：经本地附件仓并在聊天流里生成文件消息', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_attach_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final source = File(p.join(temp.path, '报告.txt'));
    final bytes = utf8.encode('附件内容 hello hub');
    await source.writeAsBytes(bytes);
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub 已连接');

    final progress = <int>[];
    final uploaded = await controller.uploadFile(
      source.path,
      onProgress: (sent, total) => progress.add(sent),
    );
    expect(uploaded, isNotNull);
    expect(uploaded!.name, '报告.txt');
    expect(uploaded.size, bytes.length);
    expect(uploaded.url, startsWith('hub://attachment/'));
    expect(progress.last, bytes.length);
    expect(daemon.attachmentStore!.localCount, 1);
    final blobs = daemon.status()['blobs'] as Map<String, dynamic>;
    expect(blobs['localCount'], 1);

    // 文件消息已落 Hub 聊天流。
    expect(controller.groupMessages, hasLength(1));
    final message = controller.groupMessages.single;
    expect(message.kind, ChatMessageKind.file);
    expect(message.file?.id, uploaded.id);
    expect(message.file?.name, '报告.txt');

    // 下载回本机，字节一致。
    final target = File(p.join(temp.path, 'out', 'downloaded.txt'));
    await controller.downloadFile(uploaded, target.path);
    expect(await target.readAsBytes(), bytes);

    // 缺失附件下载给出明确错误。
    await expectLater(
      controller.downloadFile(
        const ChatFile(
          id: 'att_missing',
          name: 'x',
          size: 1,
          contentType: '',
          url: 'hub://attachment/att_missing',
        ),
        target.path,
      ),
      throwsA(isA<ChatException>()),
    );
    await controller.disconnect();
  });

  test('Hub 附件跨端分块上传/下载：大文件多分块、可取消、字节一致', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_chunk_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final bytes = List<int>.generate(300 * 1024, (i) => (i * 31 + 7) % 251);
    final source = File(p.join(temp.path, '大文件.bin'));
    await source.writeAsBytes(bytes);
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub 已连接');

    final progress = <int>[];
    final uploaded = await controller.uploadFile(
      source.path,
      transferId: 'large-upload',
      onProgress: (sent, total) => progress.add(sent),
    );
    expect(uploaded, isNotNull);
    expect(uploaded!.size, bytes.length);
    expect(uploaded.url, startsWith('hub://attachment/'));
    expect(progress.first, 0);
    expect(progress.last, bytes.length);
    expect(progress.length, greaterThanOrEqualTo(2));
    expect(daemon.attachmentStore!.localCount, 1);

    final target = File(p.join(temp.path, 'out', 'large.bin'));
    await controller.downloadFile(uploaded, target.path, transferId: 'dl-1');
    expect(await target.readAsBytes(), bytes);
    expect(controller.cancelTransfer('not-active'), isFalse);

    // 取消上传：分块间中止并清理 Hub 侧临时上传，不落附件索引。
    final cancelSource = File(p.join(temp.path, '取消.bin'));
    await cancelSource.writeAsBytes(List<int>.filled(300 * 1024, 9));
    const transferId = 'cancel-upload';
    Object? cancelError;
    try {
      await controller.uploadFile(
        cancelSource.path,
        transferId: transferId,
        onProgress: (sent, total) {
          if (sent > 0 && sent < total) {
            expect(controller.cancelTransfer(transferId), isTrue);
          }
        },
      );
    } on Object catch (error) {
      cancelError = error;
    }
    expect(cancelError, isA<ChatException>());
    expect('$cancelError', contains('已取消'));
    await _waitUntil(
      () => daemon.attachmentStore!.localCount == 1,
      reason: '取消上传不新增附件',
    );
    await controller.disconnect();
  });

  test('HubChatController：设备名册列表、策略保存（保留其它字段）、失败提示与移除', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_devices_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(daemon.stop);
    daemon.deviceStore!.upsertDevice(
      botId: 'bot_dev_1',
      terminalId: 'dev_1',
      name: '书房分身',
      slotId: 'slot_1',
      platform: 'linux',
      kind: 'satellite',
      version: '0.3.0',
      capabilities: const <String>['diary.list', 'reminder.create'],
      writeCapabilities: const <String>['reminder.create'],
      approvalMode: 'confirm',
      allowWriteAuto: false,
      allowMediumAuto: true,
      runtimePolicy: <String, dynamic>{'maxConcurrent': 4},
      dialogDefaultEngine: 'true',
    );
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub 已连接');
    await _waitUntil(() => controller.hubDevices.isNotEmpty, reason: '加载设备名册');

    expect(controller.hubDevicesLoaded, isTrue);
    final entry = controller.hubDevices.single;
    expect(entry['name'], '书房分身');
    expect(entry['platform'], 'linux');
    expect(entry['version'], '0.3.0');
    expect(entry['online'], isFalse);
    expect(entry['transports'], isEmpty);
    expect(entry['approvalMode'], 'confirm');
    expect(entry['allowWriteAuto'], isFalse);
    expect(entry['allowMediumAuto'], isTrue);

    final updated = await controller.updateHubDevicePolicy(
      botId: 'bot_dev_1',
      approvalMode: 'auto',
      allowWriteAuto: true,
      allowMediumAuto: false,
    );
    expect(updated, isNotNull);
    expect(updated!['approvalMode'], 'auto');
    expect(updated['allowWriteAuto'], isTrue);
    expect(updated['allowMediumAuto'], isFalse);
    // 其它名册字段不被 upsert 覆盖丢失。
    final stored = daemon.deviceStore!.findByBotId('bot_dev_1')!;
    expect(stored.name, '书房分身');
    expect(stored.slotId, 'slot_1');
    expect(stored.platform, 'linux');
    expect(stored.version, '0.3.0');
    expect(stored.capabilities, <String>['diary.list', 'reminder.create']);
    expect(stored.writeCapabilities, <String>['reminder.create']);
    expect(stored.runtimePolicy['maxConcurrent'], 4);
    expect(stored.approvalMode, 'auto');
    expect(stored.allowWriteAuto, isTrue);
    expect(stored.allowMediumAuto, isFalse);
    expect(controller.hubDevices.single['approvalMode'], 'auto');

    // 不在名册里的设备保存失败并暴露错误。
    expect(
      await controller.updateHubDevicePolicy(
        botId: 'bot_missing',
        approvalMode: 'trust',
        allowWriteAuto: true,
        allowMediumAuto: true,
      ),
      isNull,
    );
    expect(controller.hubDeviceActionError, contains('bot_missing'));
    controller.clearHubDeviceActionError();
    expect(controller.hubDeviceActionError, isNull);

    expect(await controller.removeHubDevice('bot_dev_1'), isTrue);
    expect(controller.hubDevices, isEmpty);
    expect(daemon.deviceStore!.listDevices(), isEmpty);
    expect(await controller.removeHubDevice('bot_dev_1'), isFalse);
    expect(controller.hubDeviceActionError, isNotNull);
    await controller.disconnect();
  });

  test('Hub 未运行时给出明确错误状态', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_offline_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(
      () => controller.state == ChatConnectionState.error,
      reason: '连接失败进入错误态',
    );
    expect(controller.lastError, contains('主终端服务未运行'));
    expect(controller.sendText('hi'), isNull);
    final diagnostics = controller.diagnosticSnapshot();
    expect(diagnostics['alive'], isFalse);
    expect(diagnostics['peers'], isEmpty);
  });

  test('Hub 未安装时暴露 notInstalled 启动状态与安装引导', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_missing_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      launcher: _FakeLauncher(
        const HubLaunchResult(
          status: HubLaunchStatus.notInstalled,
          message: '主终端服务未运行：未找到 lgroup-hub 可执行文件。请先安装主终端服务。',
        ),
      ),
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(
      () => controller.state == ChatConnectionState.error,
      reason: '未安装进入错误态',
    );
    expect(controller.hubLaunchStatus, HubLaunchStatus.notInstalled);
    expect(controller.hubNeedsInstall, isTrue);
    expect(controller.lastError, contains('未找到 lgroup-hub'));
    expect(controller.diagnosticSnapshot()['launchStatus'], 'notInstalled');
  });

  test('Hub 不可达进入只读缓存，写操作禁用，恢复后刷新权威数据', () async {
    final temp = await Directory.systemTemp.createTemp(
      'hub_chat_cache_offline_',
    );
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final paths = HubPaths(temp.path);
    var daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    addTearDown(() async {
      await daemon.stop();
    });
    daemon.deviceStore!.upsertDevice(
      botId: 'bot_dev_1',
      terminalId: 'dev_1',
      name: '书房分身',
      platform: 'linux',
      kind: 'satellite',
      capabilities: const <String>['diary.list'],
      approvalMode: 'confirm',
    );
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: 'Hub 已连接');
    await _waitUntil(
      () => controller.bots.any((bot) => bot.id == 'bot_dev_1'),
      reason: '设备名册投影',
    );
    controller.createTopic(name: '缓存主题', participants: const <String>['dev_1']);
    await _waitUntil(() => controller.activeGroup != null, reason: '创建主题');
    final topicId = controller.activeGroup!.id;
    final sentId = controller.sendText('主终端在线时的消息');
    expect(sentId, isNotNull);
    await _waitUntil(
      () => controller.groupMessages.any((m) => m.id == sentId),
      reason: '消息落库',
    );

    final hubId = daemon.identity!.hubId;
    final store = HubClientCacheStore(temp);
    final snapshotFile = store.snapshotFile(hubId);
    await _waitUntil(() => snapshotFile.existsSync(), reason: '只读缓存落盘');
    await _waitUntil(() {
      try {
        return snapshotFile.readAsStringSync().contains('主终端在线时的消息');
      } on Object {
        return false;
      }
    }, reason: '缓存包含最新消息');

    // 停止主终端服务：客户端进入只读缓存态。
    await daemon.stop();
    await _waitUntil(
      () => !controller.isConnected && controller.isReadOnlyCache,
      reason: '进入只读缓存',
    );
    expect(controller.groupMessages.any((m) => m.id == sentId), isTrue);
    expect(controller.topics.any((t) => t.id == topicId), isTrue);
    expect(controller.bots.any((bot) => bot.id == 'bot_dev_1'), isTrue);
    expect(controller.devices.any((d) => d.botId == 'bot_dev_1'), isTrue);
    expect(controller.cacheUpdatedAt, isNotNull);
    expect(controller.cacheHubId, hubId);

    // 离线写操作全部禁用。
    expect(controller.sendText('离线不能发送'), isNull);
    expect(
      controller.dispatchBotTask(
        botId: 'bot_dev_1',
        actionId: 'diary.list',
        instruction: '离线派发',
      ),
      isNull,
    );
    String? topicError;
    controller.onTopicError = (message) => topicError = message;
    controller.createTopic(name: '离线不能创建');
    expect(topicError, contains('只读缓存'));
    expect(controller.topics.any((t) => t.name == '离线不能创建'), isFalse);
    var botError = false;
    controller.onBotError = (_) => botError = true;
    controller.respondBotConfirm(confirmId: 'cf_missing', approved: true);
    expect(controller.lastError, isNotNull);

    // 主终端恢复：重新连接后自动以权威数据刷新并解除只读缓存。
    daemon = HubDaemon(paths: paths, taskSweepInterval: null);
    await daemon.start(primaryTerminalId: 'term_primary');
    await controller.connect();
    await _waitUntil(() => controller.isConnected, reason: '重连 Hub');
    await _waitUntil(() => !controller.isReadOnlyCache, reason: '恢复正常写入态');
    expect(controller.cacheUpdatedAt, isNull);
    await _waitUntil(
      () => controller.groupMessages.any((m) => m.id == sentId),
      reason: '权威历史刷新',
    );
    expect(controller.topics.any((t) => t.id == topicId), isTrue);
    final recoveredId = controller.sendText('主终端恢复后的新消息');
    expect(recoveredId, isNotNull);
    await _waitUntil(
      () => controller.groupMessages.any((m) => m.id == recoveredId),
      reason: '恢复后可写',
    );
    await _waitUntil(() {
      try {
        return snapshotFile.readAsStringSync().contains('主终端恢复后的新消息');
      } on Object {
        return false;
      }
    }, reason: '恢复后缓存刷新');
    expect(botError, isFalse);
    await controller.disconnect();
  });

  test('Hub 不可达时只加载最近活跃 Hub 的缓存命名空间', () async {
    final temp = await Directory.systemTemp.createTemp('hub_chat_cache_iso_');
    addTearDown(() {
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });
    final store = HubClientCacheStore(temp);
    final now = DateTime.now().millisecondsSinceEpoch;
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_a',
        updatedAt: now - 1000,
        topics: <Map<String, dynamic>>[
          <String, dynamic>{'id': 'topic_a', 'name': 'A 的主题'},
        ],
        lobbyMessages: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'msg_a',
            'room': 'lobby',
            'from': <String, dynamic>{'id': 'term_a', 'name': '桌面'},
            'kind': 'text',
            'text': 'Hub A 缓存消息',
            'createdAt': now,
          },
        ],
      ),
    );
    await store.save(
      HubClientCacheSnapshot(
        hubId: 'hub_b',
        updatedAt: now,
        topics: <Map<String, dynamic>>[
          <String, dynamic>{'id': 'topic_b', 'name': 'B 的主题'},
        ],
        lobbyMessages: <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'msg_b',
            'room': 'lobby',
            'from': <String, dynamic>{'id': 'term_a', 'name': '桌面'},
            'kind': 'text',
            'text': 'Hub B 缓存消息',
            'createdAt': now,
          },
        ],
      ),
    );
    final controller = HubChatController(
      dataDirectory: temp,
      config: AppConfig(rootDirectory: temp),
      autoLaunchHub: false,
    );
    addTearDown(controller.dispose);
    await controller.connect();
    await _waitUntil(() => controller.isReadOnlyCache, reason: '加载只读缓存');
    expect(controller.cacheHubId, 'hub_b');
    expect(controller.groupMessages.single.text, 'Hub B 缓存消息');
    expect(controller.topics.single.name, 'B 的主题');
    expect(controller.allTopics.any((t) => t.id == 'topic_a'), isFalse);

    await controller.clearLocalCache();
    expect(controller.isReadOnlyCache, isFalse);
    expect(controller.groupMessages, isEmpty);
    expect(await store.loadHub('hub_b'), isNull);
  });
}
