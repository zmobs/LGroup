import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../models/chat_models.dart';
import '../../models/terminal_slot.dart';
import 'account_service.dart';
import 'chat_credentials_store.dart';
import 'device_identity.dart';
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
  }) : _account =
           accountService ?? AccountService(dataDirectory: dataDirectory),
       _provision = provisionService ?? TerminalProvisionService(),
       _credentials = credentialsStore ?? ChatCredentialsStore(dataDirectory),
       _deviceIdentity =
           deviceIdentity ?? DeviceIdentityService(dataDirectory) {
    _account.addListener(_handleAccountChanged);
  }

  final Directory dataDirectory;
  final AccountService _account;
  final TerminalProvisionService _provision;
  final ChatCredentialsStore _credentials;
  final DeviceIdentityService _deviceIdentity;

  static const String _tag = 'AccountController';

  bool _loading = true;
  bool _disposed = false;
  AccountTerminalPhase _terminalPhase = AccountTerminalPhase.idle;
  ChatCredentials? _terminal;
  String _terminalError = '';
  DeviceIdentity? _device;
  List<AccountDevice> _devices = const <AccountDevice>[];
  TerminalSlotLimits? _terminalLimits;
  bool _devicesLoading = false;
  String _devicesError = '';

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
  List<AccountDevice> get devices => _devices;
  TerminalSlotLimits? get terminalLimits => _terminalLimits;
  bool get devicesLoading => _devicesLoading;
  String get devicesError => _devicesError;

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
        await ensureTerminal();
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
    _devicesError = '';
    _devices = const <AccountDevice>[];
    _terminalLimits = null;
    _notify();
    await ensureTerminal();
    unawaited(refreshDevices());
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
      _terminal = null;
      _terminalPhase = AccountTerminalPhase.idle;
      _terminalError = '';
      _devices = const <AccountDevice>[];
      _terminalLimits = null;
      _devicesError = '';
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
    _terminal = null;
    _terminalPhase = AccountTerminalPhase.idle;
    _terminalError = '';
    _devices = const <AccountDevice>[];
    _terminalLimits = null;
    _devicesError = '';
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
    _devicesLoading = true;
    _devicesError = '';
    _notify();
    try {
      final page = await _account.devicesPage();
      _devices = page.devices;
      _terminalLimits =
          page.limits ??
          TerminalSlotLimits.fallback(
            _devices.where((device) => device.isSatellite).length,
          );
      _reconcileLocalTerminal();
    } on AccountException catch (error) {
      _devicesError = error.message;
    } finally {
      _devicesLoading = false;
      _notify();
    }
  }

  /// 本地凭据与服务端设备列表对账：远端已撤销 / 已不存在时，不能继续显示「已就绪」。
  void _reconcileLocalTerminal() {
    final terminal = _terminal;
    if (terminal == null) {
      return;
    }
    AccountDevice? current;
    for (final device in _devices) {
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

  /// 换账号时必须清掉的账号级缓存：终端凭据、账号清单缓存。
  Future<void> _clearAccountCaches(String userId) async {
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
  }

  void _handleAccountChanged() {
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
    _account.removeListener(_handleAccountChanged);
    _account.dispose();
    _provision.close();
    super.dispose();
  }
}
