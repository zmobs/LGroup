import '../core/agent_platforms.dart';
import '../core/satellite_implementations.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import 'chat_models.dart';

/// 名额状态。
///
/// 服务端按「名额绑定 + 心跳新鲜度」算好一个字符串下发，客户端只展示，
/// 不再自己从 `terminalId` / `online` 推导——两端各推一遍正是「服务端说在线、
/// 界面却要求输配对码」的来源。
enum TerminalSlotStatus {
  revoked('已停用'),
  unclaimed('未接入'),
  pairing('待配对'),
  online('在线'),
  offline('离线');

  const TerminalSlotStatus(this.label);

  /// 界面文案；所有入口共用，避免同一个状态在不同页面叫不同名字。
  final String label;

  /// 解析服务端下发的状态；未知或用旧服务端（没有该字段）时返回 null。
  static TerminalSlotStatus? tryParse(Object? raw) {
    if (raw is! String) {
      return null;
    }
    return switch (raw.trim()) {
      'revoked' => TerminalSlotStatus.revoked,
      'unclaimed' => TerminalSlotStatus.unclaimed,
      'pairing' => TerminalSlotStatus.pairing,
      'online' => TerminalSlotStatus.online,
      'offline' => TerminalSlotStatus.offline,
      _ => null,
    };
  }
}

/// 账号的分身名额配额（服务端 `GET /api/terminals/slots` 的 `limits`）。
///
/// 服务端是唯一真源；旧服务端没有该字段时为 null，界面按“未知上限”处理，
/// 但仍会用本地席位数量做展示兜底。
class TerminalSlotLimits {
  const TerminalSlotLimits({
    required this.satellites,
    required this.used,
    required this.remaining,
    this.primaries = 2,
    this.primaryUsed = 0,
    this.primaryRemaining = 2,
  });

  /// 可创建的分身席位数（不含主终端）。
  final int satellites;

  /// 已占用的分身席位（含未接入、待配对）。
  final int used;

  /// 还能新建几个。
  final int remaining;

  /// 可登记的主终端席位数（当前每账号 2 台）。
  final int primaries;

  /// 已占用的主终端席位。
  final int primaryUsed;

  /// 还能新增几个主终端席位。
  final int primaryRemaining;

  bool get isFull => remaining <= 0;

  /// 旧服务端没有 `limits` 时的展示 / 预检兜底，与服务端当前默认值一致。
  factory TerminalSlotLimits.fallback(int used, {int primaryUsed = 0}) {
    const satellites = 4;
    const primaries = 2;
    final usedClamped = used < 0 ? 0 : used;
    final primaryClamped = primaryUsed < 0 ? 0 : primaryUsed;
    return TerminalSlotLimits(
      satellites: satellites,
      used: usedClamped,
      remaining: usedClamped >= satellites ? 0 : satellites - usedClamped,
      primaries: primaries,
      primaryUsed: primaryClamped,
      primaryRemaining: primaryClamped >= primaries
          ? 0
          : primaries - primaryClamped,
    );
  }

  static TerminalSlotLimits? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final satellites = raw['satellites'];
    final used = raw['used'];
    final remaining = raw['remaining'];
    if (satellites is! num || used is! num || remaining is! num) {
      return null;
    }
    final primaries = raw['primaries'] is num
        ? (raw['primaries'] as num).toInt()
        : 2;
    final primaryUsed = raw['primaryUsed'] is num
        ? (raw['primaryUsed'] as num).toInt()
        : 0;
    final primaryRemainingRaw = raw['primaryRemaining'];
    final primaryRemaining = primaryRemainingRaw is num
        ? primaryRemainingRaw.toInt()
        : (primaries - primaryUsed < 0 ? 0 : primaries - primaryUsed);
    return TerminalSlotLimits(
      satellites: satellites.toInt(),
      used: used.toInt(),
      remaining: remaining.toInt(),
      primaries: primaries,
      primaryUsed: primaryUsed,
      primaryRemaining: primaryRemaining,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'satellites': satellites,
    'used': used,
    'remaining': remaining,
    'primaries': primaries,
    'primaryUsed': primaryUsed,
    'primaryRemaining': primaryRemaining,
  };
}

/// 一次席位列表读取：席位 + 服务端配额。
class TerminalSlotPage {
  const TerminalSlotPage({required this.slots, this.limits});

  final List<TerminalSlot> slots;
  final TerminalSlotLimits? limits;
}

