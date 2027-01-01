import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../daemon/hub_event_bus.dart';
import 'hub_database.dart';

/// Hub 本地的分身唯一记录（`hub_satellites`）。
///
/// 一台分身 = 一台设备 = 一条记录：`device_id` 接入后绑定（唯一），
/// `join_code_hash` 只存一次性加入码的摘要；在线状态不落盘，由链路层派生。
class HubSatellite {
  const HubSatellite({
    required this.id,
    required this.label,
    required this.platform,
    required this.arch,
    required this.deviceId,
    required this.joinExpiresAt,
    required this.joinUsedAt,
    required this.approvalMode,
    required this.allowWriteAuto,
    required this.allowMediumAuto,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String label;
  final String platform;
  final String arch;

  /// 接入后的设备 deviceId；未接入为 `null`。
  final String? deviceId;
  final int? joinExpiresAt;
  final int? joinUsedAt;
  final String approvalMode;
  final bool allowWriteAuto;
  final bool allowMediumAuto;
  final int createdAt;
  final int updatedAt;

  bool get isBound => (deviceId ?? '').trim().isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'label': label,
    'platform': platform,
    'arch': arch,
    'deviceId': deviceId,
    'joinExpiresAt': joinExpiresAt,
    'joinUsedAt': joinUsedAt,
    'approvalMode': approvalMode,
    'allowWriteAuto': allowWriteAuto,
    'allowMediumAuto': allowMediumAuto,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };
}

/// 校验 / 生成一次性 join code（高熵、一次性、只存 hash）。
class HubJoinCode {
  const HubJoinCode._();

  static final RegExp _format = RegExp(r'^[A-Za-z0-9_-]{8,128}$');
  static const Duration defaultTtl = Duration(minutes: 30);

  static String generate() {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static String normalize(String raw) => raw.trim();

  static bool isValidFormat(String raw) => _format.hasMatch(normalize(raw));

  static String hash(String code) =>
      sha256.convert(utf8.encode(normalize(code))).toString();
}

/// 分身的增删改查与 join code 生命周期。
class HubSatelliteStore {
  HubSatelliteStore(this.db, {HubEventBus? events, DateTime Function()? clock})
    : events = events,
      _clock = clock ?? DateTime.now;

  final HubDatabase db;
  final HubEventBus? events;
  final DateTime Function() _clock;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  List<HubSatellite> list() {
    final rows = db.raw.select(
      'SELECT * FROM hub_satellites ORDER BY created_at ASC, id ASC',
    );
    return <HubSatellite>[for (final row in rows) _fromRow(row)];
  }

