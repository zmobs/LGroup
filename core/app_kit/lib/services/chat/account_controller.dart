import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';
import 'account_data_store.dart';
import 'account_service.dart';
import 'chat_controller.dart';
import 'chat_credentials_store.dart';
import 'device_identity.dart';
import 'enroll_service.dart';
import 'pairing_service.dart';
import 'shared_room_connection_controller.dart';
import '../plugins/plugin_account_inventory.dart';
import 'terminal_provision_service.dart';

/// 本机终端凭据的准备状态。
enum AccountTerminalPhase {
  /// 还没开始（未登录或还没触发领取）。
  idle,

  /// 正在向服务端领取 / 轮换。
  provisioning,

  /// 凭据已落盘，终端聊天室可以直接用。
  ready,

  /// 登录成功但终端没拿到；账号页要显示原因并提供重试。
  failed,
}

/// 应用级账号状态：登录、本机终端、设备列表。
///
/// 这是「登录即终端」在客户端的唯一真源：
/// - `AccountService` 负责会话（人），`ChatCredentialsStore` 负责终端（设备）；
/// - 登录成功后自动 `ensureTerminal()`：同一账号的本机凭据可直接复用，否则
///   用 `deviceId` 向 `/api/me/terminals` 领取，拿到后加密落盘；
/// - 换账号先清旧终端凭据与账号级缓存，避免把上一个账号的房间/清单带过来；
/// - 领取失败**不回滚登录**：账号页显示「已登录，但本机终端领取失败 + 重试」，
///   本地功能与账号功能都还能用。
///
/// 保险箱不在这里：账号是云端身份，保险箱是本机密钥，两者互不触达。
class AccountController extends ChangeNotifier {
  AccountController({
    required this.dataDirectory,
    AccountService? accountService,
    TerminalProvisionService? provisionService,
    ChatCredentialsStore? credentialsStore,
    DeviceIdentityService? deviceIdentity,
    PairingService? pairingService,
    ArtifactIndexService? artifactService,
    EnrollService? enrollService,
  }) : _account =
           accountService ?? AccountService(dataDirectory: dataDirectory),
       _provision = provisionService ?? TerminalProvisionService(),
       _credentials = credentialsStore ?? ChatCredentialsStore(dataDirectory),
       _deviceIdentity = deviceIdentity ?? DeviceIdentityService(dataDirectory),
       _pairing = pairingService,
       _enroll = enrollService {
    _data = AccountDataStore(
      dataDirectory: dataDirectory,
      account: _account,
      pairingService: pairingService,
      artifactService: artifactService,
      credentialsLoader: () async => _terminal,
    );
    _data.addListener(_handleDataChanged);
    _account.addListener(_handleAccountChanged);
  }

  final Directory dataDirectory;
  final AccountService _account;
  final TerminalProvisionService _provision;
  final ChatCredentialsStore _credentials;
  final DeviceIdentityService _deviceIdentity;
  final PairingService? _pairing;
  final EnrollService? _enroll;
  PairingService? _managedPairing;
  EnrollService? _managedEnroll;
  late final AccountDataStore _data;
  late final SharedRoomConnectionController _sharedRoom =
      SharedRoomConnectionController(_account);

  /// 账号级本地数据缓存（房间 / 设备 / 应用清单），页面优先读它。
  AccountDataStore get data => _data;

  /// 当前活动共享聊天室连接（进入房间时由页面打开，退出/切号自动关闭）。
  SharedRoomConnectionController get sharedRoom => _sharedRoom;

  static const String _tag = 'AccountController';

  bool _loading = true;
  bool _disposed = false;
  AccountTerminalPhase _terminalPhase = AccountTerminalPhase.idle;
  ChatCredentials? _terminal;
  String _terminalError = '';
  DeviceIdentity? _device;
  InviteOverview _invites = const InviteOverview();
  bool _invitesLoading = false;
  String _invitesError = '';

  /// 是否还在读取本地会话（启动期）。
  bool get loading => _loading;

  AccountService get service => _account;
  AccountSession? get session => _account.session;
  AccountUser? get user => _account.user;
  bool get signedIn => _account.signedIn;
  String get serverUrl => _account.serverUrl;
  bool get isOwner => _account.user?.isOwner == true;

