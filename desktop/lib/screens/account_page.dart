import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/app_text_styles.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/account_service.dart';
import 'package:lgroup_app_kit/services/chat/local_totp_record.dart';
import 'package:lgroup_app_kit/widgets/chat_avatar_picker.dart';
import 'package:lgroup_app_kit/widgets/chat_name_avatar.dart';
import 'package:lgroup_app_kit/widgets/text_prompt_dialog.dart';

/// 账号对话框：登录 / 邀请兑换 / 账号信息 / 退出登录。
///
/// 账号不是一级导航分区：入口固定在侧栏左下角的账号按钮，点开这个模态框。
/// 设备列表与设备管理统一在「分身」页展示，这里只负责账号本身。云端分区未登录时也
/// 弹这个框，登录成功后继续切到用户原本要去的分区。
class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    required this.controller,
    this.serverUrl = '',
    this.onOpenCliAccess,
    this.initialLoginEmail = '',
    this.totpRecordLoader,
    this.onClose,
    this.closeOnSignIn = false,
  });

  /// 全局账号状态（由组合根创建，账号对话框 / 用户聊天室 / 终端聊天室共用）。
  final AccountController controller;

  /// 客户端解析出的 Worker 地址（默认内置域名）；未登录时展示，登录时直接用。
  final String serverUrl;

  /// 敏感本机 CLI 授权管理（原侧栏分区）：登录后从账号面板进入。
  final VoidCallback? onOpenCliAccess;

  /// 从用户聊天室的「去登录」带过来的邮箱，省一次输入。
  final String initialLoginEmail;

  /// 本机 bootstrap 记录的读取入口；默认读 `~/.config/dobuilder/owner-bootstrap.json`，
  /// 测试注入假实现，避免依赖真实 home 目录。
  final Future<LocalTotpRecord?> Function()? totpRecordLoader;

  /// 关闭对话框；为 null 时（测试里直接当普通组件用）不显示关闭按钮。
  final VoidCallback? onClose;

  /// 登录成功后自动关闭：从「云端分区门禁」打开时用，关掉后主壳继续切分区。
  final bool closeOnSignIn;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

/// 从哪里打开账号对话框都由这里收口：侧栏左下角、云端分区门禁、聊天室引导。
Future<void> showAccountDialog(
  BuildContext context, {
  required AccountController controller,
  String serverUrl = '',
  String initialLoginEmail = '',
  VoidCallback? onOpenCliAccess,
  bool closeOnSignIn = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AccountPage(
      controller: controller,
      serverUrl: serverUrl,
      initialLoginEmail: initialLoginEmail,
      onOpenCliAccess: onOpenCliAccess,
      onClose: () => Navigator.of(dialogContext).pop(),
      closeOnSignIn: closeOnSignIn,
    ),
  );
}

class _AccountPageState extends State<AccountPage> {
  final TextEditingController _email = TextEditingController();
  final TextEditingController _code = TextEditingController();
  final TextEditingController _invite = TextEditingController();

  bool _submitting = false;
  _LoginMode _mode = _LoginMode.code;
  AccountTotpSetup? _pendingSetup;
  bool _wasSignedIn = false;

  @override
  void initState() {
    super.initState();
    _email.text = widget.initialLoginEmail;
    _wasSignedIn = widget.controller.signedIn;
    widget.controller.addListener(_handleControllerChanged);
    if (widget.controller.signedIn) {
      unawaited(widget.controller.loadInvites());
      unawaited(widget.controller.data.loadCredits(refresh: true));
    }
  }

  @override
  void didUpdateWidget(covariant AccountPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleControllerChanged);
      widget.controller.addListener(_handleControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    _email.dispose();
    _code.dispose();
    _invite.dispose();
    super.dispose();
  }

  void _handleControllerChanged() {
    if (!mounted) {
      return;
    }
    final signedIn = widget.controller.signedIn;
    if (signedIn && !_wasSignedIn) {
      unawaited(widget.controller.data.loadCredits(refresh: true));
    }
    if (!signedIn && _wasSignedIn) {
      _mode = _LoginMode.code;
      _pendingSetup = null;
    }
    _wasSignedIn = signedIn;
    setState(() {});
  }

