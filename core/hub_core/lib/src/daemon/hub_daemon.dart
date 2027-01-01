import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_chat_core/lgroup_chat_core.dart';

import '../attachment/hub_attachment_store.dart';
import '../attachment/hub_blob_service.dart';
import '../attachment/hub_blob_staging.dart';
import '../backup/hub_backup_crypto.dart';
import '../backup/hub_backup_service.dart';
import '../chat/hub_chat_runtime.dart';
import '../chat/hub_client_frame_dispatcher.dart';
import '../commands/command_dedupe.dart';
import '../host/hub_host_migration.dart';
import '../hub_paths.dart';
import '../hub_version.dart';
import '../link/hub_handshake.dart';
import '../link/hub_keys.dart';
import '../link/hub_lan_link.dart';
import '../link/hub_link_manager.dart';
import '../link/hub_pairing_service.dart';
import '../link/hub_peer_store.dart';
import '../link/hub_relay_link.dart';
import '../link/hub_link_session.dart';
import '../orchestrator/llm_client.dart';
import '../orchestrator/local_capability_bridge.dart';
import '../storage/hub_database.dart';
import '../storage/hub_satellite_store.dart';
import '../storage/schema.dart';
import '../room/hub_room.dart';
import '../room/hub_run_store.dart';
import '../roster/hub_device_store.dart';
import '../task/hub_app_invoke_validation.dart';
import '../task/hub_run_engine.dart';
import '../task/hub_task_engine.dart';
import '../task/hub_task_policy.dart';
import '../task/hub_task_projection.dart';
import '../task/hub_task_store.dart';
import 'control_endpoint.dart';
import 'control_server.dart';
import 'hub_event_bus.dart';
import 'hub_logger.dart';
import 'single_instance_lock.dart';

/// 同数据目录已有存活 Hub daemon 时抛出。
class HubAlreadyRunningException implements Exception {
  const HubAlreadyRunningException(this.message, {this.existingPid});

  final String message;
  final int? existingPid;

  @override
  String toString() => 'HubAlreadyRunningException: $message';
}

/// 扩展控制命令（P0 骨架留出扩展点；同步执行、单写者事务由 [HubDatabase] 保证）。
typedef HubDaemonCommand = Map<String, dynamic> Function(
  Map<String, dynamic> args,
  HubControlInvoke invoke,
);

/// 主终端 Hub daemon：
///
/// - 单实例文件锁（`hub.lock`，进程退出自动释放）
/// - 打开 `hub.db` 并应用 schema 迁移，初始化 Hub 身份
/// - 启动回环控制端点（`hub.endpoint.json`，0600，每进程 token）
/// - 日志轮转（`logs/hub.log`，2 MB 一轮）
/// - 内置命令：`hub.ping` / `hub.status` / `hub.shutdown`
/// - 默认挂载 [HubChatRuntime]：本机 Room/Storage、长期记忆、LLM Orchestrator、本机工具桥与事件流
class HubDaemon {
  HubDaemon({
    required this.paths,
    DateTime Function()? clock,
    this.logMaxBytes = 2 * 1024 * 1024,
    this.migrations = kHubMigrations,
    this.commands = const <String, HubDaemonCommand>{},
    this.enableChat = true,
    this.llmClient,
    this.capabilityBridge,
    this.chatContextLimit = 20,
    this.chatMaxIterations = 6,
    this.chatTotalBudget = const Duration(seconds: 90),
    this.taskSweepInterval = const Duration(seconds: 10),
    this.enableLanDiscovery = false,
    this.enableLanInbound = false,
    this.lanInboundPort = kHubLanClientDefaultPort,
    this.lanInboundHost = '0.0.0.0',
    this.enableRelay = false,
    this.relayEndpoint,
    this.relayHeaders = const <String, dynamic>{},
    this.enableBlobStaging = false,
    this.blobStagingEndpoint,
    this.blobStagingHeaders = const <String, dynamic>{},
    this.blobStagingThresholdBytes = kHubBlobStagingDefaultThresholdBytes,
    this.enableBackup = false,
    this.enableBackupAttachments = false,
    this.backupEndpoint,
    this.backupHeaders = const <String, dynamic>{},
    this.backupInterval = const Duration(minutes: 5),
    this.backupBatchSize = 100,
    this.backupKeyProtection = HubBackupKeyProtection.file,
    this.backupKeyPassphrase,
    this.pairingEndpoint,
    this.pairingHeaders = const <String, dynamic>{},
    this.pairingHubName = '',
    this.pairingPollInterval = const Duration(seconds: 2),
  }) : _clock = clock ?? DateTime.now;

  final HubPaths paths;
  final int logMaxBytes;
  final List<HubMigration> migrations;
  final Map<String, HubDaemonCommand> commands;
  final bool enableChat;
  final HubLlmClient? llmClient;
  final LocalCapabilityBridge? capabilityBridge;
  final int chatContextLimit;
  final int chatMaxIterations;
  final Duration chatTotalBudget;
  final Duration? taskSweepInterval;

  /// 是否启动 LAN beacon 自动发现并拨入已配对分身（CLI serve 开启）。
  final bool enableLanDiscovery;

  /// 是否启动面向客户端/手机的 Hub 入站 LAN 监听（CLI serve 开启）。
  final bool enableLanInbound;
  final int lanInboundPort;
  final String lanInboundHost;

  /// 是否出站连接云端中继（需同时提供 [relayEndpoint]）。
  final bool enableRelay;
  final Uri? relayEndpoint;
  final Map<String, dynamic> relayHeaders;

  /// 是否启用 R2 临时加密投递（方案 A；默认关闭，仅跨网大文件使用）。
  final bool enableBlobStaging;
  final Uri? blobStagingEndpoint;
  final Map<String, dynamic> blobStagingHeaders;

  /// 达到该字节数的附件才建议走 R2 临时投递；小文件仍走 LAN/relay 分块。
  final int blobStagingThresholdBytes;

  /// 是否开启可选的 hub.db 加密备份（默认关闭，关闭时零副作用）。
  final bool enableBackup;

  /// 是否同时增量加密备份 hub/attachments/（默认关闭；需 enableBackup 开启）。
  final bool enableBackupAttachments;

  /// 云端备份暂存端点（可选；未配置时只在本机 outbox 生成密文块）。
  final Uri? backupEndpoint;
  final Map<String, dynamic> backupHeaders;
  final Duration backupInterval;
  final int backupBatchSize;

  /// 备份密钥保护方式（默认兼容旧版明文 0600 文件；可选 dpapi / passphrase）。
  final HubBackupKeyProtection backupKeyProtection;
  final String? backupKeyPassphrase;

  /// 一次性配对码会合端点（lg-server 基址；为 null 时配对码命令不可用）。
  final Uri? pairingEndpoint;
  final Map<String, dynamic> pairingHeaders;
  final String pairingHubName;
  final Duration pairingPollInterval;
  final DateTime Function() _clock;

  SingleInstanceLock? _lock;
  HubDatabase? _db;
  HubControlServer? _server;
  HubLogger? _logger;
  HubIdentity? _identity;
  DateTime? _startedAt;
  HubControlEndpoint? _endpoint;
  HubEventBus? _events;
  HubChatRuntime? _chatRuntime;
  HubClientFrameDispatcher? _clientFrameDispatcher;
  HubPeerStore? _peerStore;
  HubDeviceStore? _deviceStore;
  HubSatelliteStore? _satelliteStore;
  HubLinkManager? _linkManager;
  HubTaskEngine? _taskEngine;
  HubRunEngine? _runEngine;
  HubIdentityKeys? _identityKeys;
  HubLanDiscoveryConnector? _lanConnector;
  HubLanInboundServer? _lanInboundServer;
  HubRelayConnector? _relayConnector;
  HubAttachmentStore? _attachmentStore;
  HubBlobTransferService? _blobService;
  HubBlobStagingClient? _blobStagingClient;
  HubBackupService? _backupService;
  HubPairingService? _pairingService;
  final Map<String, Map<String, String>> _blobUploadMeta =
      <String, Map<String, String>>{};
  StreamSubscription<HubLinkFrame>? _linkFrameSubscription;
  StreamSubscription<Map<String, dynamic>>? _linkEventSubscription;
  Timer? _taskSweepTimer;
  Completer<void> _done = Completer<void>();
  Future<void>? _stopFuture;
  bool _starting = false;
  bool _handoffActive = false;

  /// 当前是否处于 Host 交接只读态（持久化在 hub_meta.handoff_state）。
  bool _isReadOnlyMode() {
    if (_handoffActive) {
      return true;
    }
    try {
      final db = _db;
      return db != null && HubHostHandoff.isReadOnly(db);
    } on Object {
      return false;
    }
  }

  static const Set<String> _readOnlyAllowedCommands = <String>{
    'hub.ping',
    'hub.status',
    'hub.shutdown',
    'hub.host.handoff',
    'hub.host.handoff.cancel',
    'hub.host.export',
    'hub.host.verify',
    'hub.peers.list',
    'hub.link.status',
    'hub.devices.list',
    'hub.backup.status',
    'hub.backup.verify',
    'task.list',
    'task.get',
    'task.events',
    'task.confirm.pending',
    'run.get',
    'run.list',
    'attachment.list',
    'attachment.get',
    'attachment.blob.get.begin',
    'attachment.blob.get.chunk',
    'attachment.blob.get.ack',
    'chat.history.list',
    'chat.topics.list',
    'chat.read.state',
    'chat.bots.list',
    'chat.memory.list',
    'hub.llm.status',
  };

  bool get isRunning => _server != null;

  HubControlEndpoint? get endpoint => _endpoint;

  HubDatabase? get database => _db;

  HubIdentity? get identity => _identity;

  HubPaths get hubPaths => paths;

  /// 本机智能对话运行时；[enableChat] 为 false 时为 null。
  HubChatRuntime? get chatRuntime => _chatRuntime;

  /// 运行期事件总线（消息/主题/已读/助手运行事件）；停止后置空。
  HubEventBus? get eventBus => _events;

  /// 配对信任根（`trusted_peers`）。
  HubPeerStore? get peerStore => _peerStore;

  /// 本地设备名册（`devices`）。
  HubDeviceStore? get deviceStore => _deviceStore;

  /// Hub 本地分身记录（`hub_satellites`，分身/设备统一记录）。
  HubSatelliteStore? get satelliteStore => _satelliteStore;

  /// 多链路管理器（在线状态由就绪链路派生）。
  HubLinkManager? get linkManager => _linkManager;

  /// 本地任务引擎。
  HubTaskEngine? get taskEngine => _taskEngine;

  /// 任务群多步 run 编排器。
  HubRunEngine? get runEngine => _runEngine;

  /// 主终端长期设备密钥（Ed25519/X25519）；停止后为 null。
  HubIdentityKeys? get identityKeys => _identityKeys;

  /// 主终端本地附件仓。
  HubAttachmentStore? get attachmentStore => _attachmentStore;

  /// 链路附件分块收发服务。
  HubBlobTransferService? get blobService => _blobService;

  /// R2 临时加密投递客户端（未开启或未配置端点时为 null）。
  HubBlobStagingClient? get blobStagingClient => _blobStagingClient;

  /// 可选加密备份服务（默认关闭时为 null）。
  HubBackupService? get backupService => _backupService;

  /// 一次性配对码会合客户端（未配置端点时为 null）。
  HubPairingService? get pairingService => _pairingService;

  /// 面向客户端/手机的 Hub 入站 LAN 监听（未开启时为 null）。
  HubLanInboundServer? get lanInboundServer => _lanInboundServer;

  /// 云端中继连接器（未开启或连接失败时为 null）。
  HubRelayConnector? get relayConnector => _relayConnector;

  /// 接受入站 HubLink 信道（LAN 入站监听或 relay 连接器），完成握手后登记到链路管理器。
  Future<void> _acceptInboundChannel(
    HubLinkChannel channel, {
    required HubLinkTransport transport,
    required String source,
    HubLogger? logger,
  }) async {
    final keys = _identityKeys;
    final peers = _peerStore;
    final manager = _linkManager;
    final identity = _identity;
    if (keys == null || peers == null || manager == null || identity == null) {
      await channel.close();
      return;
    }
    final session = HubLinkSession.forHubInbound(
      channel: channel,
      identity: keys,
      hubId: identity.hubId,
      peerLookup: peers.find,
      joinAcceptor: _acceptHubJoin,
      transport: transport,
      purpose: 'lan',
      epoch: identity.epoch,
      clock: _clock,
    );
    try {
      await session.start();
      final ready = await session.ready.timeout(
        const Duration(seconds: 10),
        onTimeout: () => false,
      );
      if (!ready || session.state != HubLinkState.ready) {
        await session.close();
        return;
      }
      final attached = await manager.attachReadySession(session);
      if (!attached) {
        await session.close();
        return;
      }
      logger?.info(
        'HubLink',
        '接受入站客户端链路 device=${session.deviceId} '
            'transport=${transport.name} from=$source',
      );
    } on Object catch (error) {
      logger?.warn('HubLink', '入站链路握手失败（$source）：$error');
      try {
        await session.close();
      } on Object {
        // 关闭失败忽略。
      }
    }
  }