  AccountTerminalPhase get terminalPhase => _terminalPhase;
  ChatCredentials? get terminal => _terminal;
  String get terminalError => _terminalError;
  bool get terminalReady =>
      _terminalPhase == AccountTerminalPhase.ready && _terminal != null;

  DeviceIdentity? get device => _device;
  List<AccountDevice> get devices => _data.devices;
  TerminalSlotLimits? get terminalLimits => _data.terminalLimits;
  bool get devicesLoading => _data.devicesLoading;
  String get devicesError => _data.devicesError;

  /// 邀请名额与邀请记录；账号页固定槽位按它填充。
  InviteOverview get invites => _invites;
  bool get invitesLoading => _invitesLoading;
  String get invitesError => _invitesError;

  /// 启动时读本地状态：设备标识 → 会话 → 终端凭据。
  ///
  /// 已有会话时静默调用一次 `ensureTerminal()`（内部只在需要时联网），
  /// 保证「重启后终端聊天室仍然可用」。
  Future<void> load() async {
    _loading = true;
    _notify();
    try {
      _device = await _deviceIdentity.loadOrCreate();
      final session = await _account.load();
      if (session == null) {
        _terminal = await _credentials.read();
        _terminalPhase = _terminal == null
            ? AccountTerminalPhase.idle
            : AccountTerminalPhase.ready;
      } else {
        await _data.ensureLoaded();
        await ensureTerminal();
        unawaited(_account.refreshUserFromServer());
        unawaited(loadInvites());
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取账号状态失败，按未登录处理',
        error: error,
        stackTrace: stackTrace,
      );
      _terminalPhase = AccountTerminalPhase.idle;
    } finally {
      _loading = false;
      _notify();
    }
  }

  /// 邮箱 + TOTP 登录；成功后自动领取本机终端。
  Future<void> login({
    required String serverUrl,
    required String email,
    required String code,
  }) async {
    final previousUserId = _account.user?.id ?? '';
    await _account.login(serverUrl: serverUrl, email: email, code: code);
    await _afterSignIn(previousUserId);
  }

  /// 邀请码兑换（同样会登录并领取终端）；返回一次性 TOTP 配置供界面展示。
  Future<AccountTotpSetup?> redeem({
    required String serverUrl,
    required String code,
    required String email,
  }) async {
    final previousUserId = _account.user?.id ?? '';
    final result = await _account.redeem(
      serverUrl: serverUrl,
      code: code,
      email: email,
    );
    await _afterSignIn(previousUserId);
    return result.totp;
  }

  /// 登录成功后的统一收尾：清换账号残留 → 领取终端 → 拉设备列表。
  Future<void> _afterSignIn(String previousUserId) async {
    _device ??= await _deviceIdentity.loadOrCreate();
    final currentUserId = _account.user?.id ?? '';
    if (previousUserId.isNotEmpty && previousUserId != currentUserId) {
      await _clearAccountCaches(previousUserId);
    }
    _notify();
    await ensureTerminal();
    unawaited(refreshDevices());
    unawaited(loadInvites());
  }