  Future<void> _checkIn() async {
    try {
      final result = await widget.controller.checkIn();
      if (!mounted) {
        return;
      }
      context.showAppMessage(result.already ? '今天已经签到过了' : '签到成功，+1 分');
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '签到失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _login() async {
    final email = _email.text.trim();
    final code = _code.text.trim();
    if (email.isEmpty || code.length != 6) {
      context.showAppError('请输入邮箱与 6 位验证码');
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.controller.login(
        serverUrl: widget.serverUrl,
        email: email,
        code: code,
      );
      _code.clear();
      if (!mounted) {
        return;
      }
      context.showAppMessage('登录成功');
      if (widget.closeOnSignIn) {
        widget.onClose?.call();
      }
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '验证码登录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _redeem() async {
    final email = _email.text.trim();
    final invite = _invite.text.trim();
    if (email.isEmpty || invite.isEmpty) {
      context.showAppError('请输入邮箱与邀请码');
      return;
    }
    setState(() => _submitting = true);
    try {
      final setup = await widget.controller.redeem(
        serverUrl: widget.serverUrl,
        code: invite,
        email: email,
      );
      _invite.clear();
      if (!mounted) {
        return;
      }
      if (setup == null) {
        context.showAppMessage('邀请已兑换，账号已登录');
        if (widget.closeOnSignIn) {
          widget.onClose?.call();
        }
        return;
      }
      setState(() => _pendingSetup = setup);
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '兑换邀请码失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  void _finishFirstLogin() {
    setState(() => _pendingSetup = null);
    if (!mounted) {
      return;
    }
    context.showAppMessage('认证器已绑定，首次登录完成');
    if (widget.closeOnSignIn) {
      widget.onClose?.call();
    }
  }

  /// 已经有 secret / otpauth 的人（例如用 cURL 做过 bootstrap 的 owner，或把
  /// 配置存进了密码管理器）：粘贴进来在本机生成二维码，方便手机认证器扫码。
  /// 内容不出本机。
  Future<void> _showQrForExisting() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _TotpQrDialog(),
    );
  }

  /// 主账号：本机做过 bootstrap 时，直接从 `owner-bootstrap.json` 出二维码。
  ///
  /// 找不到记录不弹红字报错，而是打开手动粘贴对话框并说明原因——secret 可能
  /// 存在别的机器或密码管理器里，用户不必先理解文件路径。
  Future<void> _showLocalTotpSetup() async {
    final loader = widget.totpRecordLoader;
    final record = await (loader ?? () => LocalTotpRecord.read())();
    if (!mounted) {
      return;
    }
    if (record == null) {
      final location = LocalTotpRecord.defaultFile().path;
      await showDialog<void>(
        context: context,
        builder: (_) => _TotpQrDialog(
          notice:
              '本机没有找到 bootstrap 记录（$location）。'
              '如果 secret 存在别处，粘贴进来就能在本机生成二维码。',
        ),
      );
      return;
    }
    await _showTotpSetup(
      record.setup,
      title: '本机保存的认证器配置',
      oneTime: false,
      sourceNote: '来源：${record.path}',
    );
  }

  /// 服务端没返回 otpauth 时的兜底：按 otpauth 规范用 secret + 账号邮箱拼一个。
  String _buildOtpauthUri(String secret) {
    final email = widget.controller.user?.email ?? 'LGroup';
    final label = Uri.encodeComponent('LGroup:$email');
    final query = Uri(
      queryParameters: <String, String>{
        'secret': secret,
        'issuer': 'LGroup',
        'algorithm': 'SHA1',
        'digits': '6',
        'period': '30',
      },
    ).query;
    return 'otpauth://totp/$label?$query';
  }

  /// 一次性展示认证器绑定信息。
  ///
  /// 服务端只在创建账号（bootstrap / 邀请兑换）或管理员重置时返回一次，
  /// 之后无法再查：关掉这个对话框就再也看不到 secret 了，所以文案必须明确
  /// 「现在扫」并给一键复制。
  ///
  /// [oneTime] 为 false 时用于本机 bootstrap 记录：那份文件还在就能重开，
  /// 不能照抄「关闭后无法再次查看」的措辞。
  Future<void> _showTotpSetup(
    AccountTotpSetup setup, {
    required String title,
    bool oneTime = true,
    String sourceNote = '',
  }) async {
    // 服务端正常情况下一定会带 otpauth；万一老版本没带，用 secret 现拼一个，
    // 保证二维码与「手动输入」两条路都能走。
    final otpauth = setup.otpauth.isNotEmpty
        ? setup.otpauth
        : _buildOtpauthUri(setup.secret);
    final buffer = StringBuffer()
      ..writeln('LGroup 认证器配置${oneTime ? '（只显示一次）' : '（来自本机记录）'}')
      ..writeln('otpauth: $otpauth')
      ..writeln('secret: ${setup.secret}');
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '用认证器 App 扫下面的二维码即可添加账号；扫不了就手动输入 secret。',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                if (sourceNote.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    sourceNote,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: Theme.of(dialogContext).colorScheme.outline,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                // 二维码固定白底黑码：深色主题下也要能被手机识别。
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    color: Colors.white,
                    child: QrImageView(
                      data: otpauth,
                      size: 200,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'otpauth',
                  style: Theme.of(dialogContext).textTheme.labelSmall,
                ),
                SelectableText(
                  otpauth,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: AppTextSizes.caption,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'secret（Base32，手动输入用）',
                  style: Theme.of(dialogContext).textTheme.labelSmall,
                ),
                SelectableText(
                  setup.secret,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: AppTextSizes.titleLarge,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (setup.recoveryCodes.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '恢复码（旧版本遗留，各用一次）',
                    style: Theme.of(dialogContext).textTheme.labelSmall,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  for (final code in setup.recoveryCodes)
                    SelectableText(
                      code,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: AppTextSizes.body,
                      ),
                    ),
                ],
                const SizedBox(height: AppSpacing.md),
                Text(
                  oneTime
                      ? '关闭后无法再次查看：现在就扫进认证器。丢了认证器只能让主账号重置。'
                      : '记录文件还在时随时可以重新打开；文件丢了就没有第二份，'
                            '建议现在扫进认证器。',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: Theme.of(dialogContext).colorScheme.error,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: buffer.toString()));
              if (mounted) {
                context.showAppMessage('已复制认证器配置');
              }
            },
            child: const Text('复制全部'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('我已保存'),
          ),
        ],
      ),
    );
  }

  Future<void> _inviteUser() async {
    final email = await showDialog<String>(
      context: context,
      builder: (dialogContext) => const TextPromptDialog(
        title: '邀请用户',
        label: '对方邮箱',
        helperText: '邀请码只能由这个邮箱兑换，7 天内有效',
        keyboardType: TextInputType.emailAddress,
        confirmLabel: '生成邀请',
      ),
    );
    if (email == null || email.isEmpty || !mounted) {
      return;
    }
    try {
      final code = await widget.controller.createInvite(email);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('邀请已生成'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '把邀请码发给 $email。它只显示这一次，绑定该邮箱、7 天内有效、'
                '只能使用一次。',
              ),
              const SizedBox(height: AppSpacing.sm),
              SelectableText(
                code,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '加载认证器配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  Future<void> _logout({bool all = false}) async {
    final confirmed = await showAppConfirm(
      context,
      title: all ? '退出全部设备？' : '退出登录？',
      message: all
          ? '会吊销这个账号的所有会话与终端 token：本机与各个分身都要重新登录 / 配对。'
          : '只退出本机：其他设备保持登录，本机终端凭据会一并清除。',
      actionLabel: all ? '全部退出' : '退出登录',
      destructive: all,
    );
    if (!confirmed) {
      return;
    }
    await widget.controller.logout(all: all);
    if (mounted) {
      context.showAppMessage('已退出登录');
    }
  }

  /// 删除账号：只对成员开放，且必须重新输入一次验证码。
  ///
  /// 成功后服务端已吊销会话与终端，本地凭据由控制器清掉，这里只负责关框。
  Future<void> _deleteAccount() async {
    final controller = widget.controller;
    final email = controller.user?.email ?? '';
    if (email.isEmpty || controller.isOwner) {
      return;
    }
    final code = await showDialog<String>(
      context: context,
      builder: (_) => _DeleteAccountDialog(email: email),
    );
    if (code == null || code.isEmpty || !mounted) {
      return;
    }
    try {
      await controller.deleteAccount(code: code);
      if (!mounted) {
        return;
      }
      context.showAppMessage('账号已删除，本机数据不受影响');
      widget.onClose?.call();
    } on AccountException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Account',
        '删除账号失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError(error.message);
      }
    }
  }

  /// 账号资料头像：共享聊天室里显示；与终端头像独立，但共用像素头像资源。
  Future<void> _pickAccountAvatar() async {
    final user = widget.controller.user;
    if (user == null) {
      return;
    }
    final displayName = user.displayName.isNotEmpty
        ? user.displayName
        : user.email.split('@').first;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return ChatAvatarPicker(
          name: displayName,
          current: user.avatar,
          onSelected: (value) => Navigator.of(sheetContext).pop(value),
        );
      },
    );
    if (picked == null || !mounted) {
      return;
    }
    try {
      await widget.controller.updateProfile(
        displayName: user.displayName,
        avatar: picked,
      );
      if (mounted) {
        context.showAppMessage(picked.isEmpty ? '已恢复默认头像' : '账号头像已更新');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Account',
        '保存账号头像失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存账号头像失败：$error');
      }
    }
  }

  /// 修改共享聊天室显示名；留空时清掉昵称，服务端回落邮箱前缀。
  Future<void> _editDisplayName() async {
    final user = widget.controller.user;
    if (user == null) {
      return;
    }
    final next = await showDialog<String>(
      context: context,
      builder: (dialogContext) => TextPromptDialog(
        title: '修改昵称',
        label: '显示名',
        helperText: '共享聊天室里别人看到的名字，留空则用邮箱前缀',
        confirmLabel: '保存',
        maxLength: 24,
        initialValue: user.displayName,
      ),
    );
    if (next == null || !mounted) {
      return;
    }
    try {
      await widget.controller.updateProfile(
        displayName: next,
        avatar: user.avatar,
      );
      if (mounted) {
        context.showAppMessage(next.trim().isEmpty ? '已恢复默认昵称' : '昵称已更新');
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Account',
        '保存昵称失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存昵称失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    // 对话框高度跟随窗口：矮窗口里内容滚动，不撑破边界。
    final available = MediaQuery.sizeOf(context).height - AppSpacing.xxl * 2;
    final maxHeight = available < 320 ? 320.0 : available;
    return Dialog(
      insetPadding: const EdgeInsets.all(AppSpacing.xxl),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildHeader(context),
              const Divider(height: AppSpacing.md),
              Flexible(
                child: controller.loading
                    ? const Center(
                        child: AppLoadingIndicator(size: AppLoadingSize.md),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.only(right: AppSpacing.xs),
                        child: controller.signedIn && _pendingSetup == null
                            ? _buildSignedIn(context)
                            : _buildLogin(context),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 对话框标题栏：标题 + 登录后操作 + 关闭；邮箱只在资料卡里展示一次。
  Widget _buildHeader(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        Icon(Icons.person_rounded, size: 18, color: scheme.primary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          '账号',
          style: AppTextStyles.cardTitle(scheme)
              .copyWith(fontWeight: FontWeight.w700),
        ),
        const Spacer(),
        if (controller.signedIn)
          PopupMenuButton<_AccountMenuAction>(
            tooltip: '更多操作',
            icon: const Icon(Icons.more_horiz_rounded, size: 18),
            onSelected: (action) {
              switch (action) {
                case _AccountMenuAction.logout:
                  unawaited(_logout());
                case _AccountMenuAction.logoutAll:
                  unawaited(_logout(all: true));
                case _AccountMenuAction.deleteAccount:
                  unawaited(_deleteAccount());
              }
            },
            itemBuilder: (menuContext) {
              final error = Theme.of(menuContext).colorScheme.error;
              return <PopupMenuEntry<_AccountMenuAction>>[
                const PopupMenuItem<_AccountMenuAction>(
                  value: _AccountMenuAction.logout,
                  child: Text('退出登录'),
                ),
                const PopupMenuItem<_AccountMenuAction>(
                  value: _AccountMenuAction.logoutAll,
                  child: Text('退出全部设备'),
                ),
                // 主账号绑着默认共享房间与服务器归属，只允许部署者处理。
                if (!controller
                    .isOwner) ...<PopupMenuEntry<_AccountMenuAction>>[
                  const PopupMenuDivider(),
                  PopupMenuItem<_AccountMenuAction>(
                    value: _AccountMenuAction.deleteAccount,
                    child: Text('删除账号', style: TextStyle(color: error)),
                  ),
                ],
              ];
            },
          ),
        if (widget.onClose != null)
          IconButton(
            tooltip: '关闭',
            onPressed: widget.onClose,
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
      ],
    );
  }

  /// 切换分区前先关掉对话框，避免模态框压在目标页面上。
  void _openAfterClose(VoidCallback? action) {
    widget.onClose?.call();
    action?.call();
  }

  // ---- 未登录 -------------------------------------------------------------

  /// 绑定说明放在弹窗里：主界面只留两个清晰入口，避免一屏塞五段说明。
  Future<void> _showBindHelp() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('怎么绑定认证器'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'LGroup 账号没有自助注册：二维码（TOTP secret）只在创建账号那一次给出，'
                  '没绑定过就收不到 6 位验证码。',
                  style: AppTextStyles.small(scheme),
                ),
                const SizedBox(height: AppSpacing.md),
                _BindStep(
                  title: '主账号（本机做过 bootstrap）',
                  detail: '从本机 owner-bootstrap.json 直接生成二维码',
                ),
                _BindStep(
                  title: '成员（拿到邀请码）',
                  detail: '在「首次登录」兑换邀请码后，当场扫二维码绑定认证器',
                ),
                _BindStep(title: '认证器丢了', detail: '由主账号用管理员口令重置，旧认证器立即失效'),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('关闭'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(_showQrForExisting());
              },
              child: const Text('已有二维码'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(_showLocalTotpSetup());
              },
              child: const Text('从本机记录生成二维码'),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLogin(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SegmentedButton<_LoginMode>(
          segments: const <ButtonSegment<_LoginMode>>[
            ButtonSegment<_LoginMode>(
              value: _LoginMode.code,
              label: Text('验证码登录'),
              icon: Icon(Icons.shield_outlined, size: 16),
            ),
            ButtonSegment<_LoginMode>(
              value: _LoginMode.firstTime,
              label: Text('首次登录'),
              icon: Icon(Icons.qr_code_2, size: 16),
            ),
          ],
          selected: <_LoginMode>{_mode},
          showSelectedIcon: false,
          onSelectionChanged: (selection) {
            if (_pendingSetup != null) {
              return;
            }
            setState(() => _mode = selection.first);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        if (_pendingSetup != null)
          _buildBindStep(context)
        else if (_mode == _LoginMode.code)
          _buildCodeForm(context)
        else
          _buildFirstTimeForm(context),
        const SizedBox(height: AppSpacing.md),
        Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '服务器：${widget.serverUrl}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.captionFaint(scheme),
        ),
      ],
    );
  }

  /// 情况一：之前登录过（已绑定认证器），邮箱 + 6 位验证码直接登录。
  Widget _buildCodeForm(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '已绑定过认证器：输入邮箱和认证器里的 6 位验证码。',
          style: AppTextStyles.smallFaint(scheme),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(
            labelText: '邮箱',
            prefixIcon: Icon(Icons.alternate_email_rounded, size: 18),
            isDense: true,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _code,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(
            labelText: '6 位验证码',
            helperText: '认证器 App 里的 6 位数字',
            prefixIcon: Icon(Icons.shield_outlined, size: 18),
            isDense: true,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        FilledButton(
          onPressed: _submitting ? null : _login,
          child: Text(_submitting ? '登录中…' : '登录'),
        ),
        const SizedBox(height: AppSpacing.xs),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text('第一次使用？', style: AppTextStyles.captionFaint(scheme)),
            TextButton(
              onPressed: () => setState(() => _mode = _LoginMode.firstTime),
              child: const Text('用邀请码首次登录'),
            ),
          ],
        ),
      ],
    );
  }

  /// 情况二（第 1 步）：还没登录过，先用邮箱 + 邀请码兑换账号与绑定资格。
  Widget _buildFirstTimeForm(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '第 1 步 / 共 2 步 · 兑换邀请码',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: FontWeight.w600,
            color: scheme.primary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '首次登录需要先兑换邀请码，下一步会给出认证器绑定二维码。',
          style: AppTextStyles.smallFaint(scheme),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(
            labelText: '邮箱',
            prefixIcon: Icon(Icons.alternate_email_rounded, size: 18),
            isDense: true,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          controller: _invite,
          decoration: const InputDecoration(
            labelText: '邀请码',
            helperText: '由主账号或已加入的成员生成，一次性使用',
            isDense: true,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        FilledButton(
          onPressed: _submitting ? null : _redeem,
          child: Text(_submitting ? '兑换中…' : '下一步：兑换邀请码'),
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          alignment: WrapAlignment.center,
          children: <Widget>[
            TextButton(onPressed: _showBindHelp, child: const Text('怎么绑定')),
            TextButton(
              onPressed: () => setState(() => _mode = _LoginMode.code),
              child: const Text('已有验证码，去登录'),
            ),
          ],
        ),
      ],
    );
  }

  /// 情况二（第 2 步）：一次性展示认证器绑定二维码，扫码后完成首次登录。
  Widget _buildBindStep(BuildContext context) {
    final setup = _pendingSetup!;
    final scheme = Theme.of(context).colorScheme;
    final otpauth = setup.otpauth.isNotEmpty
        ? setup.otpauth
        : _buildOtpauthUri(setup.secret);
    final buffer = StringBuffer()
      ..writeln('LGroup 认证器配置（只显示一次）')
      ..writeln('otpauth: $otpauth')
      ..writeln('secret: ${setup.secret}');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '第 2 步 / 共 2 步 · 绑定认证器',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            fontWeight: FontWeight.w600,
            color: scheme.primary,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '邀请已兑换。用认证器 App 扫下面的二维码，之后登录就用它显示的 6 位验证码。',
          style: AppTextStyles.smallFaint(scheme),
        ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            color: Colors.white,
            child: QrImageView(
              data: otpauth,
              size: 200,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text('otpauth', style: Theme.of(context).textTheme.labelSmall),
        SelectableText(
          otpauth,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: AppTextSizes.caption,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'secret（Base32，手动输入用）',
          style: Theme.of(context).textTheme.labelSmall,
        ),
        SelectableText(
          setup.secret,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: AppTextSizes.titleLarge,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (setup.recoveryCodes.isNotEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '恢复码（旧版本遗留，各用一次）',
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final code in setup.recoveryCodes)
            SelectableText(
              code,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: AppTextSizes.body,
              ),
            ),
        ],
        const SizedBox(height: AppSpacing.md),
        Text(
          '关闭后无法再次查看：现在就扫进认证器。丢了认证器只能让主账号重置。',
          style: TextStyle(fontSize: AppTextSizes.caption, color: scheme.error),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: buffer.toString()));
                if (context.mounted) {
                  context.showAppMessage('已复制认证器配置');
                }
              },
              child: const Text('复制全部'),
            ),
            const SizedBox(width: AppSpacing.xs),
            FilledButton(
              onPressed: _finishFirstLogin,
              child: const Text('我已扫码，完成登录'),
            ),
          ],
        ),
      ],
    );
  }

  // ---- 已登录 -------------------------------------------------------------

  Widget _buildSignedIn(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildProfileCard(context),
        const SizedBox(height: AppSpacing.md),
        _buildActionsRow(),
        const SizedBox(height: AppSpacing.md),
        _buildCreditsBar(context),
        const SizedBox(height: AppSpacing.md),
        _buildInviteSlots(context),
      ],
    );
  }

  /// 操作入口统一成一组同风格按钮，避免一个在卡片里、一个在分区标题下。
  Widget _buildActionsRow() {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        if (widget.onOpenCliAccess != null)
          OutlinedButton.icon(
            onPressed: () => _openAfterClose(widget.onOpenCliAccess),
            icon: const Icon(Icons.verified_user_outlined, size: 16),
            label: const Text('授权管理'),
          ),
        OutlinedButton.icon(
          onPressed: _inviteUser,
          icon: const Icon(Icons.person_add_alt_1, size: 16),
          label: const Text('邀请用户'),
        ),
      ],
    );
  }

  /// 积分与签到：积分属于账号，每天可签到 +1 分，用于发布 / 报名组团信息。
  Widget _buildCreditsBar(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final credits = controller.data.credits;
    return _TerminalBar(
      icon: Icon(Icons.stars_outlined, size: 18, color: scheme.primary),
      title: '我的积分：${credits.balance}',
      trailing: OutlinedButton.icon(
        onPressed: credits.checkedInToday || controller.data.creditsLoading
            ? null
            : _checkIn,
        icon: const Icon(Icons.event_available_outlined, size: 16),
        label: Text(credits.checkedInToday ? '今日已签到' : '签到 +1'),
      ),
    );
  }

  /// 已加入成员横排展示：名额用尽前只留一个可点的邀请位，不再固定 3 列拉伸。
  Widget _buildInviteSlots(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final overview = controller.invites;
    final accepted = overview.acceptedMembers;
    final quota = overview.quota;
    final canInvite = quota == null || overview.canInvite;
    final summary = quota == null
        ? '已加入 ${accepted.length} 人 · 主账号不限人数'
        : '已加入 ${accepted.length}/$quota 人';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(
              Icons.group_outlined,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: AppSpacing.xs),
            Text('成员', style: AppTextStyles.bodyStrong(scheme)),
            const Spacer(),
            Text(summary, style: AppTextStyles.captionFaint(scheme)),
            const SizedBox(width: AppSpacing.xs),
            IconButton(
              tooltip: '刷新邀请信息',
              onPressed: controller.invitesLoading
                  ? null
                  : () => unawaited(controller.loadInvites()),
              style: IconButton.styleFrom(
                minimumSize: const Size(32, 32),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              iconSize: 16,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (controller.invitesLoading)
          const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.xs),
            child: AppLinearProgress(minHeight: 2),
          )
        else
          const SizedBox(height: AppSpacing.xs),
        if (controller.invitesError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    controller.invitesError,
                    style: AppTextStyles.small(scheme)
                        .copyWith(color: scheme.error),
                  ),
                ),
                TextButton(
                  onPressed: () => unawaited(controller.loadInvites()),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            for (final member in accepted)
              _buildInviteSlot(context, member, canInvite: canInvite),
            if (canInvite) _buildInviteSlot(context, null, canInvite: true),
          ],
        ),
      ],
    );
  }

  Widget _buildInviteSlot(
    BuildContext context,
    AccountInvite? member, {
    required bool canInvite,
  }) {
    final scheme = Theme.of(context).colorScheme;
    if (member != null) {
      return Tooltip(
        message: member.email,
        child: SizedBox(
          width: 72,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              NameAvatar(name: member.label, avatar: member.avatar, radius: 20),
              const SizedBox(height: AppSpacing.xs),
              Text(
                member.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption(scheme),
              ),
            ],
          ),
        ),
      );
    }
    return SizedBox(
      width: 72,
      child: InkWell(
        onTap: canInvite ? _inviteUser : null,
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.surfaceContainerLow,
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Icon(
                  canInvite ? Icons.add_rounded : Icons.person_outline_rounded,
                  size: 20,
                  color: canInvite ? scheme.primary : scheme.outline,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                canInvite ? '待邀请' : '名额已用完',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: AppTextStyles.caption(
                  scheme,
                ).copyWith(color: canInvite ? scheme.primary : scheme.outline),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 已登录的个人资料卡：大头像（点开换头像）+ 昵称 / 邮箱 + 角色徽标 + 改昵称。
  Widget _buildProfileCard(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final user = controller.user;
    final name = (user?.displayName.isNotEmpty ?? false)
        ? user!.displayName
        : (user?.email.split('@').first ?? '');
    final isOwner = user?.isOwner == true;
    final userCode = user?.userCode ?? '';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      child: Row(
        children: <Widget>[
          InkWell(
            onTap: _pickAccountAvatar,
            customBorder: const CircleBorder(),
            child: Tooltip(
              message: '更换头像',
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  NameAvatar(
                    name: name,
                    avatar: user?.avatar ?? '',
                    radius: 24,
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.edit_rounded,
                        size: 10,
                        color: scheme.onPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        name.isEmpty ? '未设置昵称' : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.sectionTitle(scheme)
                            .copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                      ),
                      child: Text(
                        isOwner ? '主账号' : '成员',
                        style: AppTextStyles.caption(scheme)
                            .copyWith(color: scheme.primary),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    IconButton(
                      tooltip: '修改昵称',
                      onPressed: _editDisplayName,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(28, 28),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      iconSize: 14,
                      icon: const Icon(Icons.edit_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  user?.email ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.caption(scheme),
                ),
                if (userCode.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Tooltip(
                        message: '把用户标识发给受信任的外部应用，即可向此账号发送信息',
                        child: Text(
                          '用户标识 $userCode',
                          style: AppTextStyles.caption(scheme),
                        ),
                      ),
                      IconButton(
                        tooltip: '复制用户标识',
                        onPressed: () {
                          unawaited(
                            Clipboard.setData(ClipboardData(text: userCode)),
                          );
                          context.showAppMessage('已复制用户标识');
                        },
                        style: IconButton.styleFrom(
                          minimumSize: const Size(24, 24),
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        iconSize: 13,
                        icon: const Icon(Icons.copy_rounded),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 未登录时的两种入口：已有认证器直接验证码登录，或首次登录用邀请码绑定二维码。
enum _LoginMode { code, firstTime }

/// 已登录状态下头像右侧的更多操作；退出与删号都要二次确认。
enum _AccountMenuAction { logout, logoutAll, deleteAccount }

/// 一行状态条：图标 + 标题 + 右侧状态或操作。
class _TerminalBar extends StatelessWidget {
  const _TerminalBar({required this.icon, required this.title, this.trailing});

  final Widget icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      child: Row(
        children: <Widget>[
          icon,
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodyStrong(scheme),
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// 绑定说明里的一条：做法 + 一句结果，避免整段说明堆在一起。
class _BindStep extends StatelessWidget {
  const _BindStep({required this.title, required this.detail});

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.chevron_right_rounded, size: 16, color: scheme.primary),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(detail, style: AppTextStyles.smallFaint(scheme)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 删除账号的二次确认：写清影响范围，并要求当前验证码。
///
/// 返回用户输入的 6 位验证码；取消时为 null。
class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({required this.email});

  final String email;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final TextEditingController _code = TextEditingController();

  bool get _canSubmit => _code.text.trim().length == 6;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_canSubmit) {
      return;
    }
    Navigator.of(context).pop(_code.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('删除账号？'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '会立即删除 ${widget.email} 的账号、设备与云端清单，'
              '并吊销所有会话与终端，删除后无法恢复。'
              '本机的日记、工程与保险箱仍在本地，不受影响。',
              style: AppTextStyles.small(scheme),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _code,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: '6 位验证码',
                helperText: '用认证器确认这次删除',
                isDense: true,
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _canSubmit ? _submit : null,
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
          child: const Text('删除账号'),
        ),
      ],
    );
  }
}

/// 把已有的 otpauth / secret 在本机渲染成二维码（给手机认证器扫）。
///
/// 只在内存里拼字符串、用本地 `qr_flutter` 画图，**不发网络请求**：secret
/// 不能交给在线二维码生成器，那等于把第二因子发给第三方。
class _TotpQrDialog extends StatefulWidget {
  const _TotpQrDialog({this.notice = ''});

  /// 顶部提示：从「主账号」入口进来但本机没有 bootstrap 记录时说明原因。
  final String notice;

  @override
  State<_TotpQrDialog> createState() => _TotpQrDialogState();
}

class _TotpQrDialogState extends State<_TotpQrDialog> {
  final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  /// otpauth 直接可用；纯 Base32 secret 现拼一个 otpauth。
  ///
  /// 恢复码（`XXXXX-XXXXX`，10 位）会被长度判断排除，避免把旧恢复码当成 secret。
  String? get _uri {
    final text = _input.text.trim();
    if (text.isEmpty) {
      return null;
    }
    if (text.toLowerCase().startsWith('otpauth://')) {
      return text;
    }
    final secret = text.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    if (RegExp(r'^[A-Z2-7]{16,}$').hasMatch(secret)) {
      final label = Uri.encodeComponent('LGroup');
      return 'otpauth://totp/$label?secret=$secret&issuer=LGroup'
          '&algorithm=SHA1&digits=6&period=30';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final uri = _uri;
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('认证器二维码'),
      content: SizedBox(
        width: 460,
        // 窗口矮 / 说明较长时内容要能滚动：二维码 + 提示加起来会超出弹窗高度。
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (widget.notice.isNotEmpty) ...<Widget>[
                Text(
                  widget.notice,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              TextField(
                controller: _input,
                autofocus: true,
                minLines: 1,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'otpauth 链接或 secret',
                  helperText: '粘贴保存过的 otpauth，或 Base32 secret',
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              if (uri != null)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    color: Colors.white,
                    child: QrImageView(
                      data: uri,
                      size: 200,
                      padding: EdgeInsets.zero,
                    ),
                  ),
                )
              else
                Text(
                  _input.text.trim().isEmpty
                      ? '还没有内容：二维码会在本机生成。'
                      : '无法识别：请粘贴 otpauth:// 开头的链接，或至少 16 位的 Base32 secret。',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: _input.text.trim().isEmpty
                        ? scheme.outline
                        : scheme.error,
                  ),
                ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '二维码只在本机生成，不会上传到服务器或第三方网站。',
                style: AppTextStyles.captionFaint(scheme),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
