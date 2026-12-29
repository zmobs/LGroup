import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import '../storage/hub_database.dart';

Map<String, dynamic> _decodeMap(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return <String, dynamic>{};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } on FormatException {
    // 损坏的 JSON 列按空对象处理。
  }
  return <String, dynamic>{};
}

List<dynamic> _decodeList(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return const <dynamic>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) {
      return decoded;
    }
  } on FormatException {
    // 同上。
  }
  return const <dynamic>[];
}

List<String> _stringList(Object? raw) {
  return <String>[
    for (final item in _decodeList(raw))
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}

/// 主终端本地名册里的一台设备（`devices` 表，对齐旧 `device_bots` 字段）。
///
/// **不存权威 online 列**：在线状态由 `HubLinkManager` 的就绪链路运行态派生。
class HubDevice {
  const HubDevice({
    required this.botId,
    required this.slotId,
    required this.terminalId,
    required this.name,
    required this.platform,
    required this.kind,
    required this.version,
    required this.capabilities,
    required this.writeCapabilities,
    required this.capabilitySpecs,
    required this.apps,
    required this.approvalMode,
    required this.allowWriteAuto,
    required this.allowMediumAuto,
    required this.runtimePolicy,
    required this.dialogDefaultEngine,
    this.lastSeenAtMs,
    required this.createdAtMs,
  });

  final String botId;
  final String slotId;
  final String terminalId;
  final String name;
  final String platform;
  final String kind;
  final String version;
  final List<String> capabilities;
  final List<String> writeCapabilities;
  final List<dynamic> capabilitySpecs;
  final List<dynamic> apps;

  /// `confirm` / `auto` / `trust`。
  final String approvalMode;
  final bool allowWriteAuto;
  final bool allowMediumAuto;
  final Map<String, dynamic> runtimePolicy;
  final String dialogDefaultEngine;
  final int? lastSeenAtMs;
  final int createdAtMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'botId': botId,
    'slotId': slotId,
    'terminalId': terminalId,
    'name': name,
    'platform': platform,
    'kind': kind,
    'version': version,
    'capabilities': capabilities,
    'writeCapabilities': writeCapabilities,
    'capabilitySpecs': capabilitySpecs,
    'apps': apps,
    'approvalMode': approvalMode,
    'allowWriteAuto': allowWriteAuto,
    'allowMediumAuto': allowMediumAuto,
    'runtimePolicy': runtimePolicy,
    'dialogDefaultEngine': dialogDefaultEngine,
    'lastSeenAt': lastSeenAtMs,
    'createdAt': createdAtMs,
  };

  /// 投影成客户端 `ChatDeviceStatus.tryParse` 形状（附带运行态在线/链路）。
  Map<String, dynamic> toStatusJson({
    required bool online,
    required List<String> transports,
  }) => <String, dynamic>{
    'terminalId': terminalId,
    'botId': botId,
    'slotId': slotId,
    'name': name,
    'platform': platform,
    'kind': kind,
    'version': version,
    'online': online,
    'ready': online && capabilities.isNotEmpty,
    'reasons': <Object?>[
      if (!online) '未连接主终端',
      if (online && capabilities.isEmpty) '未开放任何能力',
    ],
    'capabilities': capabilities,
    'writeCapabilities': writeCapabilities,
    'capabilitySpecs': capabilitySpecs,
    'apps': apps,
    'currentTask': '',
    'lastSeenAt': lastSeenAtMs ?? 0,
    'approvalMode': approvalMode,
    'allowWriteAuto': allowWriteAuto,
    'allowMediumAuto': allowMediumAuto,
    'runtimePolicy': runtimePolicy,
    'dialogDefaultEngineEnabled':
        dialogDefaultEngine != 'false' && dialogDefaultEngine != '0',
    'transports': transports,
  };
}