/// 主终端预置的一个终端名额。
///
/// 服务端 `terminal_slots` 表的客户端映射。名额是「允许谁接入」的唯一真源：
/// 只有绑定了名额的终端凭据才能连上云端聊天室，配对码也只是把一个名额
/// 签给一台设备，不会凭空开新名额。
class TerminalSlot {
  const TerminalSlot({
    required this.id,
    required this.label,
    required this.platform,
    required this.isPrimary,
    required this.terminalId,
    required this.online,
    required this.status,
    this.primaryKind = '',
    this.room = kChatDefaultRoom,
    this.displayName = '',
    this.lastSeenAt,
    this.codeExpiresAt,
    this.inviteCode = '',
    this.inviteExpiresAt,
    this.revokedAt,
    this.chatEnabled = true,
    this.approvalMode = 'confirm',
    this.allowWriteAuto = false,
    this.allowMediumAuto = false,
    this.botId = '',
    this.platformSupport = '',
    this.platformReason = '',
    this.platformInstallHint = '',
    this.hostname = '',
    this.ip = '',
    this.remoteIp = '',
    this.version = '',
    this.pairingCode = '',
    this.sshStatus = '',
    this.sshUser = '',
    this.sshPort = 22,
    this.sshFingerprint = '',
    this.sshNote = '',
    this.extra = const <String, String>{},
  });

  final String id;
  final String label;
  final String platform;
  final bool isPrimary;
  final String? terminalId;

  /// 主终端类别：`desktop` / `mobile`；分身或旧服务端为空串。
  ///
  /// 服务端登录申领时按平台归类写入，终端页据此把主终端归到桌面 / 移动槽位。
  /// 旧服务端没有该字段时用平台兜底（鸿蒙 / Android / iOS 视为移动）。
  final String primaryKind;

  /// 服务端判定的「此刻在线」；等同于 `status == online`。
  ///
  /// 保留这个字段是因为选目标、分享票据等调用方只关心「能不能派活」，
  /// 不必知道完整状态机。
  final bool online;

  /// 名额状态；展示一律用它，不要自己组合 `terminalId` / `online`。
  final TerminalSlotStatus status;

  final String room;
  final String displayName;
  final DateTime? lastSeenAt;

  /// 待认领状态下配对码的过期时间；其他状态为 null。
  final DateTime? codeExpiresAt;

  /// 仍在有效期内的配对码（服务端回读）；其他状态为空串。
  ///
  /// 只对主终端凭据开放：码本身签给本房间的 owner，owner 本来就能无限生成，
  /// 因此「有效期内可回读」不增加权限，只是让关掉页面后还能看到同一条码。
  /// 已使用或已过期时服务端不返回，避免一次性凭据变成长期口令。
  final String pairingCode;

  /// 绑定到该席位、仍在有效期内的短链邀请码（一键安装命令）；其他状态为空串。
  ///
  /// 与 [pairingCode] 一样由服务端回读，关掉弹窗后重新打开还能看到同一条短链。
  final String inviteCode;

  /// 短链邀请的过期时间；没有邀请时为 null。
  final DateTime? inviteExpiresAt;

  final DateTime? revokedAt;

  /// 是否具备聊天通道；关闭时该终端只作为机器人接任务，不参与聊天。
  final bool chatEnabled;

  /// 机器人审批模式：confirm / auto / trust。
  final String approvalMode;

  /// 自动审批模式下是否允许复核器放行写操作（默认关，红线动作仍强制确认）。
  final bool allowWriteAuto;

  /// 是否允许自动批准 L2（部分可逆）写操作；只在 [allowWriteAuto] 打开时有意义。
  final bool allowMediumAuto;

  /// 稳定机器人 id：`bot_<slotId>`；旧服务端为空串。
  final String botId;

  /// 服务端下发的平台支持状态：ready / pending / unavailable / legacy。
  final String platformSupport;

  /// 平台不可用原因与安装提示（服务端下发）。
  final String platformReason;
  final String platformInstallHint;

  /// 设备自报的主机名；老服务端 / 老客户端没有时为空串。
  final String hostname;

  /// 设备自报的本机地址（首个非回环地址）。
  final String ip;

  /// 服务器观测到的连接来源地址；本地部署或旧服务端可能为空串。
  final String remoteIp;

  /// 设备上报的客户端 / Agent 版本。
  final String version;

  /// SSH 维护通道状态（来自接入登记的回报，非实时探活）：
  /// `ready`（已开启）/ `unavailable`（已请求但未就绪）/ `disabled`（未启用）/
  /// 空串（旧服务端或没有登记记录，按未知处理）。
  final String sshStatus;

  /// SSH 维护登录用户（安装脚本回报）；未回报时为空串。
  final String sshUser;

  /// SSH 维护端口（安装脚本回报）；缺省 22。
  final int sshPort;