  /// 本地一次性 join code 受理：校验并消费 code → 写 pin（trusted_peers）→
  /// 绑定 `hub_satellites.device_id` 并 upsert 设备名册。拒绝返回 null。
  Future<HubTrustedPeer?> _acceptHubJoin(HubJoinRequest request) async {
    final peerStore = _peerStore;
    final satelliteStore = _satelliteStore;
    final deviceStore = _deviceStore;
    if (peerStore == null || satelliteStore == null) {
      return null;
    }
    final satellite = satelliteStore.acceptJoin(
      code: request.code,
      deviceId: request.deviceId,
    );
    if (satellite == null) {
      return null;
    }
    final kind = switch (request.kind.trim()) {
      'ui' => 'ui',
      'mobile' => 'mobile',
      'cli' => 'cli',
      _ => 'satellite',
    };
    final name = request.name.trim().isEmpty
        ? satellite.label
        : request.name.trim();
    final platform = request.platform.trim().isEmpty
        ? satellite.platform
        : request.platform.trim();
    final peer = peerStore.pair(
      peerId: request.deviceId,
      kind: kind,
      publicKey: request.publicKey,
      keyId: request.keyId,
      name: name,
      platform: platform,
      profile: request.profile,
    );
    deviceStore?.upsertDevice(
      botId: 'bot_${request.deviceId}',
      terminalId: request.deviceId,
      name: name,
      slotId: satellite.id,
      platform: platform,
      kind: kind,
      approvalMode: satellite.approvalMode,
      allowWriteAuto: satellite.allowWriteAuto,
      allowMediumAuto: satellite.allowMediumAuto,
      lastSeenAtMs: _nowMs(),
    );
    return peer;
  }

  /// 把一条已握手的链路交给 Hub 管理（LAN/relay 传输层调用）。
  Future<bool> attachLink(String peerId, HubLinkSession session) {
    final manager = _linkManager;
    if (manager == null) {
      return Future<bool>.value(false);
    }
    return manager.attachSession(peerId, session);
  }

