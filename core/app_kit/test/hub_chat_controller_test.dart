import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/services/hub/hub_chat_controller.dart';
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
}