  /// SSH 主机密钥指纹（安装脚本回报，供人工核对）；未回报时为空串。
  final String sshFingerprint;

  /// SSH 维护开启失败原因等说明；没有时为空串。
  final String sshNote;

  /// 主终端为这个实例登记的自定义信息；key 形如 `<应用id>.<字段>`。
  ///
  /// 老服务端 / 老库没有 extra 字段时为空 map；连接与展示以这里的值优先，
  /// 设备自报的 rustdeskId 只作注册表单的预填。
  final Map<String, String> extra;

  /// 读取一条注册信息；缺失返回空串。
  String extraValue(String key) => extra[key] ?? '';

  /// 分身实现 id：`extra['impl']`，旧实例缺失时按官方实现。
  ///
  /// 实现在新建时选定，编辑不可改；实现声明支持的平台与架构，平台下拉
  /// 只在它的交集里取值。SHA / 版本属于实现产物，不属于实例。
  String get implId {
    final id = (extra['impl'] ?? '').trim();
    return id.isEmpty ? kOfficialSatelliteImplementationId : id;
  }

  /// 实例选定的架构；空串表示「自动」，由安装机自检后取对应产物。
  String get arch => (extra['arch'] ?? '').trim();

  /// 已经有一台设备认领了这个名额。
  bool get claimed => terminalId != null && terminalId!.isNotEmpty;

  /// 未认领且未停用，才能为它生成配对码。
  bool get canPair => !claimed && revokedAt == null;

  bool get isOnline => status == TerminalSlotStatus.online;
  bool get isOffline => status == TerminalSlotStatus.offline;
  bool get isPairing => status == TerminalSlotStatus.pairing;
  bool get isUnclaimed => status == TerminalSlotStatus.unclaimed;
  bool get isRevoked => status == TerminalSlotStatus.revoked;

  /// 主终端类别的有效值：`desktop` / `mobile`。
  ///
  /// 服务端下发的 `primaryKind` 优先；旧服务端没有该字段时按平台兜底，
  /// 与 `server/src/shared.ts` 的 `primaryKindForPlatform` 保持一致。
  String get primaryKindResolved {
    final trimmed = primaryKind.trim().toLowerCase();
    if (trimmed == 'desktop' || trimmed == 'mobile') {
      return trimmed;
    }
    return isMobilePrimaryPlatform(platform) ? 'mobile' : 'desktop';
  }

  /// 是不是移动主终端席位（鸿蒙 / Android 手机等）。
  bool get isMobilePrimary => isPrimary && primaryKindResolved == 'mobile';

  /// 是不是桌面主终端席位（Windows 电脑等）。
  bool get isDesktopPrimary => isPrimary && primaryKindResolved == 'desktop';

  /// SSH 维护通道在登记时有回报记录（否则为未知）。
  bool get sshKnown => sshStatus.isNotEmpty;

  /// 安装时已开启 SSH 维护通道（仅表示登记回报的快照）。
  bool get sshReady => sshStatus == 'ready';

  /// SSH 维护通道已请求开启但安装时未就绪。
  bool get sshUnavailable => sshStatus == 'unavailable';

  /// SSH 维护通道在邀请时已被明确关闭。
  bool get sshDisabled => sshStatus == 'disabled';

  /// SSH 目标串：用户@内网地址:端口；缺项给可读占位。
  String get sshTarget {
    final user = sshUser.trim().isEmpty ? '用户未记录' : sshUser.trim();
    final host = ip.trim().isEmpty ? '地址未知' : ip.trim();
    return '$user@$host:$sshPort';
  }

  /// 已绑定终端，但服务端从没见过它上线。
  ///
  /// 配对时服务端已经把名额绑到新终端上了，设备却没把凭据存下来（钥匙串拒绝、
  /// 重装、手工删了凭据都是这种）。这种名额既没有「生成配对码」入口（已绑定），
  /// 又和「关机掉线」共用 offline，界面看起来就是一台永远离线的幽灵设备。
  bool get isBoundButNeverSeen => claimed && isOffline && lastSeenAt == null;

  /// 服务端回读回来的、仍在有效期内的配对码。
  bool get hasLiveCode =>
      pairingCode.isNotEmpty && isPairing && codeRemaining > Duration.zero;

  /// 这个名额是不是 [terminalId] 绑定的那一台（用来标「本机」，不看平台）。
  bool boundToTerminal(String? terminalId) =>
      terminalId != null &&
      terminalId.isNotEmpty &&
      this.terminalId == terminalId;

  /// 界面统一文案。
  String get statusLabel => status.label;