  /// 读取邀请名额与记录；未登录时清空，不展示任何名额信息。
  Future<void> loadInvites() async {
    if (!signedIn) {
      _invites = const InviteOverview();
      _invitesLoading = false;
      _invitesError = '';
      _notify();
      return;
    }
    _invitesLoading = true;
    _invitesError = '';
    _notify();
    try {
      _invites = await _account.fetchInvites();
    } on AccountException catch (error) {
      _invitesError = error.message;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取邀请信息失败',
        error: error,
        stackTrace: stackTrace,
      );
      _invitesError = '读取邀请信息失败';
    } finally {
      _invitesLoading = false;
      _notify();
    }
  }

  /// 领取 / 复用本机终端凭据。
  ///
  /// 复用条件：本机已有凭据、凭据的账号与当前账号一致、服务器地址一致。
  /// 否则重新向服务端领取（旧版无 userId 的凭据也会被替换）。
  /// 失败只把 [terminalPhase] 置为 failed，登录态保留。
  Future<bool> ensureTerminal({bool force = false}) async {
    final session = _account.session;
    if (session == null) {
      _terminalPhase = AccountTerminalPhase.idle;
      _notify();
      return false;
    }
    _device ??= await _deviceIdentity.loadOrCreate();
    _terminalPhase = AccountTerminalPhase.provisioning;
    _terminalError = '';
    _notify();

    final existing = await _credentials.read();
    final sameAccount =
        existing != null &&
        existing.userId.isNotEmpty &&
        existing.userId == session.user.id &&
        normalizeChatServerUrl(existing.serverUrl) ==
            normalizeChatServerUrl(session.serverUrl);
    if (sameAccount && !force) {
      _terminal = existing;
      _terminalPhase = AccountTerminalPhase.ready;
      _notify();
      return true;
    }

    try {
      final access = await _account.ensureAccess();
      if (access == null) {
        throw const AccountException('请先登录');
      }
      final device = _device!;
      final provisioned = await _provision.createWithSession(
        serverUrl: session.serverUrl,
        accessToken: access,
        deviceId: device.deviceId,
        name: device.name,
        platform: device.platform,
        label: device.name,
        displayName: existing?.displayName ?? '',
        avatar: existing?.avatar ?? '',
      );
      final credentials = ChatCredentials(
        serverUrl: session.serverUrl,
        terminalId: provisioned.terminalId,
        token: provisioned.token,
        room: provisioned.room,
        userId: session.user.id,
        // 自定义显示名与头像沿用旧值，重新领取时不会被冲掉。
        displayName: existing?.displayName ?? '',
        avatar: existing?.avatar ?? '',
        readReceiptsEnabled: existing?.readReceiptsEnabled ?? true,
        botConsentAccepted: existing?.botConsentAccepted ?? false,
        botContextEnabled: existing?.botContextEnabled ?? true,
      );
      await _credentials.write(credentials);
      _terminal = credentials;
      _terminalPhase = AccountTerminalPhase.ready;
      _terminalError = '';
      if (provisioned.revokedPrimaryId.isNotEmpty) {
        AppLogger.instance.info(_tag, '已在另一台设备登录，旧主终端已失效');
      }
      _notify();
      return true;
    } on AccountException catch (error) {
      AppLogger.instance.warn(_tag, '领取本机终端失败（账号）：${error.message}');
      _terminalPhase = AccountTerminalPhase.failed;
      _terminalError = error.message;
      _notify();
      return false;
    } on TerminalProvisionException catch (error) {
      AppLogger.instance.warn(_tag, '领取本机终端失败（终端）：${error.message}');
      _terminalPhase = AccountTerminalPhase.failed;
      _terminalError = error.message;
      _notify();
      return false;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        _tag,
        '领取本机终端失败',
        error: error,
        stackTrace: stackTrace,
      );
      _terminalPhase = AccountTerminalPhase.failed;
      _terminalError = '领取本机终端失败：$error';
      _notify();
      return false;
    }
  }

  /// 退出登录：吊销会话（可选全部设备）并清本机账号级缓存。
  Future<void> logout({bool all = false}) async {
    final userId = _account.user?.id ?? '';
    try {
      await _account.logout(all: all);
    } finally {
      await _clearAccountCaches(userId);
      await _data.clear();
      _terminal = null;
      _terminalPhase = AccountTerminalPhase.idle;
      _terminalError = '';
      _invites = const InviteOverview();
      _invitesLoading = false;
      _invitesError = '';
      _notify();
    }
  }

  /// 删除账号（需要验证码二次确认，由界面收集）。
  ///
  /// 服务端删除成功后本地会话已清空；这里再清一次本机终端凭据与账号级缓存，
  /// 避免「已删号的终端凭据」继续被聊天页使用。
  Future<void> deleteAccount({required String code}) async {
    final userId = _account.user?.id ?? '';
    await _account.deleteAccount(code: code);
    await _clearAccountCaches(userId);
    await _data.clear();
    _terminal = null;
    _terminalPhase = AccountTerminalPhase.idle;
    _terminalError = '';
    _notify();
  }

  /// 更新账号资料（显示名 / 头像），并同步本地会话快照。
  Future<void> updateProfile({
    required String displayName,
    required String avatar,
  }) async {
    await _account.updateProfile(displayName: displayName, avatar: avatar);
    _notify();
  }

  Future<void> refreshDevices() async {
    if (!signedIn) {
      return;
    }
    await _data.refreshDevices();
    if (_data.devicesLoaded) {
      _reconcileLocalTerminal();
    }
  }

  // ---- 账号/云端写动作：页面一律经这里，成功后刷新对应 store 域 ----

  /// 挂接聊天连接，把设备能力/群列表快照写进统一读模型。
  void attachChat(ChatController? chat) => _data.attachChat(chat);

  PairingService get _pairingClient =>
      _pairing ?? (_managedPairing ??= PairingService());

  EnrollService get _enrollClient =>
      _enroll ?? (_managedEnroll ??= EnrollService());

  ChatCredentials _requireTerminal() {
    final current = _terminal;
    if (current == null) {
      throw const PairingException('本机终端凭据未就绪');
    }
    return current;
  }

  Future<TerminalSlot?> createSlot({
    required String label,
    required String platform,
    bool chatEnabled = true,
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
    Map<String, String>? extra,
  }) async {
    final created = await _pairingClient.createSlot(
      credentials: _requireTerminal(),
      label: label,
      platform: platform,
      chatEnabled: chatEnabled,
      approvalMode: approvalMode,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
      extra: extra,
    );
    await _data.refreshSlots();
    return created;
  }

  Future<void> updateSlot({
    required String slotId,
    required String label,
    required String platform,
    bool? chatEnabled,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
    Map<String, String>? extra,
    String? room,
  }) async {
    await _pairingClient.updateSlot(
      credentials: _requireTerminal(),
      slotId: slotId,
      label: label,
      platform: platform,
      chatEnabled: chatEnabled,
      approvalMode: approvalMode,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
      extra: extra,
      room: room,
    );
    await _data.refreshSlots();
  }

  Future<void> unbindSlot(String slotId, {String? room}) async {
    await _pairingClient.unbindSlot(
      credentials: _requireTerminal(),
      slotId: slotId,
      room: room,
    );
    await _data.refreshSlots();
  }

  Future<void> restoreSlot(String slotId, {String? room}) async {
    await _pairingClient.restoreSlot(
      credentials: _requireTerminal(),
      slotId: slotId,
      room: room,
    );
    await _data.refreshSlots();
  }

  Future<void> deleteSlot(String slotId, {String? room}) async {
    await _pairingClient.deleteSlot(
      credentials: _requireTerminal(),
      slotId: slotId,
      room: room,
    );
    await _data.refreshSlots();
  }

  Future<String> rotateSlot(String slotId, {String? room}) async {
    final token = await _pairingClient.rotateSlot(
      credentials: _requireTerminal(),
      slotId: slotId,
      room: room,
    );
    await _data.refreshSlots();
    return token;
  }

  Future<PairingCode> createPairingCode(String slotId, {String? room}) async {
    final code = await _pairingClient.createCode(
      credentials: _requireTerminal(),
      slotId: slotId,
      room: room,
    );
    await _data.refreshSlots();
    return code;
  }

  Future<EnrollInvite> createEnrollInvite({
    bool autoApprove = true,
    bool sshEnabled = true,
    String sshPublicKey = '',
    String slotId = '',
  }) async {
    final invite = await _enrollClient.createInvite(
      credentials: _requireTerminal(),
      autoApprove: autoApprove,
      sshEnabled: sshEnabled,
      sshPublicKey: sshPublicKey,
      slotId: slotId,
    );
    await _data.refreshSlots();
    return invite;
  }

  Future<({bool already, int balance})> checkIn() async {
    final result = await _account.checkIn();
    await _data.refreshCredits();
    return result;
  }

  Future<GroupPost> publishGroupPost({
    required String title,
    required String description,
    required int targetCount,
    required int durationDays,
  }) async {
    final post = await _account.publishGroupPost(
      title: title,
      description: description,
      targetCount: targetCount,
      durationDays: durationDays,
    );
    await _data.refreshGroupPosts();
    await _data.refreshCredits();
    return post;
  }

  Future<({bool full, String roomId, int balance})> joinGroupPost(
    String postId,
  ) async {
    final result = await _account.joinGroupPost(postId);
    await _data.refreshGroupPosts();
    await _data.refreshCredits();
    await _data.refreshRooms();
    return result;
  }

  Future<String> createInvite(String email) async {
    final code = await _account.createInvite(email);
    await loadInvites();
    return code;
  }

  Future<SharedRoomInfo> createRoom(String name) async {
    final room = await _account.createRoom(name);
    await _data.refreshRooms();
    return room;
  }

  Future<void> deleteRoom(String roomId) async {
    await _account.deleteRoom(roomId);
    await _data.refreshRooms();
  }

  Future<void> joinRoom(String roomId) async {
    await _account.joinRoom(roomId);
    await _data.refreshRooms();
  }

  Future<void> leaveRoom(String roomId) async {
    await _account.leaveRoom(roomId);
    await _data.refreshRooms();
  }

  Future<void> kickRoomMember({
    required String roomId,
    required String userId,
  }) async {
    await _account.kickRoomMember(roomId: roomId, userId: userId);
    await _data.refreshRooms();
  }

  /// 本地凭据与服务端设备列表对账：远端已撤销 / 已不存在时，不能继续显示「已就绪」。
  void _reconcileLocalTerminal() {
    final terminal = _terminal;
    if (terminal == null) {
      return;
    }
    AccountDevice? current;
    for (final device in _data.devices) {
      if (device.id == terminal.terminalId) {
        current = device;
        break;
      }
    }
    // 设备列表只含有效终端，找不到本机凭据（含列表为空）即表示已被撤销。
    if (current == null || current.revoked) {
      _terminalPhase = AccountTerminalPhase.failed;
      _terminalError = '本机终端已在服务端被撤销，请重新登录或重新领取';
    } else if (_terminalPhase == AccountTerminalPhase.failed) {
      _terminalPhase = AccountTerminalPhase.ready;
      _terminalError = '';
    }
  }

  /// 吊销一台设备；如果吊销的是本机终端，同时清掉本机凭据。
  Future<void> revokeDevice(String terminalId) async {
    await _account.revokeDevice(terminalId);
    if (_terminal?.terminalId == terminalId) {
      await _credentials.clear();
      _terminal = null;
      _terminalPhase = AccountTerminalPhase.idle;
      _terminalError = '本机终端已被吊销，重新登录后可再次领取';
    }
    await refreshDevices();
  }

  /// 换账号时必须清掉的账号级缓存：终端凭据、账号清单缓存、共享聊天室连接。
  Future<void> _clearAccountCaches(String userId) async {
    await _sharedRoom.close();
    final saved = await _credentials.read();
    if (saved == null || saved.userId.isEmpty || saved.userId == userId) {
      await _credentials.clear();
    }
    final cache = File(p.join(dataDirectory.path, 'cloud_inventory.json'));
    try {
      if (await cache.exists()) {
        await cache.delete();
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '清除账号清单缓存失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    await _data.clear();
  }

  void _handleAccountChanged() {
    if (!signedIn) {
      unawaited(_sharedRoom.close());
    }
    PluginAccountInventory.instance.applyInventory(
      signedIn ? _data.inventory : null,
    );
    _notify();
  }

  void _handleDataChanged() {
    if (_data.devicesLoaded && !_data.devicesLoading) {
      _reconcileLocalTerminal();
    }
    // 顶部快捷入口按账号插件清单显隐/置灰：账号数据里的清单变化时同步过去。
    PluginAccountInventory.instance.applyInventory(
      signedIn ? _data.inventory : null,
    );
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _sharedRoom.dispose();
    _data.removeListener(_handleDataChanged);
    _data.dispose();
    _account.removeListener(_handleAccountChanged);
    _account.dispose();
    _provision.close();
    _managedPairing?.close();
    _managedEnroll?.close();
    super.dispose();
  }
}