  HubSatellite? findById(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final rows = db.raw.select(
      'SELECT * FROM hub_satellites WHERE id = ?',
      <Object?>[trimmed],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  HubSatellite? findByDeviceId(String deviceId) {
    final trimmed = deviceId.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final rows = db.raw.select(
      'SELECT * FROM hub_satellites WHERE device_id = ?',
      <Object?>[trimmed],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  /// 新建一条待安装分身记录，返回记录与一次性明文 join code。
  ({HubSatellite satellite, String joinCode}) create({
    required String label,
    required String platform,
    String arch = '',
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Duration joinTtl = HubJoinCode.defaultTtl,
  }) {
    final trimmedLabel = label.trim();
    final trimmedPlatform = platform.trim();
    if (trimmedLabel.isEmpty) {
      throw ArgumentError.value(label, 'label', 'label 不能为空');
    }
    if (trimmedPlatform.isEmpty) {
      throw ArgumentError.value(platform, 'platform', 'platform 不能为空');
    }
    final now = _nowMs();
    final id = _newId(now);
    final joinCode = HubJoinCode.generate();
    final expiresAt = now + joinTtl.inMilliseconds;
    db.transaction(() {
      db.raw.execute(
        'INSERT INTO hub_satellites (id, label, platform, arch, device_id, '
        'join_code_hash, join_expires_at, join_used_at, approval_mode, '
        'allow_write_auto, allow_medium_auto, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, NULL, ?, ?, NULL, ?, ?, ?, ?, ?)',
        <Object?>[
          id,
          trimmedLabel,
          trimmedPlatform,
          arch.trim(),
          HubJoinCode.hash(joinCode),
          expiresAt,
          _normalizeApprovalMode(approvalMode),
          allowWriteAuto ? 1 : 0,
          allowMediumAuto ? 1 : 0,
          now,
          now,
        ],
      );
    });
    final satellite = findById(id)!;
    _emitUpdated();
    return (satellite: satellite, joinCode: joinCode);
  }

  /// 换一条新的 join code（旧码立即失效）；记录不存在返回 null。
  ({HubSatellite satellite, String joinCode})? rotateJoinCode(
    String id, {
    Duration joinTtl = HubJoinCode.defaultTtl,
  }) {
    final existing = findById(id);
    if (existing == null) {
      return null;
    }
    final now = _nowMs();
    final joinCode = HubJoinCode.generate();
    final expiresAt = now + joinTtl.inMilliseconds;
    db.transaction(() {
      db.raw.execute(
        'UPDATE hub_satellites SET join_code_hash = ?, join_expires_at = ?, '
        'join_used_at = NULL, updated_at = ? WHERE id = ?',
        <Object?>[HubJoinCode.hash(joinCode), expiresAt, now, existing.id],
      );
    });
    final satellite = findById(existing.id)!;
    _emitUpdated();
    return (satellite: satellite, joinCode: joinCode);
  }

  HubSatellite? update({
    required String id,
    String? label,
    String? platform,
    String? arch,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
  }) {
    final existing = findById(id);
    if (existing == null) {
      return null;
    }
    final now = _nowMs();
    final nextLabel = label == null ? existing.label : label.trim();
    final nextPlatform = platform == null ? existing.platform : platform.trim();
    final nextArch = arch == null ? existing.arch : arch.trim();
    if (nextLabel.isEmpty) {
      throw ArgumentError.value(label, 'label', 'label 不能为空');
    }
    if (nextPlatform.isEmpty) {
      throw ArgumentError.value(platform, 'platform', 'platform 不能为空');
    }
    db.transaction(() {
      db.raw.execute(
        'UPDATE hub_satellites SET label = ?, platform = ?, arch = ?, '
        'approval_mode = ?, allow_write_auto = ?, allow_medium_auto = ?, '
        'updated_at = ? WHERE id = ?',
        <Object?>[
          nextLabel,
          nextPlatform,
          nextArch,
          approvalMode == null
              ? existing.approvalMode
              : _normalizeApprovalMode(approvalMode),
          (allowWriteAuto ?? existing.allowWriteAuto) ? 1 : 0,
          (allowMediumAuto ?? existing.allowMediumAuto) ? 1 : 0,
          now,
          existing.id,
        ],
      );
    });
    final satellite = findById(existing.id)!;
    _emitUpdated();
    return satellite;
  }

  /// 校验并消费一次性 join code：命中未过期未使用的记录后绑定 `deviceId`。
  ///
  /// 返回绑定后的分身记录；码不存在 / 已用 / 已过期 / 已绑其他设备返回 null。
  HubSatellite? acceptJoin({required String code, required String deviceId}) {
    final normalizedCode = HubJoinCode.normalize(code);
    final trimmedDeviceId = deviceId.trim();
    if (trimmedDeviceId.isEmpty || !HubJoinCode.isValidFormat(normalizedCode)) {
      return null;
    }
    final hash = HubJoinCode.hash(normalizedCode);
    final now = _nowMs();
    final rows = db.raw.select(
      'SELECT * FROM hub_satellites WHERE join_code_hash = ? '
      'AND join_used_at IS NULL AND join_expires_at IS NOT NULL '
      'AND join_expires_at > ?',
      <Object?>[hash, now],
    );
    if (rows.isEmpty) {
      return null;
    }
    final satellite = _fromRow(rows.first);
    final boundDevice = (satellite.deviceId ?? '').trim();
    if (boundDevice.isNotEmpty && boundDevice != trimmedDeviceId) {
      return null;
    }
    final other = findByDeviceId(trimmedDeviceId);
    if (other != null && other.id != satellite.id) {
      return null;
    }
    final updated = db.transaction(() {
      db.raw.execute(
        'UPDATE hub_satellites SET device_id = ?, join_used_at = ?, '
        'join_code_hash = NULL, join_expires_at = NULL, updated_at = ? '
        'WHERE id = ? AND join_used_at IS NULL',
        <Object?>[trimmedDeviceId, now, now, satellite.id],
      );
      return db.raw.updatedRows > 0;
    });
    if (!updated) {
      return null;
    }
    _emitUpdated();
    return findById(satellite.id);
  }

  /// 解绑设备（撤销 / 重新安装时使用）：清空 `device_id`，保留记录可重新生成码。
  HubSatellite? unbindDevice(String id) {
    final existing = findById(id);
    if (existing == null) {
      return null;
    }
    final now = _nowMs();
    db.transaction(() {
      db.raw.execute(
        'UPDATE hub_satellites SET device_id = NULL, updated_at = ? WHERE id = ?',
        <Object?>[now, existing.id],
      );
    });
    final satellite = findById(existing.id)!;
    _emitUpdated();
    return satellite;
  }

  bool remove(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    final removed = db.transaction(() {
      db.raw.execute('DELETE FROM hub_satellites WHERE id = ?', <Object?>[
        trimmed,
      ]);
      return db.raw.updatedRows > 0;
    });
    if (removed) {
      _emitUpdated();
    }
    return removed;
  }

  /// 旧库升级回填：按已信任 peer / 设备名册生成缺失的分身记录（幂等）。
  int backfillFromPeers({required List<HubSatelliteSeed> seeds, int? atMs}) {
    final now = atMs ?? _nowMs();
    var inserted = 0;
    db.transaction(() {
      for (final seed in seeds) {
        final deviceId = seed.deviceId.trim();
        if (deviceId.isEmpty || findByDeviceId(deviceId) != null) {
          continue;
        }
        final id = seed.id.trim().isEmpty ? _newId(now) : seed.id.trim();
        final rows = db.raw.select(
          'SELECT id FROM hub_satellites WHERE id = ?',
          <Object?>[id],
        );
        final resolvedId = rows.isEmpty ? id : '${id}_${inserted + 1}';
        db.raw.execute(
          'INSERT OR IGNORE INTO hub_satellites (id, label, platform, arch, '
          'device_id, join_code_hash, join_expires_at, join_used_at, '
          'approval_mode, allow_write_auto, allow_medium_auto, created_at, '
          'updated_at) VALUES (?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?, ?, ?, ?)',
          <Object?>[
            resolvedId,
            seed.label.trim().isEmpty ? deviceId : seed.label.trim(),
            seed.platform.trim(),
            seed.arch.trim(),
            deviceId,
            now,
            _normalizeApprovalMode(seed.approvalMode),
            seed.allowWriteAuto ? 1 : 0,
            seed.allowMediumAuto ? 1 : 0,
            now,
            now,
          ],
        );
        if (db.raw.updatedRows > 0) {
          inserted += 1;
        }
      }
    });
    if (inserted > 0) {
      _emitUpdated();
    }
    return inserted;
  }

  String _newId(int nowMs) {
    final random = Random.secure();
    final suffix = List<String>.generate(
      6,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
    return 'sat_${nowMs.toRadixString(36)}_$suffix';
  }

  static String _normalizeApprovalMode(String raw) {
    return switch (raw.trim()) {
      'auto' => 'auto',
      'trust' => 'trust',
      _ => 'confirm',
    };
  }

  void _emitUpdated() {
    events?.emit('satellites.updated', <String, dynamic>{
      'satellites': <Map<String, dynamic>>[
        for (final satellite in list()) satellite.toJson(),
      ],
    });
  }

  HubSatellite _fromRow(Row row) {
    return HubSatellite(
      id: row['id'] as String,
      label: (row['label'] as String?) ?? '',
      platform: (row['platform'] as String?) ?? '',
      arch: (row['arch'] as String?) ?? '',
      deviceId: row['device_id'] as String?,
      joinExpiresAt: row['join_expires_at'] as int?,
      joinUsedAt: row['join_used_at'] as int?,
      approvalMode: (row['approval_mode'] as String?) ?? 'confirm',
      allowWriteAuto: (row['allow_write_auto'] as int?) == 1,
      allowMediumAuto: (row['allow_medium_auto'] as int?) == 1,
      createdAt: (row['created_at'] as int?) ?? 0,
      updatedAt: (row['updated_at'] as int?) ?? 0,
    );
  }
}

/// 旧数据回填种子（来自 devices / trusted_peers）。
class HubSatelliteSeed {
  const HubSatelliteSeed({
    required this.deviceId,
    this.id = '',
    this.label = '',
    this.platform = '',
    this.arch = '',
    this.approvalMode = 'confirm',
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
  });

  final String deviceId;
  final String id;
  final String label;
  final String platform;
  final String arch;
  final String approvalMode;
  final bool allowWriteAuto;
  final bool allowMediumAuto;
}