  /// 配对码剩余有效时间；已过期或没有码返回 [Duration.zero]。
  Duration get codeRemaining {
    final expires = codeExpiresAt;
    if (expires == null) {
      return Duration.zero;
    }
    final left = expires.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 服务端回读回来的、仍在有效期内的短链邀请。
  bool get hasLiveInvite =>
      inviteCode.isNotEmpty && inviteRemaining > Duration.zero;

  /// 短链邀请剩余有效时间；已过期或没有邀请返回 [Duration.zero]。
  Duration get inviteRemaining {
    final expires = inviteExpiresAt;
    if (expires == null) {
      return Duration.zero;
    }
    final left = expires.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 平台是否已有无头 Agent；legacy / 空串表示旧服务端或 0008 之前的空平台名额，
  /// 按旧行为允许配对，避免客户端先升级时把存量名额全部锁死。
  bool get platformReady =>
      platformSupport == 'ready' ||
      platformSupport == 'legacy' ||
      platformSupport.isEmpty;

  /// 未实现平台：可见但不可新建/不可配对。
  bool get platformAvailableForCreate =>
      platformSupport == 'ready' || platformSupport.isEmpty;

  String get platformLabel => agentPlatformLabel(platform);

  /// 「终端平台」页归组用的平台 id：空平台的主终端名额归到主终端平台，
  /// 避免这台唯一在线的设备掉进「未指定平台」。
  ///
  /// 只用于展示归组，写回（编辑 / 改名）一律用原始 [platform]，因为主终端平台
  /// 在分身平台目录里是 pending，写回会被服务端 `readPlatform` 拒绝。
  String get groupingPlatform =>
      groupingPlatformFor(isPrimary: isPrimary, platform: platform);

  /// 与 [groupingPlatform] 对应的展示文案，空平台主终端显示为主终端平台名。
  String get groupingPlatformLabel => agentPlatformLabel(groupingPlatform);

  String get approvalModeLabel => switch (approvalMode) {
    'auto' => '自动审批',
    'trust' => '完全信任',
    _ => '每次确认',
  };

  /// 界面上的设备名：优先用名额备注，其次用设备上报的显示名。
  String get deviceName {
    if (label.trim().isNotEmpty) {
      return label;
    }
    if (displayName.trim().isNotEmpty) {
      return displayName;
    }
    return terminalId ?? id;
  }

  /// 主机名：设备没上报时给「未知」，避免界面上出现空白。
  String get hostnameLabel =>
      hostname.trim().isEmpty ? '主机名未知' : hostname.trim();

  /// 列表行上的地址：优先设备自报的本机地址，其次服务器观测的来源地址。
  String get addressLabel {
    if (ip.trim().isNotEmpty) {
      return ip.trim();
    }
    if (remoteIp.trim().isNotEmpty) {
      return remoteIp.trim();
    }
    return 'IP 未知';
  }

  /// 详情里的地址行：两类地址不同源，都列出来才不会把公网地址当成内网。
  String get addressDetail {
    final local = ip.trim();
    final remote = remoteIp.trim();
    if (local.isEmpty && remote.isEmpty) {
      return '未知';
    }
    if (local.isEmpty) {
      return '公网 $remote';
    }
    if (remote.isEmpty || remote == local) {
      return local;
    }
    return '本机 $local · 公网 $remote';
  }

  /// 解析服务端下发的 extra：只收 string→string，旧服务端无字段时为空 map。
  static Map<String, String> _parseExtra(Object? raw) {
    if (raw is! Map) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.key is String && entry.value is String) {
        result[entry.key as String] = entry.value as String;
      }
    }
    return Map<String, String>.unmodifiable(result);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'platform': platform,
    'isPrimary': isPrimary,
    'terminalId': terminalId,
    'primaryKind': primaryKind,
    'online': online,
    'status': status.name,
    'room': room,
    'displayName': displayName,
    'lastSeenAt': lastSeenAt?.millisecondsSinceEpoch,
    'codeExpiresAt': codeExpiresAt?.millisecondsSinceEpoch,
    'revokedAt': revokedAt?.millisecondsSinceEpoch,
    'chatEnabled': chatEnabled,
    'approvalMode': approvalMode,
    'allowWriteAuto': allowWriteAuto,
    'allowMediumAuto': allowMediumAuto,
    'botId': botId,
    'platformSupport': platformSupport,
    'platformReason': platformReason,
    'platformInstallHint': platformInstallHint,
    'hostname': hostname,
    'ip': ip,
    'remoteIp': remoteIp,
    'version': version,
    'pairingCode': pairingCode,
    'ssh': <String, Object>{
      'status': sshStatus,
      'user': sshUser,
      'port': sshPort,
      'fingerprint': sshFingerprint,
      'note': sshNote,
    },
    'inviteCode': inviteCode,
    'inviteExpiresAt': inviteExpiresAt?.millisecondsSinceEpoch,
    'extra': extra,
  };