/// `devices` 名册的本地读写（单写者 SQLite；变更广播 `devices.updated`）。
class HubDeviceStore {
  HubDeviceStore(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events,
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus? events;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  List<HubDevice> listDevices() {
    final rows = db.raw.select(
      'SELECT * FROM devices ORDER BY name ASC, terminal_id ASC',
    );
    return <HubDevice>[for (final row in rows) _fromRow(row)];
  }

  HubDevice? findByBotId(String botId) {
    final rows = db.raw.select(
      'SELECT * FROM devices WHERE bot_id = ?',
      <Object?>[botId.trim()],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  HubDevice? findByTerminalId(String terminalId) {
    final rows = db.raw.select(
      'SELECT * FROM devices WHERE terminal_id = ?',
      <Object?>[terminalId.trim()],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 新增或覆盖一台设备（按 `bot_id` 或 `terminal_id` 命中已有行）。
  HubDevice upsertDevice({
    required String botId,
    required String terminalId,
    required String name,
    String slotId = '',
    String platform = '',
    String kind = 'satellite',
    String version = '',
    List<String> capabilities = const <String>[],
    List<String> writeCapabilities = const <String>[],
    List<dynamic> capabilitySpecs = const <dynamic>[],
    List<dynamic> apps = const <dynamic>[],
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Map<String, dynamic> runtimePolicy = const <String, dynamic>{},
    String dialogDefaultEngine = '',
    int? lastSeenAtMs,
  }) {
    final bot = botId.trim().isEmpty
        ? 'bot_${terminalId.trim()}'
        : botId.trim();
    final terminal = terminalId.trim();
    if (terminal.isEmpty) {
      throw ArgumentError.value(terminalId, 'terminalId', 'terminalId 不能为空');
    }
    final existing = findByBotId(bot) ?? findByTerminalId(terminal);
    final now = _nowMs();
    final uniqueName = _uniqueNameFor(
      desired: name.trim().isEmpty ? terminal : name.trim(),
      botId: existing?.botId ?? bot,
      terminalId: terminal,
    );
    final mode = switch (approvalMode.trim()) {
      'auto' => 'auto',
      'trust' => 'trust',
      _ => 'confirm',
    };
    db.transaction(() {
      if (existing != null) {
        db.raw.execute(
          'UPDATE devices SET bot_id = ?, slot_id = ?, terminal_id = ?, '
          'name = ?, platform = ?, kind = ?, version = ?, capabilities_json = ?, '
          'write_capabilities_json = ?, capability_specs_json = ?, apps_json = ?, '
          'approval_mode = ?, allow_write_auto = ?, allow_medium_auto = ?, '
          'runtime_policy_json = ?, dialog_default_engine = ?, last_seen_at = ? '
          'WHERE bot_id = ?',
          <Object?>[
            bot,
            slotId.trim(),
            terminal,
            uniqueName,
            platform.trim(),
            kind.trim().isEmpty ? 'satellite' : kind.trim(),
            version.trim(),
            jsonEncode(capabilities),
            jsonEncode(writeCapabilities),
            jsonEncode(capabilitySpecs),
            jsonEncode(apps),
            mode,
            allowWriteAuto ? 1 : 0,
            allowMediumAuto ? 1 : 0,
            jsonEncode(runtimePolicy),
            dialogDefaultEngine.trim(),
            lastSeenAtMs,
            existing.botId,
          ],
        );
      } else {
        db.raw.execute(
          'INSERT INTO devices (bot_id, slot_id, terminal_id, name, platform, '
          'kind, version, capabilities_json, write_capabilities_json, '
          'capability_specs_json, apps_json, approval_mode, allow_write_auto, '
          'allow_medium_auto, runtime_policy_json, dialog_default_engine, '
          'last_seen_at, created_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            bot,
            slotId.trim(),
            terminal,
            uniqueName,
            platform.trim(),
            kind.trim().isEmpty ? 'satellite' : kind.trim(),
            version.trim(),
            jsonEncode(capabilities),
            jsonEncode(writeCapabilities),
            jsonEncode(capabilitySpecs),
            jsonEncode(apps),
            mode,
            allowWriteAuto ? 1 : 0,
            allowMediumAuto ? 1 : 0,
            jsonEncode(runtimePolicy),
            dialogDefaultEngine.trim(),
            lastSeenAtMs,
            now,
          ],
        );
      }
    });
    final device = findByBotId(bot)!;
    _emitDevicesUpdated();
    return device;
  }

  /// 用 peer 的握手档案与本地 pin 同步设备条目（连接/重连时由 Hub 调用）。
  HubDevice? syncFromPeer({
    required String peerId,
    required String name,
    required String platform,
    required String kind,
    required Map<String, dynamic> profile,
    int? lastSeenAtMs,
  }) {
    final terminal = peerId.trim();
    if (terminal.isEmpty) {
      return null;
    }
    String text(Object? raw, [String fallback = '']) {
      if (raw is String) {
        return raw.trim();
      }
      if (raw is num || raw is bool) {
        return '$raw';
      }
      return fallback;
    }

    final existing = findByTerminalId(terminal);
    List<String> readStrings(Object? raw, List<String> fallback) => <String>[
      for (final item in _decodeList(jsonEncode(raw)))
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
    final capabilities = profile.containsKey('capabilities')
        ? readStrings(profile['capabilities'], const <String>[])
        : (existing?.capabilities ?? const <String>[]);
    final writeCapabilities = profile.containsKey('writeCapabilities')
        ? readStrings(profile['writeCapabilities'], const <String>[])
        : (existing?.writeCapabilities ?? const <String>[]);
    final specsRaw = profile['capabilitySpecs'];
    final appsRaw = profile['apps'];
    final policyRaw = profile['runtimePolicy'];
    final profileBotId = text(profile['botId']);
    final botId = profileBotId.isEmpty
        ? (existing?.botId ?? 'bot_$terminal')
        : profileBotId;
    final deviceName = name.trim().isEmpty ? terminal : name.trim();
    return upsertDevice(
      botId: botId,
      terminalId: terminal,
      name: deviceName,
      slotId: profile.containsKey('slotId')
          ? text(profile['slotId'])
          : (existing?.slotId ?? ''),
      platform: platform.trim().isEmpty
          ? (text(profile['platform']).isEmpty
                ? (existing?.platform ?? '')
                : text(profile['platform']))
          : platform.trim(),
      kind: kind.trim().isEmpty
          ? (text(profile['kind']).isEmpty
                ? (existing?.kind ?? 'satellite')
                : text(profile['kind']))
          : kind.trim(),
      version: profile.containsKey('version')
          ? text(profile['version'])
          : (existing?.version ?? ''),
      capabilities: capabilities,
      writeCapabilities: writeCapabilities,
      capabilitySpecs: profile.containsKey('capabilitySpecs')
          ? (specsRaw is List ? List<dynamic>.of(specsRaw) : const <dynamic>[])
          : (existing?.capabilitySpecs ?? const <dynamic>[]),
      apps: profile.containsKey('apps')
          ? (appsRaw is List ? List<dynamic>.of(appsRaw) : const <dynamic>[])
          : (existing?.apps ?? const <dynamic>[]),
      approvalMode: profile.containsKey('approvalMode')
          ? text(profile['approvalMode'], 'confirm')
          : (existing?.approvalMode ?? 'confirm'),
      allowWriteAuto: profile.containsKey('allowWriteAuto')
          ? profile['allowWriteAuto'] == true
          : (existing?.allowWriteAuto ?? false),
      allowMediumAuto: profile.containsKey('allowMediumAuto')
          ? profile['allowMediumAuto'] == true
          : (existing?.allowMediumAuto ?? false),
      runtimePolicy: profile.containsKey('runtimePolicy')
          ? (policyRaw is Map
                ? Map<String, dynamic>.from(policyRaw)
                : const <String, dynamic>{})
          : (existing?.runtimePolicy ?? const <String, dynamic>{}),
      dialogDefaultEngine: profile.containsKey('dialogDefaultEngine')
          ? text(profile['dialogDefaultEngine'])
          : (existing?.dialogDefaultEngine ?? ''),
      lastSeenAtMs: lastSeenAtMs ?? _nowMs(),
    );
  }

  bool removeDevice(String botId) {
    final id = botId.trim();
    if (id.isEmpty) {
      return false;
    }
    final removed = db.transaction(() {
      db.raw.execute('DELETE FROM devices WHERE bot_id = ?', <Object?>[id]);
      return db.raw.updatedRows > 0;
    });
    if (removed) {
      _emitDevicesUpdated();
    }
    return removed;
  }

  void touchLastSeen(String botId, {int? atMs}) {
    final device = findByBotId(botId);
    if (device == null) {
      return;
    }
    db.transaction(() {
      db.raw.execute(
        'UPDATE devices SET last_seen_at = ? WHERE bot_id = ?',
        <Object?>[atMs ?? _nowMs(), device.botId],
      );
    });
  }

  String _uniqueNameFor({
    required String desired,
    required String botId,
    required String terminalId,
  }) {
    final rows = db.raw.select(
      'SELECT bot_id FROM devices WHERE name = ? AND bot_id != ?',
      <Object?>[desired, botId],
    );
    if (rows.isEmpty) {
      return desired;
    }
    final candidate = '$desired ($terminalId)';
    return candidate.length <= 120 ? candidate : candidate.substring(0, 120);
  }

  void _emitDevicesUpdated() {
    events?.emit('devices.updated', <String, dynamic>{
      'devices': <Map<String, dynamic>>[
        for (final device in listDevices()) device.toJson(),
      ],
    });
  }

  HubDevice _fromRow(Row row) => HubDevice(
    botId: row['bot_id'] as String,
    slotId: (row['slot_id'] as String?) ?? '',
    terminalId: row['terminal_id'] as String,
    name: row['name'] as String,
    platform: (row['platform'] as String?) ?? '',
    kind: (row['kind'] as String?) ?? 'satellite',
    version: (row['version'] as String?) ?? '',
    capabilities: _stringList(row['capabilities_json']),
    writeCapabilities: _stringList(row['write_capabilities_json']),
    capabilitySpecs: List<dynamic>.of(
      _decodeList(row['capability_specs_json']),
    ),
    apps: List<dynamic>.of(_decodeList(row['apps_json'])),
    approvalMode: (row['approval_mode'] as String?) ?? 'confirm',
    allowWriteAuto: ((row['allow_write_auto'] as int?) ?? 0) == 1,
    allowMediumAuto: ((row['allow_medium_auto'] as int?) ?? 0) == 1,
    runtimePolicy: _decodeMap(row['runtime_policy_json']),
    dialogDefaultEngine: (row['dialog_default_engine'] as String?) ?? '',
    lastSeenAtMs: row['last_seen_at'] as int?,
    createdAtMs: (row['created_at'] as int?) ?? 0,
  );
}