  /// 运行实例停止后完成；可用于 `serve` 进程等待退出。
  Future<void> get done => _done.future;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  Future<HubControlEndpoint> start({
    String? primaryTerminalId,
    bool verbose = false,
  }) async {
    if (_server != null || _starting) {
      throw StateError('HubDaemon 已在运行');
    }
    _starting = true;
    paths.ensureCreated();
    final lock = SingleInstanceLock(paths.lockFile);
    if (!lock.tryAcquire()) {
      _starting = false;
      final existing = await HubControlEndpoint.read(paths.endpointFile);
      throw HubAlreadyRunningException(
        '主终端服务已在运行（pid=${existing?.pid ?? '未知'}）',
        existingPid: existing?.pid,
      );
    }
    HubDatabase? db;
    HubControlServer? server;
    HubLogger? logger;
    HubEventBus? events;
    HubChatRuntime? chatRuntime;
    HubClientFrameDispatcher? clientFrameDispatcher;
    HubPeerStore? peerStore;
    HubDeviceStore? deviceStore;
    HubSatelliteStore? satelliteStore;
    HubLinkManager? linkManager;
    HubTaskEngine? taskEngine;
    HubIdentityKeys? identityKeys;
    HubLanDiscoveryConnector? lanConnector;
    HubLanInboundServer? lanInboundServer;
    HubRelayConnector? relayConnector;
    HubAttachmentStore? attachmentStore;
    HubBlobTransferService? blobService;
    HubBlobStagingClient? blobStagingClient;
    HubBackupService? backupService;
    HubBackupClient? backupClient;
    HubPairingService? pairingService;
    StreamSubscription<HubLinkFrame>? linkFrames;
    StreamSubscription<Map<String, dynamic>>? linkEvents;
    Timer? sweepTimer;
    try {
      db = HubDatabase.open(paths.databaseFile, migrations: migrations);
      final identity = db.ensureIdentity(
        primaryTerminalId: primaryTerminalId,
        nowMs: _nowMs(),
      );
      final handoffReadOnly = HubHostHandoff.isReadOnly(db);
      _handoffActive = handoffReadOnly;
      logger = HubLogger(
        file: paths.logFile,
        console: verbose,
        maxBytes: logMaxBytes,
        clock: _clock,
      );
      logger.info(
        'Hub',
        '启动 hubId=${identity.hubId} pid=$pid schema=${db.schemaVersion} '
            'dataDir=${paths.dataDirectory.path}',
      );
      events = HubEventBus();
      identityKeys = await HubKeyStore(paths.identityFile).loadOrCreate();
      peerStore = HubPeerStore(db, events: events, clock: _clock);
      deviceStore = HubDeviceStore(db, events: events, clock: _clock);
      satelliteStore = HubSatelliteStore(db, events: events, clock: _clock);
      // 旧库升级：按已信任 peer / 设备名册回填分身记录（幂等，已有则跳过）。
      final seeds = <HubSatelliteSeed>[];
      final seededDeviceIds = <String>{};
      for (final device in deviceStore.listDevices()) {
        if (device.kind != 'satellite') {
          continue;
        }
        final deviceId = device.terminalId.trim();
        if (deviceId.isEmpty || !seededDeviceIds.add(deviceId)) {
          continue;
        }
        seeds.add(
          HubSatelliteSeed(
            deviceId: deviceId,
            id: device.slotId,
            label: device.name,
            platform: device.platform,
            approvalMode: device.approvalMode,
            allowWriteAuto: device.allowWriteAuto,
            allowMediumAuto: device.allowMediumAuto,
          ),
        );
      }
      for (final peer in peerStore.list(includeRevoked: true)) {
        if (peer.kind != 'satellite') {
          continue;
        }
        final deviceId = peer.peerId.trim();
        if (deviceId.isEmpty || !seededDeviceIds.add(deviceId)) {
          continue;
        }
        seeds.add(
          HubSatelliteSeed(
            deviceId: deviceId,
            label: peer.name,
            platform: peer.platform,
          ),
        );
      }
      if (seeds.isNotEmpty) {
        satelliteStore.backfillFromPeers(seeds: seeds);
      }
      linkManager = HubLinkManager(events: events, clock: _clock);
      final deviceStoreForLink = deviceStore;
      linkEvents = events.stream
          .where((event) => event['type'] == 'link.changed')
          .listen((event) {
            final peerId = event['peerId'];
            if (peerId is! String || peerId.trim().isEmpty) {
              return;
            }
            final online = event['online'] == true;
            // 事件总线是同步广播：名册写入会再广播 devices.updated，
            // 推迟到微任务避免在同一次 emit 里重入。
            unawaited(
              Future<void>.microtask(() {
                if (db?.isClosed ?? true) {
                  return;
                }
                try {
                  if (online) {
                    final peer = peerStore?.find(peerId);
                    if (peer != null) {
                      deviceStoreForLink.syncFromPeer(
                        peerId: peer.peerId,
                        name: peer.name,
                        platform: peer.platform,
                        kind: peer.kind,
                        profile: peer.profile,
                      );
                    }
                    // peer 重连/链路就绪：补偿该执行端尚未发出的交互回答。
                    unawaited(
                      Future<void>.microtask(() async {
                        if (db?.isClosed ?? true) {
                          return;
                        }
                        try {
                          await taskEngine?.flushPendingTaskInputs(
                            peerId: peerId,
                          );
                        } on Object {
                          // 服务停止/数据库关闭期间忽略。
                        }
                      }),
                    );
                  } else {
                    final device = deviceStoreForLink.findByTerminalId(peerId);
                    if (device != null) {
                      deviceStoreForLink.touchLastSeen(device.botId);
                    }
                  }
                } on Object {
                  // 服务停止/数据库关闭期间忽略。
                }
              }),
            );
          });
      HubChatRuntime? chatRuntimeCandidate;
      if (enableChat) {
        chatRuntimeCandidate = HubChatRuntime(
          paths: paths,
          db: db,
          events: events,
          llmClient: llmClient,
          capabilityBridge: capabilityBridge,
          logger: logger,
          clock: _clock,
          contextLimit: chatContextLimit,
          maxIterations: chatMaxIterations,
          totalBudget: chatTotalBudget,
          readOnly: handoffReadOnly,
        );
      }
      final chatRoom = chatRuntimeCandidate?.room;
      final chatBots = chatRuntimeCandidate?.bots;
      final taskStore = HubTaskStore(db, clock: _clock);
      final taskProjector = chatRoom == null
          ? null
          : HubRoomTaskProjector(
              room: chatRoom,
              store: taskStore,
              botNameResolver: (botId) {
                final bot = chatBots?.getBot(botId);
                if (bot != null && bot.name.trim().isNotEmpty) {
                  return bot.name;
                }
                return deviceStore?.findByBotId(botId)?.name ?? '';
              },
            );
      taskEngine = HubTaskEngine(
        store: taskStore,
        linkPort: linkManager,
        events: events,
        projector: taskProjector,
        clock: _clock,
      );
      HubDevice? resolveDevice(HubTopic topic) {
        HubDevice? device;
        if (topic.participants.isNotEmpty) {
          device = deviceStore?.findByTerminalId(topic.participants.first);
        }
        if (device == null && topic.instanceId.isNotEmpty) {
          for (final item
              in deviceStore?.listDevices() ?? const <HubDevice>[]) {
            if (item.slotId == topic.instanceId ||
                item.terminalId == topic.instanceId) {
              device = item;
              break;
            }
          }
        }
        return device;
      }

      final runStore =
          chatRuntimeCandidate?.runs ?? HubRunStore(db, clock: _clock);
      if (chatRuntimeCandidate == null && !handoffReadOnly) {
        runStore.markInterrupted();
      }
      final runEngine = HubRunEngine(
        runs: runStore,
        taskEngine: taskEngine,
        projector: taskProjector,
        events: events,
        clock: _clock,
        botResolver: (botId, run) {
          final device = deviceStore?.findByBotId(botId);
          if (device == null) {
            throw HubTaskException('not_found', '执行分身不存在：$botId');
          }
          return HubRunBotContext(
            botId: device.botId,
            botName: device.name,
            ownerTerminalId: device.terminalId,
            capabilities: device.capabilities.toSet(),
            writeCapabilities: device.writeCapabilities.toSet(),
            approvalMode: parseHubTaskApprovalMode(device.approvalMode),
            allowWriteAuto: device.allowWriteAuto,
            allowMediumAuto: device.allowMediumAuto,
          );
        },
      );
      // P3：任务终态回写 topic / topic_app_sessions，保证 remote_agent 下一轮续接会话。
      taskEngine.addTerminalListener((HubTask task, HubTaskEvent? event) {
        if (chatRoom == null ||
            task.topicId.trim().isEmpty ||
            task.appSessionId.trim().isEmpty) {
          return;
        }
        try {
          chatRoom.setTopicAppSession(
            topicId: task.topicId,
            terminalId: task.ownerTerminalId,
            appSessionId: task.appSessionId,
          );
        } on Object {
          // topic 已删除/停止期间忽略。
        }
      });
      if (!handoffReadOnly) {
        runEngine.projectInterruptedRuns();
      }
      // P6：分身任务消息派发——按主题绑定的执行终端组装 `app.invoke` 任务。
      chatRuntimeCandidate?.remoteAgentDispatcher = (message, topic) async {
        final engine = taskEngine;
        if (engine == null) {
          return;
        }
        final freshTopic = chatRoom?.getTopic(topic.id) ?? topic;
        final instruction = message.text.trim();
        if (instruction.isEmpty) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '消息内容不能为空',
          });
          return;
        }
        if (engine.store.findActiveTaskForTopic(freshTopic.id) != null) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '该主题已有进行中的任务',
          });
          return;
        }
        if (freshTopic.appId.isEmpty || freshTopic.actionId.isEmpty) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '主题未绑定应用动作',
          });
          return;
        }
        final device = resolveDevice(freshTopic);
        if (device == null) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '执行分身未连接主终端',
          });
          return;
        }
        final invokeError = remoteAppInvokeError(
          device,
          actionId: freshTopic.actionId,
          invokeArgs: freshTopic.invokeArgs,
        );
        if (invokeError != null) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': invokeError,
          });
          return;
        }
        try {
          await engine.submitTask(
            HubTaskSubmitRequest(
              botId: device.botId,
              botName: device.name,
              ownerTerminalId: device.terminalId,
              capabilities: device.capabilities.toSet(),
              writeCapabilities: device.writeCapabilities.toSet(),
              approvalMode: HubTaskApprovalMode.trust,
              actionId: 'app.invoke',
              args: <String, dynamic>{
                'app': freshTopic.appId,
                'action': freshTopic.actionId,
                'args': <String, dynamic>{
                  ...freshTopic.invokeArgs,
                  'instruction': instruction,
                },
              },
              instruction: instruction,
              requesterId: message.senderId,
              triggerMessageId: message.id,
              topicId: freshTopic.id,
              projectId: freshTopic.projectId,
              scopeType: freshTopic.scopeType,
              scopeId: freshTopic.scopeId,
              appSessionId: freshTopic.appSessionId,
              appId: freshTopic.appId,
              attachments: sanitizeMessageAttachments(message.attachments),
            ),
          );
        } on HubTaskException catch (error) {
          events?.emit('task.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': error.message,
          });
        }
      };
      // P3：controller 主题由 Hub 本地多步 run 编排（多步/多 bot 骨架）。
      chatRuntimeCandidate?.controllerDispatcher = (message, topic) async {
        final freshTopic = chatRoom?.getTopic(topic.id) ?? topic;
        if (taskEngine?.store.findActiveTaskForTopic(freshTopic.id) != null) {
          events?.emit('run.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '该主题已有进行中的任务',
          });
          return;
        }
        for (final active in runStore.listActiveRuns()) {
          if (active.topicId == freshTopic.id) {
            events?.emit('run.dispatch_failed', <String, dynamic>{
              'topicId': freshTopic.id,
              'messageId': message.id,
              'error': '该主题已有进行中的运行',
            });
            return;
          }
        }
        final instruction = message.text.trim();
        final steps = <HubRunStepSpec>[];
        final rawSteps = freshTopic.invokeArgs['steps'];
        if (rawSteps is List) {
          for (final item in rawSteps) {
            if (item is! Map) {
              continue;
            }
            final map = Map<String, dynamic>.from(item);
            final action = '${map['actionId'] ?? ''}'.trim();
            if (action.isEmpty) {
              continue;
            }
            final args = _map(map['args']) ?? const <String, dynamic>{};
            steps.add(
              HubRunStepSpec(
                actionId: action,
                instruction: '${map['instruction'] ?? instruction}'.trim(),
                args: args,
                botId: '${map['botId'] ?? ''}'.trim(),
                botName: '${map['botName'] ?? ''}'.trim(),
                ownerTerminalId: '${map['ownerTerminalId'] ?? ''}'.trim(),
                capabilities: map['capabilities'] is List
                    ? _stringSet(map['capabilities'])
                    : null,
                writeCapabilities: map['writeCapabilities'] is List
                    ? _stringSet(map['writeCapabilities'])
                    : null,
                approvalMode: map['approvalMode'] == null
                    ? null
                    : parseHubTaskApprovalMode(map['approvalMode']),
                allowWriteAuto: map['allowWriteAuto'] is bool
                    ? map['allowWriteAuto'] as bool
                    : null,
                allowMediumAuto: map['allowMediumAuto'] is bool
                    ? map['allowMediumAuto'] as bool
                    : null,
                script: '${map['script'] ?? ''}',
                appSessionId: '${map['appSessionId'] ?? ''}'.trim(),
                appId: '${map['appId'] ?? ''}'.trim(),
              ),
            );
          }
        }
        HubDevice? device;
        final needsDevice =
            steps.isEmpty || steps.any((step) => step.botId.trim().isEmpty);
        if (needsDevice) {
          device = resolveDevice(freshTopic);
        }
        if (steps.isNotEmpty &&
            device == null &&
            steps.first.botId.trim().isEmpty) {
          events?.emit('run.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '执行分身未连接主终端',
          });
          return;
        }
        if (steps.isEmpty && freshTopic.actionId.isNotEmpty) {
          if (device == null) {
            events?.emit('run.dispatch_failed', <String, dynamic>{
              'topicId': freshTopic.id,
              'messageId': message.id,
              'error': '执行分身未连接主终端',
            });
            return;
          }
          if (freshTopic.appId.isNotEmpty) {
            steps.add(
              HubRunStepSpec(
                actionId: 'app.invoke',
                instruction: instruction,
                args: <String, dynamic>{
                  'app': freshTopic.appId,
                  'action': freshTopic.actionId,
                  'args': <String, dynamic>{
                    ...freshTopic.invokeArgs,
                    'instruction': instruction,
                  },
                },
                botId: device.botId,
                botName: device.name,
                ownerTerminalId: device.terminalId,
                appSessionId: freshTopic.appSessionId,
                appId: freshTopic.appId,
              ),
            );
          } else {
            steps.add(
              HubRunStepSpec(
                actionId: freshTopic.actionId,
                instruction: instruction,
                args: freshTopic.invokeArgs,
                botId: device.botId,
                botName: device.name,
                ownerTerminalId: device.terminalId,
              ),
            );
          }
        }
        if (steps.isEmpty) {
          events?.emit('run.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': '控制器主题缺少可执行步骤',
          });
          return;
        }
        try {
          await runEngine.startRun(
            botId: device?.botId ?? steps.first.botId,
            ownerTerminalId: device?.terminalId ?? steps.first.ownerTerminalId,
            requesterId: message.senderId,
            topicId: freshTopic.id,
            triggerMessageId: message.id,
            instruction: instruction.isEmpty ? freshTopic.name : instruction,
            projectId: freshTopic.projectId,
            steps: steps,
          );
        } on HubTaskException catch (error) {
          events?.emit('run.dispatch_failed', <String, dynamic>{
            'topicId': freshTopic.id,
            'messageId': message.id,
            'error': error.message,
          });
        }
      };
      attachmentStore = HubAttachmentStore(db, paths: paths, clock: _clock);
      final attachmentStoreForService = attachmentStore;
      blobService = HubBlobTransferService(
        store: attachmentStoreForService,
        send: (peerId, transport, frame) =>
            linkManager!.sendFrame(peerId, transport.name, frame),
      );
      if (enableBlobStaging && blobStagingEndpoint != null) {
        blobStagingClient = HubBlobStagingClient(
          baseUri: blobStagingEndpoint!,
          headers: blobStagingHeaders,
          clock: _clock,
        );
        logger.info(
          'HubBlobStaging',
          '已启用 R2 临时加密投递：$blobStagingEndpoint '
              '（阈值 $blobStagingThresholdBytes 字节）',
        );
      }
      if (enableBackup && !handoffReadOnly) {
        final backupKey = await HubBackupKeyStore(
          paths.backupKeyFile,
          protection: backupKeyProtection,
          passphrase: backupKeyPassphrase,
        ).loadOrCreate();
        if (backupEndpoint != null) {
          backupClient = HubBackupClient(
            baseUri: backupEndpoint!,
            headers: backupHeaders,
          );
        }
        backupService = HubBackupService(
          db: db,
          hubId: identity.hubId,
          key: backupKey,
          client: backupClient,
          logger: logger,
          clock: _clock,
          batchSize: backupBatchSize,
          backupAttachments: enableBackupAttachments,
          attachments: enableBackupAttachments ? attachmentStore : null,
        );
        backupService.start(backupInterval);
        logger.info(
          'HubBackup',
          '已启用可选加密备份：endpoint=${backupEndpoint ?? '本地 outbox'} '
              'interval=${backupInterval.inSeconds}s keyId=${backupService.keyId} '
              'attachments=$enableBackupAttachments',
        );
      }
      if (pairingEndpoint != null) {
        pairingService = HubPairingService(
          endpoint: pairingEndpoint!,
          headers: pairingHeaders,
          peerStore: peerStore,
          hubId: identity.hubId,
          hubKey: identityKeys.signingPublicKeyBase64,
          hubKeyId: identityKeys.keyId,
          hubName: pairingHubName,
          clock: _clock,
          pollInterval: pairingPollInterval,
        );
        logger.info('HubPairing', '已启用一次性配对码会合：$pairingEndpoint');
      }
      clientFrameDispatcher = HubClientFrameDispatcher(
        linkManager: linkManager,
        chatRuntime: chatRuntimeCandidate,
        taskEngine: taskEngine,
        peerStore: peerStore,
        deviceStore: deviceStore,
        events: events,
        logger: logger,
      );
      linkFrames = linkManager.frames.listen((HubLinkFrame frame) {
        if (_isReadOnlyMode()) {
          return;
        }
        taskEngine?.handleIncomingFrame(frame.peerId, frame.frame);
        unawaited(blobService?.handleFrame(frame));
        unawaited(clientFrameDispatcher?.handleFrame(frame));
      });
      chatRuntime = chatRuntimeCandidate;
      server = HubControlServer(
        paths: paths,
        hubId: identity.hubId,
        schemaVersion: db.schemaVersion,
        version: kHubCoreVersion,
        events: events.stream,
        clock: _clock,
        onInvoke: _handleInvoke,
        onStatus: status,
        onShutdownRequested: () => stop(),
        log: (String level, String tag, String message) {
          switch (level) {
            case 'DEBUG':
              logger?.debug(tag, message);
            case 'WARN':
              logger?.warn(tag, message);
            case 'ERROR':
              logger?.error(tag, message);
            default:
              logger?.info(tag, message);
          }
        },
      );
      // 先挂上字段再监听端点：端点文件一出现，外部请求就必须能访问到已打开的数据库。
      _lock = lock;
      _db = db;
      _server = server;
      _logger = logger;
      _identity = identity;
      _events = events;
      _chatRuntime = chatRuntime;
      _clientFrameDispatcher = clientFrameDispatcher;
      _peerStore = peerStore;
      _deviceStore = deviceStore;
      _satelliteStore = satelliteStore;
      _linkManager = linkManager;
      _linkEventSubscription = linkEvents;
      _taskEngine = taskEngine;
      _runEngine = runEngine;
      _identityKeys = identityKeys;
      _attachmentStore = attachmentStore;
      _blobService = blobService;
      _blobStagingClient = blobStagingClient;
      _backupService = backupService;
      _pairingService = pairingService;
      _linkFrameSubscription = linkFrames;
      _startedAt = _clock();
      _done = Completer<void>();
      final endpoint = await server.start();
      _endpoint = endpoint;
      if (enableLanDiscovery && !handoffReadOnly) {
        try {
          final dialer = HubLanDialer(
            identity: identityKeys,
            hubId: identity.hubId,
            epoch: identity.epoch,
            clock: _clock,
          );
          lanConnector = HubLanDiscoveryConnector(
            dialer: dialer,
            manager: linkManager,
            peerResolver: peerStore.find,
            events: events,
          );
          await lanConnector.start();
          _lanConnector = lanConnector;
        } on Object catch (error) {
          logger.warn('HubLink', '启动 LAN 自动发现失败：$error');
          lanConnector = null;
        }
      }
      if (enableLanInbound && !handoffReadOnly) {
        try {
          final inbound = HubLanInboundServer(
            port: lanInboundPort,
            host: lanInboundHost,
            onConnection: (channel, remoteAddress) async {
              await _acceptInboundChannel(
                channel,
                transport: HubLinkTransport.lan,
                source: remoteAddress,
                logger: logger,
              );
            },
          );
          await inbound.start();
          lanInboundServer = inbound;
          _lanInboundServer = inbound;
        } on Object catch (error) {
          logger.warn('HubLink', '启动客户端入站监听失败：$error');
          lanInboundServer = null;
          _lanInboundServer = null;
        }
      }
      if (enableRelay && relayEndpoint != null && !handoffReadOnly) {
        try {
          final connector = HubRelayConnector(
            hubId: identity.hubId,
            endpoint: relayEndpoint!,
            headers: relayHeaders,
            events: events,
            onPeerJoined: (channel) {
              unawaited(
                _acceptInboundChannel(
                  channel,
                  transport: HubLinkTransport.relay,
                  source: 'relay:${channel.peerId}',
                  logger: logger,
                ),
              );
            },
          );
          await connector.start();
          relayConnector = connector;
          _relayConnector = connector;
          logger.info('HubRelay', '已连接云端中继：$relayEndpoint');
        } on Object catch (error) {
          logger.warn('HubRelay', '连接云端中继失败：$error');
          relayConnector = null;
          _relayConnector = null;
        }
      }
      if (taskSweepInterval != null && !handoffReadOnly) {
        sweepTimer = Timer.periodic(taskSweepInterval!, (_) {
          try {
            taskEngine?.sweepExpired();
            unawaited(
              taskEngine?.flushPendingTaskInputs() ?? Future<int>.value(0),
            );
            runEngine.sweepExpired();
          } on Object catch (error) {
            logger?.warn('HubTask', '定时任务超时扫描失败：$error');
          }
        });
        _taskSweepTimer = sweepTimer;
      }
      _starting = false;
      logger.info(
        'Hub',
        '就绪控制端点 127.0.0.1:${endpoint.port}（protocol=$kHubProtocolMajor）',
      );
      return endpoint;
    } on Object {
      _starting = false;
      _lock = null;
      _db = null;
      _server = null;
      _logger = null;
      _identity = null;
      _events = null;
      _chatRuntime = null;
      _clientFrameDispatcher = null;
      _peerStore = null;
      _deviceStore = null;
      _satelliteStore = null;
      _linkManager = null;
      _taskEngine = null;
      _runEngine = null;
      _runEngine = null;
      _identityKeys = null;
      _lanConnector = null;
      _lanInboundServer = null;
      _relayConnector = null;
      _attachmentStore = null;
      _blobService = null;
      blobStagingClient?.dispose();
      backupService?.dispose();
      pairingService?.dispose();
      blobStagingClient = null;
      _blobStagingClient = null;
      _backupService = null;
      _pairingService = null;
      _linkFrameSubscription = null;
      _linkEventSubscription = null;
      _startedAt = null;
      _endpoint = null;
      _handoffActive = false;
      sweepTimer?.cancel();
      _taskSweepTimer = null;
      try {
        await lanConnector?.stop();
      } on Object {
        // 忽略发现器清理失败。
      }
      try {
        await lanInboundServer?.stop();
      } on Object {
        // 忽略入站监听清理失败。
      }
      try {
        await relayConnector?.close();
      } on Object {
        // 忽略中继连接清理失败。
      }
      try {
        await server?.stop();
      } on Object {
        // 清理失败优先保留原始异常。
      }
      try {
        await clientFrameDispatcher?.dispose();
      } on Object {
        // 同上。
      }
      try {
        await chatRuntime?.dispose();
      } on Object {
        // 同上。
      }
      try {
        await linkEvents?.cancel();
      } on Object {
        // 同上。
      }
      try {
        await linkFrames?.cancel();
      } on Object {
        // 同上。
      }
      try {
        await linkManager?.close();
      } on Object {
        // 同上。
      }
      try {
        await events?.close();
      } on Object {
        // 同上。
      }
      try {
        db?.close();
      } on Object {
        // 同上。
      }
      logger?.close();
      lock.release();
      rethrow;
    }
  }

  /// 停止 daemon：关闭控制端点、删除端点文件、关闭数据库并释放单实例锁。可重复调用。
  Future<void> stop() {
    final pending = _stopFuture;
    if (pending != null) {
      return pending;
    }
    final completer = Completer<void>();
    _stopFuture = completer.future;
    unawaited(() async {
      try {
        await _doStop();
      } finally {
        completer.complete();
        _stopFuture = null;
      }
    }());
    return completer.future;
  }

  Future<void> _doStop() async {
    final server = _server;
    final db = _db;
    final lock = _lock;
    final logger = _logger;
    final events = _events;
    final chatRuntime = _chatRuntime;
    final clientFrameDispatcher = _clientFrameDispatcher;
    final linkManager = _linkManager;
    final lanConnector = _lanConnector;
    final lanInbound = _lanInboundServer;
    final relayConnector = _relayConnector;
    final blobStagingClient = _blobStagingClient;
    final backupService = _backupService;
    final pairingService = _pairingService;
    final linkEventSub = _linkEventSubscription;
    final linkFrameSub = _linkFrameSubscription;
    final sweepTimer = _taskSweepTimer;
    if (server == null && db == null && lock == null) {
      if (!_done.isCompleted) {
        _done.complete();
      }
      return;
    }
    _server = null;
    _endpoint = null;
    _identity = null;
    _events = null;
    _chatRuntime = null;
    _clientFrameDispatcher = null;
    _peerStore = null;
    _deviceStore = null;
    _satelliteStore = null;
    _linkManager = null;
    _taskEngine = null;
    _identityKeys = null;
    _lanConnector = null;
    _lanInboundServer = null;
    _relayConnector = null;
    _attachmentStore = null;
    _blobService = null;
    _blobStagingClient = null;
    _backupService = null;
    _pairingService = null;
    _linkFrameSubscription = null;
    _linkEventSubscription = null;
    _taskSweepTimer = null;
    _startedAt = null;
    _handoffActive = false;
    sweepTimer?.cancel();
    blobStagingClient?.dispose();
    backupService?.dispose();
    pairingService?.dispose();
    try {
      await lanConnector?.stop();
    } on Object catch (error) {
      logger?.warn('HubLink', '停止 LAN 自动发现失败：$error');
    }
    try {
      await lanInbound?.stop();
    } on Object catch (error) {
      logger?.warn('HubLink', '停止客户端入站监听失败：$error');
    }
    try {
      await relayConnector?.close();
    } on Object catch (error) {
      logger?.warn('HubRelay', '关闭中继连接失败：$error');
    }
    try {
      if (server != null) {
        await server.stop();
      }
    } on Object catch (error) {
      logger?.warn('Hub', '停止控制端点失败：$error');
    }
    try {
      await clientFrameDispatcher?.dispose();
    } on Object catch (error) {
      logger?.warn('Hub', '停止客户端业务帧分派器失败：$error');
    }
    try {
      await chatRuntime?.dispose();
    } on Object catch (error) {
      logger?.warn('Hub', '停止本机智能对话运行时失败：$error');
    }
    try {
      await linkEventSub?.cancel();
    } on Object catch (error) {
      logger?.warn('Hub', '停止链路事件监听失败：$error');
    }
    try {
      await linkFrameSub?.cancel();
    } on Object catch (error) {
      logger?.warn('Hub', '停止链路任务帧监听失败：$error');
    }
    try {
      await linkManager?.close();
    } on Object catch (error) {
      logger?.warn('Hub', '关闭链路管理器失败：$error');
    }
    try {
      await events?.close();
    } on Object catch (error) {
      logger?.warn('Hub', '关闭事件总线失败：$error');
    }
    try {
      db?.close();
    } on Object catch (error) {
      logger?.warn('Hub', '关闭数据库失败：$error');
    }
    logger?.info('Hub', '停止 pid=$pid');
    logger?.close();
    lock?.release();
    _db = null;
    _lock = null;
    _logger = null;
    if (!_done.isCompleted) {
      _done.complete();
    }
  }

  /// 运行快照：与 `doc/primary-hub-design.md` §10 的诊断口径对齐。
  Map<String, dynamic> status() {
    final now = _clock();
    final startedAt = _startedAt;
    final db = _db;
    final identity = _identity;
    final endpoint = _endpoint;
    final chat = _chatRuntime;
    final taskEngine = _taskEngine;
    final linkManager = _linkManager;
    return <String, dynamic>{
      'service': kHubControlService,
      'protocol': kHubProtocolMajor,
      'version': kHubCoreVersion,
      'alive': _server != null,
      'hubId': identity?.hubId ?? '',
      'hubKey': _identityKeys?.signingPublicKeyBase64 ?? '',
      'hubKeyId': _identityKeys?.keyId ?? '',
      'primaryTerminalId': identity?.primaryTerminalId ?? '',
      'epoch': identity?.epoch ?? 1,
      'handoff': HubHostHandoff.snapshot(db),
      'pid': pid,
      'schemaVersion': db?.schemaVersion ?? 0,
      'dataDirectory': paths.dataDirectory.path,
      'dbPath': paths.databaseFile.path,
      'startedAt': startedAt?.toUtc().toIso8601String(),
      'uptimeMs': startedAt == null
          ? 0
          : now.difference(startedAt).inMilliseconds,
      'controlPort': endpoint?.port,
      'chat': chat == null
          ? <String, dynamic>{'enabled': false}
          : <String, dynamic>{'enabled': true, ...chat.status()},
      'tasks': taskEngine == null
          ? <String, dynamic>{'active': 0, 'pendingApproval': 0}
          : <String, dynamic>{
              'active': taskEngine.store.listActiveTasks().length,
              'pendingApproval': taskEngine.store
                  .listPendingApprovalTasks()
                  .length,
            },
      'peers': linkManager?.peerSnapshots() ?? <Map<String, dynamic>>[],
      'relay': <String, dynamic>{
        'connected': _relayConnector?.isConnected ?? false,
        'peers': _relayConnector?.peerIds ?? const <String>[],
      },
      'blobs': <String, dynamic>{
        'localCount': _attachmentStore?.localCount ?? 0,
        'localBytes': _attachmentStore?.localBytes ?? 0,
        'stagingEnabled': _blobStagingClient != null,
        'stagingEndpoint': blobStagingEndpoint?.toString() ?? '',
        'stagingThresholdBytes': blobStagingThresholdBytes,
        'stagingPending': _blobStagingClient?.pendingOperations ?? 0,
      },
      'backup': _backupService == null
          ? <String, dynamic>{
              'enabled': false,
              'cloudReachable': false,
              'outboxPending': 0,
              'lastAckAt': null,
            }
          : _backupService!.statusJson(),
    };
  }

  FutureOr<Map<String, dynamic>> _handleInvoke(HubControlInvoke invoke) {
    final db = _db;
    if (db == null || _server == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    if (_isReadOnlyMode() &&
        !_readOnlyAllowedCommands.contains(invoke.command)) {
      throw const HubControlException(
        'handoff_readonly',
        '主终端已迁移到新主机并进入只读交接状态，拒绝写入操作',
        statusCode: 423,
      );
    }
    switch (invoke.command) {
      case 'hub.ping':
        return <String, dynamic>{'pong': true, 'now': _nowMs()};
      case 'hub.status':
        return status();
      case 'hub.host.handoff':
        return _guardTask(() => _cmdHostHandoff(invoke.args));
      case 'hub.host.handoff.cancel':
        return _guardTask(() => _cmdHostHandoffCancel());
      case 'hub.shutdown':
        return <String, dynamic>{'stopping': true};
      case 'hub.peers.list':
        return _guardTask(() => _cmdPeersList(invoke.args));
      case 'hub.peers.pair':
        return _guardTask(() => _cmdPeersPair(invoke.args));
      case 'hub.satellites.list':
        return _guardTask(() => _cmdSatellitesList(invoke.args));
      case 'hub.satellites.create':
        return _guardTask(() => _cmdSatellitesCreate(invoke.args));
      case 'hub.satellites.update':
        return _guardTask(() => _cmdSatellitesUpdate(invoke.args));
      case 'hub.satellites.rotate':
        return _guardTask(() => _cmdSatellitesRotate(invoke.args));
      case 'hub.satellites.restore':
        return _guardTask(() => _cmdSatellitesRestore(invoke.args));
      case 'hub.link.status':
        return _cmdLinkStatus();
      case 'task.list':
        return _guardTask(() => _cmdTaskList(invoke.args));
      case 'task.get':
        return _guardTask(() => _cmdTaskGet(invoke.args));
      case 'task.events':
        return _guardTask(() => _cmdTaskEvents(invoke.args));
      case 'task.confirm.pending':
        return _guardTask(() => _cmdTaskConfirmPending(invoke.args));
      case 'task.sweep':
        return _guardTask(() => _cmdTaskSweep());
      case 'run.get':
        return _guardTask(() => _cmdRunGet(invoke.args));
      case 'run.list':
        return _guardTask(() => _cmdRunList(invoke.args));
      case 'run.sweep':
        return _guardTask(() => _cmdRunSweep());
      case 'attachment.list':
        return _guardTask(() => _cmdAttachmentList(invoke.args));
      case 'attachment.get':
        return _guardTask(() => _cmdAttachmentGet(invoke.args));
      case 'attachment.blob.put.begin':
        return _guardTask(() => _cmdAttachmentBlobPutBegin(invoke.args));

      case 'attachment.blob.get.begin':
        return _guardTask(() => _cmdAttachmentBlobGetBegin(invoke.args));
      case 'attachment.blob.get.ack':
        return _guardTask(() => _cmdAttachmentBlobGetAck(invoke.args));
      case 'hub.devices.list':
        return _guardTask(() => _cmdDevicesList());
      case 'hub.device.upsert':
        return _guardTask(() => _cmdDeviceUpsert(invoke.args));
      case 'hub.device.remove':
        return _guardTask(() => _cmdDeviceRemove(invoke.args));
      case 'hub.backup.status':
        return _guardTask(() => _cmdBackupStatus());
    }
    Future<Map<String, dynamic>> Function()? asyncHandler;
    switch (invoke.command) {
      case 'hub.host.export':
        asyncHandler = () => _cmdHostExport(invoke.args);
      case 'hub.host.import':
        asyncHandler = () => _cmdHostImport(invoke.args);
      case 'hub.host.verify':
        asyncHandler = () => _cmdHostVerify(invoke.args);
      case 'hub.pair.code':
        asyncHandler = () => _cmdPairCode(invoke.args);
      case 'hub.pair.status':
        asyncHandler = () => _cmdPairStatus(invoke.args);
      case 'hub.pair.cancel':
        asyncHandler = () => _cmdPairCancel();
      case 'hub.peers.revoke':
        asyncHandler = () => _cmdPeersRevoke(invoke.args);
      case 'hub.peers.remove':
        asyncHandler = () => _cmdPeersRemove(invoke.args);
      case 'hub.satellites.revoke':
        asyncHandler = () => _cmdSatellitesRevoke(invoke.args);
      case 'hub.satellites.remove':
        asyncHandler = () => _cmdSatellitesRemove(invoke.args);
      case 'task.submit':
        asyncHandler = () => _cmdTaskSubmit(invoke.args);
      case 'task.approve':
        asyncHandler = () => _cmdTaskApprove(invoke.args);
      case 'task.cancel':
        asyncHandler = () => _cmdTaskCancel(invoke.args);
      case 'task.confirm.resolve':
        asyncHandler = () => _cmdTaskConfirmResolve(invoke.args);
      case 'task.interaction.resolve':
        asyncHandler = () => _cmdTaskInteractionResolve(invoke.args);
      case 'task.redispatch':
        asyncHandler = () => _cmdTaskRedispatch(invoke.args);
      case 'run.start':
        asyncHandler = () => _cmdRunStart(invoke.args);
      case 'run.cancel':
        asyncHandler = () => _cmdRunCancel(invoke.args);
      case 'attachment.put':
        asyncHandler = () => _cmdAttachmentPut(invoke.args);
      case 'attachment.stage.download':
        asyncHandler = () => _cmdAttachmentStageDownload(invoke.args);
      case 'attachment.stage.upload':
        asyncHandler = () => _cmdAttachmentStageUpload(invoke.args);
      case 'attachment.blob.put.abort':
        asyncHandler = () => _cmdAttachmentBlobPutAbort(invoke.args);
      case 'attachment.blob.put.chunk':
        asyncHandler = () => _cmdAttachmentBlobPutChunk(invoke.args);
      case 'attachment.blob.put.end':
        asyncHandler = () => _cmdAttachmentBlobPutEnd(invoke.args);
      case 'attachment.blob.get.chunk':
        asyncHandler = () => _cmdAttachmentBlobGetChunk(invoke.args);
      case 'hub.backup.run':
        asyncHandler = () => _cmdBackupRun(invoke.args);
      case 'hub.backup.push':
        asyncHandler = () => _cmdBackupPush();
      case 'hub.backup.verify':
        asyncHandler = () => _cmdBackupVerify(invoke.args);
      case 'hub.backup.restore':
        asyncHandler = () => _cmdBackupRestore(invoke.args);
      case 'hub.backup.restore-attachments':
        asyncHandler = () => _cmdBackupRestoreAttachments(invoke.args);
    }
    if (asyncHandler != null) {
      return _runDeduped(invoke, asyncHandler);
    }
    final handler =
        commands[invoke.command] ?? _chatRuntime?.commands[invoke.command];
    if (handler == null) {
      throw HubControlException(
        'unknown_command',
        '未知命令：${invoke.command}',
        statusCode: 404,
      );
    }
    final reqId = invoke.reqId;
    if (reqId == null || reqId.isEmpty) {
      return handler(invoke.args, invoke);
    }
    // 带 reqId 的扩展命令走幂等缓存：重试返回首次结果，不重复产生副作用。
    final outcome = CommandDedupe(db, clock: _clock).execute(
      principalId: invoke.principalId,
      reqId: reqId,
      action: () => handler(invoke.args, invoke),
    );
    return outcome.result;
  }

  Future<Map<String, dynamic>> _runDeduped(
    HubControlInvoke invoke,
    Future<Map<String, dynamic>> Function() action,
  ) async {
    final db = _db;
    if (db == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final reqId = invoke.reqId;
    if (reqId == null || reqId.isEmpty) {
      return _guardTaskAsync(action);
    }
    final rows = db.raw.select(
      'SELECT result_json FROM command_dedupe '
      'WHERE principal_id = ? AND req_id = ?',
      <Object?>[invoke.principalId, reqId],
    );
    if (rows.isNotEmpty) {
      final raw = rows.first['result_json'] as String;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } on FormatException {
        // 损坏缓存按未命中处理。
      }
    }
    final result = await _guardTaskAsync(action);
    db.transaction(() {
      db.raw.execute(
        'INSERT OR REPLACE INTO command_dedupe '
        '(principal_id, req_id, result_json, created_at) VALUES (?, ?, ?, ?)',
        <Object?>[invoke.principalId, reqId, jsonEncode(result), _nowMs()],
      );
    });
    return result;
  }

  T _guardTask<T>(T Function() action) {
    try {
      return action();
    } on HubControlException {
      rethrow;
    } on HubTaskException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'not_found' => 404,
          'invalid_state' => 409,
          _ => 400,
        },
      );
    } on HubAttachmentException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'not_found' => 404,
          'conflict' => 409,
          _ => 400,
        },
      );
    } on HubBackupException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'invalid_args' => 400,
          'backup_disabled' => 503,
          'expired' => 410,
          'not_found' => 404,
          'verify_failed' => 422,
          'restore_failed' => 422,
          'unsupported_version' => 422,
          'bad_key' => 422,
          'key_protection_unavailable' => 501,
          _ => 502,
        },
      );
    } on HubHostMigrationException catch (error) {
      throw _hostMigrationControlError(error);
    } on ArgumentError catch (error) {
      throw HubControlException('invalid_args', '${error.message}');
    }
  }

  Future<Map<String, dynamic>> _guardTaskAsync(
    Future<Map<String, dynamic>> Function() action,
  ) async {
    try {
      return await action();
    } on HubControlException {
      rethrow;
    } on HubTaskException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'not_found' => 404,
          'invalid_state' => 409,
          _ => 400,
        },
      );
    } on HubAttachmentException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'not_found' => 404,
          'conflict' => 409,
          _ => 400,
        },
      );
    } on HubBackupException catch (error) {
      throw HubControlException(
        error.code,
        error.message,
        statusCode: switch (error.code) {
          'invalid_args' => 400,
          'backup_disabled' => 503,
          'expired' => 410,
          'not_found' => 404,
          'verify_failed' => 422,
          'restore_failed' => 422,
          'unsupported_version' => 422,
          'bad_key' => 422,
          'key_protection_unavailable' => 501,
          _ => 502,
        },
      );
    } on HubHostMigrationException catch (error) {
      throw _hostMigrationControlError(error);
    } on ArgumentError catch (error) {
      throw HubControlException('invalid_args', '${error.message}');
    }
  }

  // ---- Host 迁移/交接控制命令 ----

  HubControlException _hostMigrationControlError(
    HubHostMigrationException error,
  ) {
    return HubControlException(
      error.code,
      error.message,
      statusCode: switch (error.code) {
        'invalid_args' => 400,
        'not_found' => 404,
        'target_exists' || 'target_in_use' => 409,
        'unsupported_version' ||
        'bad_passphrase' ||
        'corrupt_package' ||
        'invalid_package' ||
        'schema_too_new' ||
        'schema_mismatch' ||
        'attachment_missing' => 422,
        'import_failed' || 'export_failed' => 500,
        _ => 400,
      },
    );
  }

  Future<Map<String, dynamic>> _cmdHostExport(Map<String, dynamic> args) async {
    final db = _db;
    if (db == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final filePath = _str(args, 'filePath').isEmpty
        ? _str(args, 'path')
        : _str(args, 'filePath');
    final passphrase = _str(args, 'passphrase');
    final includeIdentity = _bool(args, 'includeIdentity');
    final result = await HubHostMigration.exportPackage(
      db: db,
      paths: paths,
      filePath: filePath,
      passphrase: passphrase,
      includeIdentity: includeIdentity,
      logger: _logger,
      clock: _clock,
    );
    _events?.emit('hub.host.exported', <String, dynamic>{
      'filePath': result['filePath'],
      'hubId': result['hubId'],
      'epoch': result['epoch'],
    });
    return result;
  }

  Future<Map<String, dynamic>> _cmdHostImport(Map<String, dynamic> args) async {
    final filePath = _str(args, 'filePath').isEmpty
        ? _str(args, 'path')
        : _str(args, 'filePath');
    final passphrase = _str(args, 'passphrase');
    final dataDir = _str(args, 'dataDir').trim();
    final force = _bool(args, 'force');
    final reuseIdentity = _bool(args, 'reuseIdentity');
    final primaryTerminalId = _str(args, 'primaryTerminalId').trim().isEmpty
        ? _str(args, 'newPrimaryTerminalId').trim()
        : _str(args, 'primaryTerminalId').trim();
    final targetDataDir = dataDir.isEmpty ? paths.dataDirectory.path : dataDir;
    final targetPaths = dataDir.isEmpty ? paths : HubPaths(targetDataDir);
    final result = await HubHostMigration.importPackage(
      filePath: filePath,
      passphrase: passphrase,
      targetPaths: targetPaths,
      force: force,
      primaryTerminalId: primaryTerminalId.isEmpty ? null : primaryTerminalId,
      reuseIdentity: reuseIdentity,
      logger: _logger,
      clock: _clock,
    );
    _events?.emit('hub.host.imported', <String, dynamic>{
      'dataDirectory': result['dataDirectory'],
      'hubId': result['hubId'],
      'epoch': result['epoch'],
    });
    return result;
  }

  Map<String, dynamic> _cmdHostHandoff(Map<String, dynamic> args) {
    final db = _db;
    if (db == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final migratedTo = _str(args, 'migratedTo');
    final note = _str(args, 'note');
    final state = HubHostHandoff.enter(
      db,
      nowMs: _nowMs(),
      migratedTo: migratedTo.isEmpty ? _str(args, 'target') : migratedTo,
      note: note.isEmpty ? _str(args, 'reason') : note,
    );
    _handoffActive = true;
    final relay = _relayConnector;
    final lanInbound = _lanInboundServer;
    final lanConnector = _lanConnector;
    _relayConnector = null;
    _lanInboundServer = null;
    _lanConnector = null;
    final peers = <String>[
      for (final peer
          in _linkManager?.peerSnapshots() ?? const <Map<String, dynamic>>[])
        '${peer['peerId'] ?? ''}',
    ]..removeWhere((id) => id.isEmpty);
    unawaited(() async {
      try {
        await relay?.close();
      } on Object catch (error) {
        _logger?.warn('HubHost', '交接时关闭中继失败：$error');
      }
      try {
        await lanInbound?.stop();
      } on Object catch (error) {
        _logger?.warn('HubHost', '交接时停止客户端入站监听失败：$error');
      }
      try {
        await lanConnector?.stop();
      } on Object catch (error) {
        _logger?.warn('HubHost', '交接时停止 LAN 发现失败：$error');
      }
      for (final peerId in peers) {
        try {
          await _linkManager?.removePeer(peerId);
        } on Object {
          // 已断开的链路忽略。
        }
      }
    }());
    _logger?.info(
      'HubHost',
      '进入只读交接状态 migratedTo=${state['migratedTo']} epoch=${_identity?.epoch ?? 1}',
    );
    _events?.emit('hub.handoff', state);
    return <String, dynamic>{
      'ok': true,
      'handoff': state,
      'transportsStopped': true,
    };
  }

  Map<String, dynamic> _cmdHostHandoffCancel() {
    final db = _db;
    if (db == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final state = HubHostHandoff.cancel(db);
    _handoffActive = false;
    _logger?.info('HubHost', '取消只读交接状态（传输需重启 daemon 恢复）');
    _events?.emit('hub.handoff', state);
    return <String, dynamic>{
      'ok': true,
      'cancelled': true,
      'handoff': state,
      'restartRequired': true,
    };
  }

  Future<Map<String, dynamic>> _cmdHostVerify(Map<String, dynamic> args) async {
    final filePath = _str(args, 'filePath').isEmpty
        ? _str(args, 'path')
        : _str(args, 'filePath');
    final passphrase = _str(args, 'passphrase');
    return HubHostMigration.verifyPackage(
      filePath: filePath,
      passphrase: passphrase.isEmpty ? null : passphrase,
    );
  }

  // ---- 可选加密备份控制命令（默认关闭；关闭时只有 status 可用） ----

  Map<String, dynamic> _cmdBackupStatus() {
    final backup = status()['backup'];
    if (backup is Map) {
      return Map<String, dynamic>.from(backup);
    }
    return <String, dynamic>{
      'enabled': false,
      'cloudReachable': false,
      'outboxPending': 0,
      'lastAckAt': null,
    };
  }

  HubBackupService _requireBackupService() {
    final service = _backupService;
    if (service == null) {
      throw HubBackupException(
        'backup_disabled',
        '可选加密备份未启用（默认关闭；serve 需 --backup-enabled）',
        statusCode: 503,
      );
    }
    return service;
  }

  Future<Map<String, dynamic>> _cmdBackupRun(Map<String, dynamic> args) async {
    final service = _requireBackupService();
    final upload = args.containsKey('upload') ? _bool(args, 'upload') : true;
    return service.runOnce(upload: upload);
  }

  Future<Map<String, dynamic>> _cmdBackupPush() async {
    final service = _requireBackupService();
    final result = await service.pushPending();
    return <String, dynamic>{...result, 'status': service.statusJson()};
  }

  Future<Map<String, dynamic>> _cmdBackupVerify(
    Map<String, dynamic> args,
  ) async {
    final service = _requireBackupService();
    final source = _str(args, 'source');
    final exportPath = _str(args, 'exportPath');
    return service.verify(
      source: source.isEmpty ? 'outbox' : source,
      exportPath: exportPath.isEmpty ? null : exportPath,
    );
  }

  Future<Map<String, dynamic>> _cmdBackupRestore(
    Map<String, dynamic> args,
  ) async {
    final service = _requireBackupService();
    final source = _str(args, 'source');
    final targetPath = _str(args, 'targetPath');
    final hubId = _str(args, 'hubId');
    final token = _str(args, 'token');
    final conflictPolicy = _str(args, 'conflictPolicy');
    final dryRun = args.containsKey('dryRun') ? _bool(args, 'dryRun') : false;
    return service.restore(
      source: source.isEmpty ? 'outbox' : source,
      dryRun: dryRun,
      targetPath: targetPath.isEmpty ? null : targetPath,
      hubId: hubId.isEmpty ? null : hubId,
      token: token.isEmpty ? null : token,
      conflictPolicy: conflictPolicy.isEmpty ? 'monotonic_rev' : conflictPolicy,
    );
  }

  Future<Map<String, dynamic>> _cmdBackupRestoreAttachments(
    Map<String, dynamic> args,
  ) async {
    final service = _requireBackupService();
    final source = _str(args, 'source');
    final hubId = _str(args, 'hubId');
    final token = _str(args, 'token');
    final dryRun = args.containsKey('dryRun') ? _bool(args, 'dryRun') : false;
    return service.restoreAttachments(
      source: source.isEmpty ? 'cloud' : source,
      dryRun: dryRun,
      hubId: hubId.isEmpty ? null : hubId,
      token: token.isEmpty ? null : token,
    );
  }

  // ---- 配对信任 / 链路 / 任务控制命令 ----

  Map<String, dynamic> _cmdPeersList(Map<String, dynamic> args) {
    final store = _peerStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final includeRevoked = _bool(args, 'includeRevoked');
    return <String, dynamic>{
      'peers': <Map<String, dynamic>>[
        for (final peer in store.list(includeRevoked: includeRevoked))
          peer.toJson(),
      ],
    };
  }

  Map<String, dynamic> _cmdPeersPair(Map<String, dynamic> args) {
    final store = _peerStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final peerId = _str(args, 'peerId');
    final kind = _str(args, 'kind');
    final publicKey = _str(args, 'publicKey');
    if (peerId.isEmpty || kind.isEmpty || publicKey.isEmpty) {
      throw const HubControlException(
        'invalid_args',
        '配对需要 peerId / kind / publicKey',
      );
    }
    final peer = store.pair(
      peerId: peerId,
      kind: kind,
      publicKey: publicKey,
      keyId: _str(args, 'keyId'),
      name: _str(args, 'name'),
      platform: _str(args, 'platform'),
      profile: _map(args['profile']) ?? const <String, dynamic>{},
    );
    return <String, dynamic>{'peer': peer.toJson()};
  }

  Future<Map<String, dynamic>> _cmdPeersRevoke(
    Map<String, dynamic> args,
  ) async {
    final store = _peerStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final peerId = _str(args, 'peerId');
    if (peerId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 peerId');
    }
    final revoked = store.revoke(peerId);
    if (revoked) {
      await _linkManager?.removePeer(peerId);
    }
    return <String, dynamic>{'revoked': revoked};
  }

  Future<Map<String, dynamic>> _cmdPeersRemove(
    Map<String, dynamic> args,
  ) async {
    final store = _peerStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    final peerId = _str(args, 'peerId');
    if (peerId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 peerId');
    }
    final removed = store.remove(peerId);
    if (removed) {
      await _linkManager?.removePeer(peerId);
    }
    return <String, dynamic>{'removed': removed};
  }

  HubSatelliteStore _requireSatelliteStore() {
    final store = _satelliteStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    return store;
  }

  Map<String, dynamic> _cmdSatellitesList(Map<String, dynamic> args) {
    final store = _requireSatelliteStore();
    final includeRevoked = _bool(args, 'includeRevoked');
    final peers = _peerStore;
    final devices = _deviceStore;
    final links = _linkManager;
    final rows = <Map<String, dynamic>>[];
    for (final satellite in store.list()) {
      final deviceId = (satellite.deviceId ?? '').trim();
      final peer = deviceId.isEmpty ? null : peers?.find(deviceId);
      final revoked = peer?.revoked ?? false;
      if (revoked && !includeRevoked) {
        continue;
      }
      final online =
          deviceId.isNotEmpty && (links?.isOnline(deviceId) ?? false);
      final transports = deviceId.isEmpty
          ? const <HubLinkTransport>[]
          : (links?.transportsFor(deviceId) ?? const <HubLinkTransport>[]);
      final device = deviceId.isEmpty
          ? null
          : devices?.findByTerminalId(deviceId);
      final String state;
      if (revoked) {
        state = 'revoked';
      } else if (deviceId.isEmpty) {
        state = satellite.joinUsedAt == null
            ? 'pending_install'
            : 'pending_join';
      } else {
        state = online ? 'online' : 'offline';
      }
      rows.add(<String, dynamic>{
        ...satellite.toJson(),
        'name': device?.name ?? peer?.name ?? satellite.label,
        'version': device?.version ?? '',
        'state': state,
        'online': online,
        'revoked': revoked,
        'transports': <String>[for (final t in transports) t.name],
        'pairedAt': peer?.pairedAtMs,
        'lastSeenAt': peer?.lastSeenAtMs,
      });
    }
    return <String, dynamic>{'satellites': rows};
  }

  Map<String, dynamic> _cmdSatellitesCreate(Map<String, dynamic> args) {
    final store = _requireSatelliteStore();
    final label = _str(args, 'label');
    final platform = _str(args, 'platform');
    if (label.isEmpty || platform.isEmpty) {
      throw const HubControlException(
        'invalid_args',
        '新增分身需要 label / platform',
      );
    }
    final approvalMode = _str(args, 'approvalMode');
    final created = store.create(
      label: label,
      platform: platform,
      arch: _str(args, 'arch'),
      approvalMode: approvalMode.isEmpty ? 'confirm' : approvalMode,
      allowWriteAuto: _bool(args, 'allowWriteAuto'),
      allowMediumAuto: _bool(args, 'allowMediumAuto'),
    );
    return <String, dynamic>{
      'satellite': created.satellite.toJson(),
      'joinCode': created.joinCode,
      'joinExpiresAt': created.satellite.joinExpiresAt,
    };
  }

  Map<String, dynamic> _cmdSatellitesUpdate(Map<String, dynamic> args) {
    final store = _requireSatelliteStore();
    final id = _str(args, 'id');
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少分身 id');
    }
    final updated = store.update(
      id: id,
      label: args.containsKey('label') ? _str(args, 'label') : null,
      platform: args.containsKey('platform') ? _str(args, 'platform') : null,
      arch: args.containsKey('arch') ? _str(args, 'arch') : null,
      approvalMode: args.containsKey('approvalMode')
          ? _str(args, 'approvalMode')
          : null,
      allowWriteAuto: args.containsKey('allowWriteAuto')
          ? _bool(args, 'allowWriteAuto')
          : null,
      allowMediumAuto: args.containsKey('allowMediumAuto')
          ? _bool(args, 'allowMediumAuto')
          : null,
    );
    if (updated == null) {
      throw HubControlException('not_found', '分身不存在：$id', statusCode: 404);
    }
    _syncDevicePolicy(updated);
    return <String, dynamic>{'satellite': updated.toJson()};
  }

  Map<String, dynamic> _cmdSatellitesRotate(Map<String, dynamic> args) {
    final store = _requireSatelliteStore();
    final id = _str(args, 'id');
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少分身 id');
    }
    final rotated = store.rotateJoinCode(id);
    if (rotated == null) {
      throw HubControlException('not_found', '分身不存在：$id', statusCode: 404);
    }
    return <String, dynamic>{
      'satellite': rotated.satellite.toJson(),
      'joinCode': rotated.joinCode,
      'joinExpiresAt': rotated.satellite.joinExpiresAt,
    };
  }

  Map<String, dynamic> _cmdSatellitesRestore(Map<String, dynamic> args) {
    final store = _requireSatelliteStore();
    final id = _str(args, 'id');
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少分身 id');
    }
    final satellite = store.findById(id);
    if (satellite == null) {
      throw HubControlException('not_found', '分身不存在：$id', statusCode: 404);
    }
    final deviceId = (satellite.deviceId ?? '').trim();
    final restored = deviceId.isEmpty
        ? false
        : (_peerStore?.restore(deviceId) ?? false);
    return <String, dynamic>{
      'restored': restored,
      'satellite': satellite.toJson(),
    };
  }

  Future<Map<String, dynamic>> _cmdSatellitesRevoke(
    Map<String, dynamic> args,
  ) async {
    final store = _requireSatelliteStore();
    final id = _str(args, 'id');
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少分身 id');
    }
    final satellite = store.findById(id);
    if (satellite == null) {
      throw HubControlException('not_found', '分身不存在：$id', statusCode: 404);
    }
    final deviceId = (satellite.deviceId ?? '').trim();
    final revoked = deviceId.isEmpty
        ? false
        : (_peerStore?.revoke(deviceId) ?? false);
    if (revoked && deviceId.isNotEmpty) {
      await _linkManager?.removePeer(deviceId);
    }
    return <String, dynamic>{'revoked': revoked, 'id': satellite.id};
  }

  Future<Map<String, dynamic>> _cmdSatellitesRemove(
    Map<String, dynamic> args,
  ) async {
    final store = _requireSatelliteStore();
    final id = _str(args, 'id');
    if (id.isEmpty) {
      throw const HubControlException('invalid_args', '缺少分身 id');
    }
    final satellite = store.findById(id);
    if (satellite == null) {
      throw HubControlException('not_found', '分身不存在：$id', statusCode: 404);
    }
    final deviceId = (satellite.deviceId ?? '').trim();
    final removed = store.remove(id);
    if (deviceId.isNotEmpty) {
      final peerStore = _peerStore;
      if (peerStore != null) {
        peerStore.remove(deviceId);
      }
      final deviceStore = _deviceStore;
      final device = deviceStore?.findByTerminalId(deviceId);
      if (device != null) {
        deviceStore?.removeDevice(device.botId);
      }
      await _linkManager?.removePeer(deviceId);
    }
    return <String, dynamic>{'removed': removed};
  }

  void _syncDevicePolicy(HubSatellite satellite) {
    final deviceId = (satellite.deviceId ?? '').trim();
    if (deviceId.isEmpty) {
      return;
    }
    final deviceStore = _deviceStore;
    final device = deviceStore?.findByTerminalId(deviceId);
    if (deviceStore == null || device == null) {
      return;
    }
    deviceStore.upsertDevice(
      botId: device.botId,
      terminalId: device.terminalId,
      name: device.name,
      slotId: device.slotId.isEmpty ? satellite.id : device.slotId,
      platform: device.platform,
      kind: device.kind,
      version: device.version,
      capabilities: device.capabilities,
      writeCapabilities: device.writeCapabilities,
      capabilitySpecs: device.capabilitySpecs,
      apps: device.apps,
      approvalMode: satellite.approvalMode,
      allowWriteAuto: satellite.allowWriteAuto,
      allowMediumAuto: satellite.allowMediumAuto,
      runtimePolicy: device.runtimePolicy,
      dialogDefaultEngine: device.dialogDefaultEngine,
    );
  }

  HubPairingService _requirePairingService() {
    final service = _pairingService;
    if (service == null) {
      throw const HubControlException(
        'pairing_unavailable',
        '未配置一次性配对码会合端点（启动 Hub 时传 --pair-api-url / --pair-api-token）',
      );
    }
    return service;
  }

  Future<Map<String, dynamic>> _cmdPairCode(Map<String, dynamic> args) async {
    final service = _requirePairingService();
    final hubName = _str(args, 'hubName');
    try {
      final session = await service.createCode(
        hubName: hubName.trim().isEmpty ? null : hubName.trim(),
      );
      return session.toJson();
    } on HubPairingException catch (error) {
      throw HubControlException(error.code, error.message);
    }
  }

  Future<Map<String, dynamic>> _cmdPairStatus(Map<String, dynamic> args) async {
    final service = _requirePairingService();
    final code = _str(args, 'code');
    try {
      return await service.statusForCode(code);
    } on HubPairingException catch (error) {
      throw HubControlException(error.code, error.message);
    }
  }

  Future<Map<String, dynamic>> _cmdPairCancel() async {
    final service = _requirePairingService();
    final cancelled = service.cancel();
    return <String, dynamic>{'cancelled': cancelled};
  }

  Map<String, dynamic> _cmdLinkStatus() => <String, dynamic>{
    'peers': _linkManager?.peerSnapshots() ?? <Map<String, dynamic>>[],
  };

  HubTaskEngine _requireTaskEngine() {
    final engine = _taskEngine;
    if (engine == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    return engine;
  }

  Future<Map<String, dynamic>> _cmdTaskSubmit(Map<String, dynamic> args) async {
    final engine = _requireTaskEngine();
    final review = HubTaskReview.fromFrame(
      _map(args['review']) ?? const <String, dynamic>{},
    );
    final request = HubTaskSubmitRequest(
      botId: _str(args, 'botId'),
      botName: _str(args, 'botName'),
      ownerTerminalId: _str(args, 'ownerTerminalId'),
      capabilities: _stringSet(args['capabilities']),
      writeCapabilities: _stringSet(args['writeCapabilities']),
      approvalMode: parseHubTaskApprovalMode(args['approvalMode']),
      allowWriteAuto: _bool(args, 'allowWriteAuto'),
      allowMediumAuto: _bool(args, 'allowMediumAuto'),
      actionId: _str(args, 'actionId'),
      args: _map(args['args']) ?? const <String, dynamic>{},
      script: _str(args, 'script'),
      instruction: _str(args, 'instruction'),
      requesterId: _str(args, 'requesterId'),
      triggerMessageId: _str(args, 'triggerMessageId'),
      topicId: _str(args, 'topicId'),
      projectId: _str(args, 'projectId'),
      scopeType: _str(args, 'scopeType'),
      scopeId: _str(args, 'scopeId'),
      appSessionId: _str(args, 'appSessionId'),
      appId: _str(args, 'appId'),
      attachments: _mapList(args['attachments']),
      review: review,
      userConfirmed: args['userConfirmed'],
    );
    final task = await engine.submitTask(request);
    return <String, dynamic>{'task': task.toJson()};
  }

  Future<Map<String, dynamic>> _cmdTaskApprove(
    Map<String, dynamic> args,
  ) async {
    final engine = _requireTaskEngine();
    final taskId = _str(args, 'taskId');
    if (taskId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 taskId');
    }
    final rawOverride = args['isWriteOverride'];
    final task = await engine.resolveApproval(
      taskId: taskId,
      approved: _bool(args, 'approved'),
      resolvedBy: _str(args, 'resolvedBy'),
      isWriteOverride: rawOverride is bool ? rawOverride : null,
    );
    return <String, dynamic>{'task': task.toJson()};
  }

  Future<Map<String, dynamic>> _cmdTaskCancel(Map<String, dynamic> args) async {
    final engine = _requireTaskEngine();
    final taskId = _str(args, 'taskId');
    if (taskId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 taskId');
    }
    final task = await engine.cancelTask(taskId, byId: _str(args, 'byId'));
    if (task == null) {
      throw HubControlException('not_found', '任务不存在：$taskId', statusCode: 404);
    }
    return <String, dynamic>{'task': task.toJson()};
  }

  Map<String, dynamic> _cmdTaskList(Map<String, dynamic> args) {
    final engine = _requireTaskEngine();
    final rawStatuses = args['statuses'];
    final statuses = rawStatuses is List ? _stringList(rawStatuses) : null;
    final tasks = engine.store.listTasks(
      botId: _str(args, 'botId'),
      statuses: statuses,
      limit: _int(args, 'limit', fallback: 50),
    );
    return <String, dynamic>{
      'tasks': <Map<String, dynamic>>[for (final task in tasks) task.toJson()],
    };
  }

  Map<String, dynamic> _cmdTaskGet(Map<String, dynamic> args) {
    final engine = _requireTaskEngine();
    final taskId = _str(args, 'taskId');
    if (taskId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 taskId');
    }
    final task = engine.store.getTask(taskId);
    if (task == null) {
      throw HubControlException('not_found', '任务不存在：$taskId', statusCode: 404);
    }
    return <String, dynamic>{
      'task': task.toJson(),
      'events': <Map<String, dynamic>>[
        for (final event in engine.store.listEvents(taskId, limit: 500))
          event.toJson(),
      ],
    };
  }

  Map<String, dynamic> _cmdTaskEvents(Map<String, dynamic> args) {
    final engine = _requireTaskEngine();
    final taskId = _str(args, 'taskId');
    if (taskId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 taskId');
    }
    final events = engine.store.listEvents(
      taskId,
      afterSeq: _int(args, 'afterSeq'),
      limit: _int(args, 'limit', fallback: 200),
    );
    return <String, dynamic>{
      'events': <Map<String, dynamic>>[for (final e in events) e.toJson()],
    };
  }

  Map<String, dynamic> _cmdTaskConfirmPending(Map<String, dynamic> args) {
    final engine = _requireTaskEngine();
    return <String, dynamic>{
      'confirmations': <Map<String, dynamic>>[
        for (final item in engine.store.listPendingConfirmations(
          botId: _str(args, 'botId'),
        ))
          item.toJson(),
      ],
    };
  }

  Future<Map<String, dynamic>> _cmdTaskConfirmResolve(
    Map<String, dynamic> args,
  ) async {
    final engine = _requireTaskEngine();
    final botId = _str(args, 'botId');
    final confirmId = _str(args, 'confirmId');
    if (botId.isEmpty || confirmId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 botId 或 confirmId');
    }
    final confirmation = await engine.resolveConfirmation(
      botId: botId,
      confirmId: confirmId,
      approved: _bool(args, 'approved'),
      resolvedBy: _str(args, 'resolvedBy'),
    );
    if (confirmation == null) {
      throw HubControlException(
        'not_found',
        '确认卡不存在：$confirmId',
        statusCode: 404,
      );
    }
    return <String, dynamic>{'confirmation': confirmation.toJson()};
  }

  Future<Map<String, dynamic>> _cmdTaskInteractionResolve(
    Map<String, dynamic> args,
  ) async {
    final engine = _requireTaskEngine();
    final taskId = _str(args, 'taskId');
    final interactionId = _str(args, 'interactionId');
    if (taskId.isEmpty || interactionId.isEmpty) {
      throw const HubControlException(
        'invalid_args',
        '缺少 taskId 或 interactionId',
      );
    }
    final interaction = await engine.resolveInteraction(
      taskId: taskId,
      interactionId: interactionId,
      answer: _str(args, 'answer'),
      resolvedBy: _str(args, 'resolvedBy'),
    );
    if (interaction == null) {
      throw HubControlException(
        'not_found',
        '交互不存在：$interactionId',
        statusCode: 404,
      );
    }
    return <String, dynamic>{'interaction': interaction};
  }

  Map<String, dynamic> _cmdTaskSweep() {
    final engine = _requireTaskEngine();
    return engine.sweepExpired().toJson();
  }

  Future<Map<String, dynamic>> _cmdTaskRedispatch(
    Map<String, dynamic> args,
  ) async {
    final engine = _requireTaskEngine();
    final peerId = _str(args, 'peerId');
    if (peerId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 peerId');
    }
    final count = await engine.redispatchPeer(peerId);
    return <String, dynamic>{'count': count};
  }

  HubRunEngine _requireRunEngine() {
    final engine = _runEngine;
    if (engine == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    return engine;
  }

  Future<Map<String, dynamic>> _cmdRunStart(Map<String, dynamic> args) async {
    final engine = _requireRunEngine();
    final rawSteps = args['steps'];
    final steps = <HubRunStepSpec>[];
    if (rawSteps is List) {
      for (final item in rawSteps) {
        if (item is! Map) {
          continue;
        }
        final map = Map<String, dynamic>.from(item);
        final actionId = _str(map, 'actionId').trim();
        if (actionId.isEmpty) {
          throw const HubControlException('invalid_args', '步骤缺少 actionId');
        }
        steps.add(
          HubRunStepSpec(
            actionId: actionId,
            instruction: _str(map, 'instruction'),
            args: _map(map['args']) ?? const <String, dynamic>{},
            botId: _str(map, 'botId'),
            botName: _str(map, 'botName'),
            ownerTerminalId: _str(map, 'ownerTerminalId'),
            capabilities: map['capabilities'] is List
                ? _stringSet(map['capabilities'])
                : null,
            writeCapabilities: map['writeCapabilities'] is List
                ? _stringSet(map['writeCapabilities'])
                : null,
            approvalMode: map['approvalMode'] == null
                ? null
                : parseHubTaskApprovalMode(map['approvalMode']),
            allowWriteAuto: map['allowWriteAuto'] is bool
                ? map['allowWriteAuto'] as bool
                : null,
            allowMediumAuto: map['allowMediumAuto'] is bool
                ? map['allowMediumAuto'] as bool
                : null,
            script: _str(map, 'script'),
            appSessionId: _str(map, 'appSessionId'),
            appId: _str(map, 'appId'),
          ),
        );
      }
    }
    if (steps.isEmpty) {
      throw const HubControlException('invalid_args', '缺少有效步骤 steps');
    }
    final runId = _str(args, 'runId');
    final ttlMs = _int(args, 'ttlMs');
    final expiresAtRaw = args['expiresAt'];
    final run = await engine.startRun(
      runId: runId.isEmpty ? null : runId,
      botId: _str(args, 'botId'),
      botName: _str(args, 'botName'),
      ownerTerminalId: _str(args, 'ownerTerminalId'),
      requesterId: _str(args, 'requesterId'),
      topicId: _str(args, 'topicId'),
      triggerMessageId: _str(args, 'triggerMessageId'),
      instruction: _str(args, 'instruction'),
      projectId: _str(args, 'projectId'),
      steps: steps,
      expiresAtMs: expiresAtRaw is num ? expiresAtRaw.toInt() : null,
      ttl: ttlMs > 0 ? Duration(milliseconds: ttlMs) : null,
    );
    if (run == null) {
      throw HubControlException('not_found', '运行不存在：$runId', statusCode: 404);
    }
    final runStore = engine.runs;
    return <String, dynamic>{
      'run': run.toJson(),
      'steps': <Map<String, dynamic>>[
        for (final step in runStore.listSteps(run.runId)) step.toJson(),
      ],
    };
  }

  Map<String, dynamic> _cmdRunGet(Map<String, dynamic> args) {
    final engine = _requireRunEngine();
    final runId = _str(args, 'runId');
    if (runId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 runId');
    }
    final run = engine.runs.getRun(runId);
    if (run == null) {
      throw HubControlException('not_found', '运行不存在：$runId', statusCode: 404);
    }
    return <String, dynamic>{
      'run': run.toJson(),
      'steps': <Map<String, dynamic>>[
        for (final step in engine.runs.listSteps(runId)) step.toJson(),
      ],
    };
  }

  Map<String, dynamic> _cmdRunList(Map<String, dynamic> args) {
    final engine = _requireRunEngine();
    final rawStatus = _str(args, 'status').trim();
    final limit = _int(args, 'limit', fallback: 50);
    final runs = engine.runs
        .listRuns(limit: limit)
        .where((run) => rawStatus.isEmpty || run.status == rawStatus)
        .toList();
    return <String, dynamic>{
      'runs': <Map<String, dynamic>>[for (final run in runs) run.toJson()],
    };
  }

  Future<Map<String, dynamic>> _cmdRunCancel(Map<String, dynamic> args) async {
    final engine = _requireRunEngine();
    final runId = _str(args, 'runId');
    if (runId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 runId');
    }
    final run = await engine.cancelRun(runId, byId: _str(args, 'byId'));
    if (run == null) {
      throw HubControlException('not_found', '运行不存在：$runId', statusCode: 404);
    }
    return <String, dynamic>{'run': run.toJson()};
  }

  Map<String, dynamic> _cmdRunSweep() {
    final engine = _requireRunEngine();
    return engine.sweepExpired().toJson();
  }

  HubDeviceStore _requireDeviceStore() {
    final store = _deviceStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    return store;
  }

  Map<String, dynamic> _cmdDevicesList() {
    final store = _requireDeviceStore();
    final links = _linkManager;
    return <String, dynamic>{
      'devices': <Map<String, dynamic>>[
        for (final device in store.listDevices())
          device.toStatusJson(
            online: links?.isOnline(device.terminalId) ?? false,
            transports: <String>[
              for (final transport
                  in links?.transportsFor(device.terminalId) ??
                      const <HubLinkTransport>[])
                transport.name,
            ],
          ),
      ],
    };
  }

  Map<String, dynamic> _cmdDeviceUpsert(Map<String, dynamic> args) {
    final store = _requireDeviceStore();
    final botId = _str(args, 'botId');
    final terminalId = _str(args, 'terminalId');
    final name = _str(args, 'name');
    if (terminalId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 terminalId');
    }
    final rawSpecs = args['capabilitySpecs'];
    final rawApps = args['apps'];
    final device = store.upsertDevice(
      botId: botId.isEmpty ? 'bot_$terminalId' : botId,
      terminalId: terminalId,
      name: name.isEmpty ? terminalId : name,
      slotId: _str(args, 'slotId'),
      platform: _str(args, 'platform'),
      kind: _str(args, 'kind', fallback: 'satellite'),
      version: _str(args, 'version'),
      capabilities: _stringList(args['capabilities']),
      writeCapabilities: _stringList(args['writeCapabilities']),
      capabilitySpecs: rawSpecs is List
          ? List<dynamic>.of(rawSpecs)
          : const <dynamic>[],
      apps: rawApps is List ? List<dynamic>.of(rawApps) : const <dynamic>[],
      approvalMode: _str(args, 'approvalMode', fallback: 'confirm'),
      allowWriteAuto: _bool(args, 'allowWriteAuto'),
      allowMediumAuto: _bool(args, 'allowMediumAuto'),
      runtimePolicy: _map(args['runtimePolicy']) ?? const <String, dynamic>{},
      dialogDefaultEngine: _str(args, 'dialogDefaultEngine'),
      lastSeenAtMs: args['lastSeenAt'] is num
          ? (args['lastSeenAt'] as num).toInt()
          : null,
    );
    return <String, dynamic>{'device': device.toJson()};
  }

  Map<String, dynamic> _cmdDeviceRemove(Map<String, dynamic> args) {
    final store = _requireDeviceStore();
    final botId = _str(args, 'botId');
    if (botId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 botId');
    }
    return <String, dynamic>{'removed': store.removeDevice(botId)};
  }

  HubAttachmentStore _requireAttachmentStore() {
    final store = _attachmentStore;
    if (store == null) {
      throw const HubControlException(
        'not_running',
        '主终端服务正在停止',
        statusCode: 503,
      );
    }
    return store;
  }

  HubBlobStagingClient _requireBlobStagingClient() {
    final client = _blobStagingClient;
    if (client == null) {
      throw const HubControlException(
        'staging_disabled',
        'R2 临时加密投递未启用（需 --blob-stage-url 配置端点）',
        statusCode: 503,
      );
    }
    return client;
  }

  HubControlException _stagingControlError(HubBlobStagingException error) {
    final status = switch (error.code) {
      'not_found' => 404,
      'expired' => 410,
      'consumed' => 410,
      'invalid_args' || 'size_mismatch' || 'binding_mismatch' => 400,
      _ => 502,
    };
    return HubControlException(error.code, error.message, statusCode: status);
  }

  Future<Map<String, dynamic>> _cmdAttachmentPut(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final rawData = _str(args, 'data');
    if (rawData.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 data（base64）');
    }
    final List<int> bytes;
    try {
      bytes = base64Decode(rawData);
    } on FormatException {
      throw const HubControlException('invalid_args', 'data 不是合法 base64');
    }
    final attachment = await store.putBytes(
      bytes,
      mime: _str(args, 'mime'),
      name: _str(args, 'name'),
      source: _str(args, 'source'),
    );
    return <String, dynamic>{'attachment': attachment.toJson()};
  }

  Map<String, dynamic> _cmdAttachmentList(Map<String, dynamic> args) {
    final store = _requireAttachmentStore();
    final items = store.listAttachments(
      limit: _int(args, 'limit', fallback: 100),
    );
    return <String, dynamic>{
      'attachments': <Map<String, dynamic>>[
        for (final item in items) item.toJson(),
      ],
    };
  }

  Map<String, dynamic> _cmdAttachmentGet(Map<String, dynamic> args) {
    final store = _requireAttachmentStore();
    final rawId = _str(args, 'attachmentId').isEmpty
        ? _str(args, 'id')
        : _str(args, 'attachmentId');
    if (rawId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 attachmentId');
    }
    final attachment = store.getById(rawId);
    if (attachment == null) {
      throw HubControlException('not_found', '附件不存在：$rawId', statusCode: 404);
    }
    final file = store.fileOf(attachment);
    if (file == null) {
      throw HubControlException('not_found', '附件字节已丢失：$rawId', statusCode: 404);
    }
    return <String, dynamic>{
      'attachment': attachment.toJson(),
      'data': base64Encode(file.readAsBytesSync()),
    };
  }

  // ---- R2 临时加密投递（方案 A，可选配置；LAN/relay 分块不受影响） ----

  /// Hub 侧把本地附件加密暂存到 R2，返回 ticket（给接收端）与端侧密钥。
  Future<Map<String, dynamic>> _cmdAttachmentStageDownload(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final client = _requireBlobStagingClient();
    final attachmentId = _str(args, 'attachmentId').isEmpty
        ? _str(args, 'id')
        : _str(args, 'attachmentId');
    if (attachmentId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 attachmentId');
    }
    var hubId = _str(args, 'hubId');
    if (hubId.isEmpty) {
      hubId = _identity?.hubId ?? '';
    }
    if (hubId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 hubId');
    }
    List<int>? key;
    final rawKey = _str(args, 'key');
    if (rawKey.isNotEmpty) {
      try {
        key = base64Decode(rawKey);
      } on FormatException {
        throw const HubControlException('invalid_args', 'key 不是合法 base64');
      }
      if (key.length != HubBlobStagingCrypto.keyBytes) {
        throw const HubControlException(
          'invalid_args',
          'key 必须是 ${HubBlobStagingCrypto.keyBytes} 字节',
        );
      }
    }
    final ttlRaw = args['ttlSeconds'];
    final ttlSeconds = ttlRaw is num && ttlRaw > 0 ? ttlRaw.toInt() : null;
    try {
      final offer = await client.stageAttachmentDownloadFromStore(
        store: store,
        attachmentId: attachmentId,
        hubId: hubId,
        key: key,
        ttlSeconds: ttlSeconds,
      );
      return <String, dynamic>{
        'ticket': offer.ticket.toJson(),
        'key': offer.keyBase64,
        'attachmentId': offer.attachmentId,
        'sha256': offer.sha256,
        'size': offer.size,
        'cipherSize': offer.cipherSize,
      };
    } on HubBlobStagingException catch (error) {
      throw _stagingControlError(error);
    }
  }

  /// Hub 侧取回对端上传到 `put` ticket 的密文，解密校验后写入本地附件仓。
  Future<Map<String, dynamic>> _cmdAttachmentStageUpload(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final client = _requireBlobStagingClient();
    final rawKey = _str(args, 'key');
    if (rawKey.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 key（base64）');
    }
    final List<int> key;
    try {
      key = base64Decode(rawKey);
    } on FormatException {
      throw const HubControlException('invalid_args', 'key 不是合法 base64');
    }
    if (key.length != HubBlobStagingCrypto.keyBytes) {
      throw const HubControlException(
        'invalid_args',
        'key 必须是 ${HubBlobStagingCrypto.keyBytes} 字节',
      );
    }
    final rawTicket = args['ticket'];
    Map<String, dynamic> ticketMap;
    if (rawTicket is Map) {
      ticketMap = Map<String, dynamic>.from(rawTicket);
    } else if (rawTicket is String && rawTicket.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawTicket);
        if (decoded is! Map) {
          throw const FormatException('not map');
        }
        ticketMap = Map<String, dynamic>.from(decoded);
      } on Object {
        throw const HubControlException('invalid_args', 'ticket 不是合法 JSON 对象');
      }
    } else {
      throw const HubControlException('invalid_args', '缺少 ticket 对象');
    }
    final HubBlobStagingTicket ticket;
    try {
      ticket = HubBlobStagingTicket.fromJson(ticketMap);
    } on HubBlobStagingException catch (error) {
      throw _stagingControlError(error);
    }
    try {
      final attachment = await client.fetchStagedUploadToStore(
        store: store,
        ticket: ticket,
        key: key,
        mime: _str(args, 'mime'),
        name: _str(args, 'name'),
        source: _str(args, 'source', fallback: 'staging:r2'),
      );
      return <String, dynamic>{'attachment': attachment.toJson()};
    } on HubBlobStagingException catch (error) {
      throw _stagingControlError(error);
    }
  }

  // ---- 附件分块控制命令（桌面客户端经回环端点分块上传/下载） ----

  Map<String, dynamic> _cmdAttachmentBlobPutBegin(Map<String, dynamic> args) {
    final store = _requireAttachmentStore();
    final rawBlobId = _str(args, 'blobId');
    final rawSize = args['size'];
    if (rawBlobId.isEmpty || rawSize is! int) {
      throw const HubControlException(
        'invalid_args',
        'blob_put_begin 需要 blobId 与 size',
      );
    }
    final chunkSize = args['chunkSize'] is num
        ? (args['chunkSize'] as num).toInt()
        : kHubBlobChunkSize;
    store.beginUpload(sha256: rawBlobId, size: rawSize, chunkSize: chunkSize);
    final blobId = rawBlobId.trim().toLowerCase();
    _blobUploadMeta[blobId] = <String, String>{
      'name': _str(args, 'name'),
      'mime': _str(args, 'mime'),
      'source': _str(args, 'source'),
    };
    return <String, dynamic>{
      'blobId': blobId,
      'size': rawSize,
      'chunkSize': chunkSize,
      'index': 0,
    };
  }

  Future<Map<String, dynamic>> _cmdAttachmentBlobPutChunk(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final blobId = _str(args, 'blobId').toLowerCase();
    final index = args['index'] is num ? (args['index'] as num).toInt() : -1;
    final rawData = _str(args, 'data');
    if (blobId.isEmpty || index < 0 || rawData.isEmpty) {
      throw const HubControlException(
        'invalid_args',
        'blob_put_chunk 需要 blobId、index 与 data',
      );
    }
    final List<int> bytes;
    try {
      bytes = base64Decode(rawData);
    } on FormatException {
      throw const HubControlException('invalid_args', 'data 不是合法 base64');
    }
    try {
      await store.putChunk(sha256: blobId, index: index, data: bytes);
    } on HubAttachmentException {
      await _abortControlUpload(store, blobId);
      rethrow;
    }
    return <String, dynamic>{
      'blobId': blobId,
      'index': index,
      'received': bytes.length,
    };
  }

  Future<Map<String, dynamic>> _cmdAttachmentBlobPutEnd(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final blobId = _str(args, 'blobId').toLowerCase();
    if (blobId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 blobId');
    }
    final meta = _blobUploadMeta[blobId] ?? const <String, String>{};
    try {
      final attachment = await store.finishUpload(
        sha256: blobId,
        mime: _str(args, 'mime').isEmpty
            ? (meta['mime'] ?? '')
            : _str(args, 'mime'),
        name: _str(args, 'name').isEmpty
            ? (meta['name'] ?? '')
            : _str(args, 'name'),
        source: _str(args, 'source').isEmpty
            ? (meta['source'] ?? '')
            : _str(args, 'source'),
      );
      _blobUploadMeta.remove(blobId);
      return <String, dynamic>{'attachment': attachment.toJson()};
    } on HubAttachmentException {
      _blobUploadMeta.remove(blobId);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _cmdAttachmentBlobPutAbort(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final blobId = _str(args, 'blobId').toLowerCase();
    if (blobId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 blobId');
    }
    _blobUploadMeta.remove(blobId);
    await store.abortUpload(blobId);
    return <String, dynamic>{'blobId': blobId, 'aborted': true};
  }

  Map<String, dynamic> _cmdAttachmentBlobGetBegin(Map<String, dynamic> args) {
    final store = _requireAttachmentStore();
    final rawId = _str(args, 'attachmentId').isEmpty
        ? _str(args, 'id')
        : _str(args, 'attachmentId');
    if (rawId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 attachmentId');
    }
    final attachment = store.getById(rawId);
    if (attachment == null) {
      throw HubControlException('not_found', '附件不存在：$rawId', statusCode: 404);
    }
    if (store.fileOf(attachment) == null) {
      throw HubControlException('not_found', '附件字节已丢失：$rawId', statusCode: 404);
    }
    final chunkSize = args['chunkSize'] is num
        ? (args['chunkSize'] as num).toInt()
        : kHubBlobChunkSize;
    if (chunkSize <= 0 || chunkSize > kHubBlobMaxChunkBytes) {
      throw const HubControlException('invalid_args', '分块大小超出范围');
    }
    final chunks = attachment.size <= 0
        ? 1
        : (attachment.size + chunkSize - 1) ~/ chunkSize;
    return <String, dynamic>{
      'attachment': attachment.toJson(),
      'blobId': attachment.sha256,
      'size': attachment.size,
      'chunkSize': chunkSize,
      'chunks': chunks,
      'name': attachment.name,
      'mime': attachment.mime,
    };
  }

  Future<Map<String, dynamic>> _cmdAttachmentBlobGetChunk(
    Map<String, dynamic> args,
  ) async {
    final store = _requireAttachmentStore();
    final rawId = _str(args, 'attachmentId').isEmpty
        ? _str(args, 'id')
        : _str(args, 'attachmentId');
    if (rawId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 attachmentId');
    }
    final index = args['index'] is num ? (args['index'] as num).toInt() : -1;
    if (index < 0) {
      throw const HubControlException('invalid_args', '缺少 index');
    }
    final chunkSize = args['chunkSize'] is num
        ? (args['chunkSize'] as num).toInt()
        : kHubBlobChunkSize;
    final chunk = await store.readChunk(rawId, index, chunkSize: chunkSize);
    return <String, dynamic>{
      'attachmentId': rawId,
      'index': chunk.index,
      'last': chunk.last,
      'data': base64Encode(chunk.data),
    };
  }

  Map<String, dynamic> _cmdAttachmentBlobGetAck(Map<String, dynamic> args) {
    final store = _requireAttachmentStore();
    final rawId = _str(args, 'attachmentId').isEmpty
        ? _str(args, 'id')
        : _str(args, 'attachmentId');
    if (rawId.isEmpty) {
      throw const HubControlException('invalid_args', '缺少 attachmentId');
    }
    return <String, dynamic>{
      'attachmentId': rawId,
      'exists': store.getById(rawId) != null,
      'ok': true,
    };
  }

  Future<void> _abortControlUpload(
    HubAttachmentStore store,
    String blobId,
  ) async {
    _blobUploadMeta.remove(blobId);
    try {
      await store.abortUpload(blobId);
    } on HubAttachmentException {
      // 摘要非法时无需清理。
    }
  }

  static String _str(
    Map<String, dynamic> args,
    String key, {
    String fallback = '',
  }) {
    final value = args[key];
    if (value is String) {
      return value.trim();
    }
    return value == null ? fallback : '$value'.trim();
  }

  static int _int(Map<String, dynamic> args, String key, {int fallback = 0}) {
    final value = args[key];
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim()) ?? fallback;
    }
    return fallback;
  }

  static bool _bool(Map<String, dynamic> args, String key) {
    final value = args[key];
    return value is bool && value;
  }

  static Map<String, dynamic>? _map(Object? raw) {
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return null;
  }

  static List<Map<String, dynamic>> _mapList(Object? raw) {
    if (raw is! List) {
      return const <Map<String, dynamic>>[];
    }
    return <Map<String, dynamic>>[
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static List<String> _stringList(Object? raw) {
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  static Set<String> _stringSet(Object? raw) => _stringList(raw).toSet();
}