  static TerminalSlot? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final terminal = value['terminalId'];
    final terminalId = terminal is String && terminal.isNotEmpty
        ? terminal
        : null;
    final seen = value['lastSeenAt'];
    final codeExpires = value['codeExpiresAt'];
    final inviteExpires = value['inviteExpiresAt'];
    final revoked = value['revokedAt'];
    final room = value['room'];
    final platformSupport = value['platformSupport'];
    final approvalMode = value['approvalMode'];
    final primaryKind = value['primaryKind'];
    final sshRaw = value['ssh'];
    final ssh = sshRaw is Map ? sshRaw : const <Object?, Object?>{};
    final sshStatusRaw = ssh['status'];
    final sshStatus = sshStatusRaw is String ? sshStatusRaw.trim() : '';
    final sshUserRaw = ssh['user'];
    final sshPortRaw = ssh['port'];
    final sshFingerprintRaw = ssh['fingerprint'];
    final sshNoteRaw = ssh['note'];
    final sshPort = sshPortRaw is num && sshPortRaw >= 1 && sshPortRaw <= 65535
        ? sshPortRaw.toInt()
        : 22;
    final revokedAt = revoked is num
        ? DateTime.fromMillisecondsSinceEpoch(revoked.toInt())
        : null;
    final online = value['online'] == true;
    // 新服务端直接给状态；旧服务端没有该字段时按同样的规则本地兜底推导，
    // 保证客户端先升级也能用（只是拿不到 pairing 状态）。
    final status =
        TerminalSlotStatus.tryParse(value['status']) ??
        (revokedAt != null
            ? TerminalSlotStatus.revoked
            : terminalId == null
            ? TerminalSlotStatus.unclaimed
            : online
            ? TerminalSlotStatus.online
            : TerminalSlotStatus.offline);
    return TerminalSlot(
      id: id,
      room: room is String && room.isNotEmpty ? room : kChatDefaultRoom,
      label: value['label'] is String ? value['label'] as String : '',
      platform: value['platform'] is String ? value['platform'] as String : '',
      isPrimary: value['isPrimary'] == true,
      terminalId: terminalId,
      primaryKind: primaryKind is String ? primaryKind : '',
      online: status == TerminalSlotStatus.online,
      status: status,
      displayName: value['displayName'] is String
          ? value['displayName'] as String
          : '',
      lastSeenAt: seen is num
          ? DateTime.fromMillisecondsSinceEpoch(seen.toInt())
          : null,
      codeExpiresAt: codeExpires is num
          ? DateTime.fromMillisecondsSinceEpoch(codeExpires.toInt())
          : null,
      revokedAt: revokedAt,
      chatEnabled: value['chatEnabled'] != false,
      approvalMode: approvalMode is String && approvalMode.isNotEmpty
          ? approvalMode
          : 'confirm',
      allowWriteAuto: value['allowWriteAuto'] == true,
      allowMediumAuto: value['allowMediumAuto'] == true,
      botId: value['botId'] is String ? value['botId'] as String : '',
      platformSupport: platformSupport is String ? platformSupport : '',
      platformReason: value['platformReason'] is String
          ? value['platformReason'] as String
          : '',
      platformInstallHint: value['platformInstallHint'] is String
          ? value['platformInstallHint'] as String
          : '',
      hostname: value['hostname'] is String ? value['hostname'] as String : '',
      ip: value['ip'] is String ? value['ip'] as String : '',
      remoteIp: value['remoteIp'] is String ? value['remoteIp'] as String : '',
      version: value['version'] is String ? value['version'] as String : '',
      pairingCode: value['pairingCode'] is String
          ? value['pairingCode'] as String
          : '',
      sshStatus: sshStatus,
      sshUser: sshUserRaw is String ? sshUserRaw : '',
      sshPort: sshPort,
      sshFingerprint: sshFingerprintRaw is String ? sshFingerprintRaw : '',
      sshNote: sshNoteRaw is String ? sshNoteRaw : '',
      inviteCode: value['inviteCode'] is String
          ? value['inviteCode'] as String
          : '',
      inviteExpiresAt: inviteExpires is num
          ? DateTime.fromMillisecondsSinceEpoch(inviteExpires.toInt())
          : null,
      extra: _parseExtra(value['extra']),
    );
  }
}
