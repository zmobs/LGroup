import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:dobuilder_app_kit/core/app_confirm.dart';
import 'package:dobuilder_app_kit/core/app_feedback.dart';
import 'package:dobuilder_app_kit/core/design_tokens.dart';
import 'package:dobuilder_app_kit/services/chat/account_controller.dart';
import 'package:dobuilder_app_kit/services/chat/account_service.dart';
import 'package:dobuilder_app_kit/services/chat/local_totp_record.dart';
import 'package:dobuilder_app_kit/widgets/chat_avatar_picker.dart';
import 'package:dobuilder_app_kit/widgets/chat_name_avatar.dart';
import 'package:dobuilder_app_kit/widgets/text_prompt_dialog.dart';

/// 账号对话框：登录 / 邀请兑换 / 我的设备 / 退出登录。
///
/// 账号不是一级导航分区：入口固定在侧栏左下角的账号按钮，点开这个模态框。
/// 未登录时它就是登录框，已登录时是账号信息与设备管理。云端分区未登录时也
/// 弹这个框，登录成功后继续切到用户原本要去的分区。
class AccountPage extends StatefulWidget {
  const AccountPage({
    super.key,
    required this.controller,
    this.serverUrl = '',
    this.onOpenUserRooms,
    this.onOpenTerminalChat,
    this.onOpenTerminalPlatforms,
    this.initialLoginEmail = '',
    this.totpRecordLoader,
    this.onClose,
    this.closeOnSignIn = false,
  });

  /// 全局账号状态（由组合根创建，账号对话框 / 用户聊天室 / 终端聊天室共用）。
  final AccountController controller;

  /// 客户端解析出的 Worker 地址（默认内置域名）；未登录时展示，登录时直接用。
  final String serverUrl;

  /// 登录后跳去用户聊天室（关闭对话框后切分区）。
  final VoidCallback? onOpenUserRooms;

  /// 登录且终端就绪后跳去终端聊天室。
  final VoidCallback? onOpenTerminalChat;

  /// 设备管理（撤销 / 恢复 / 配对 / 名额）都在「终端」页：账号页只读，
  /// 这里只负责指路。
  final VoidCallback? onOpenTerminalPlatforms;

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
  VoidCallback? onOpenUserRooms,
  VoidCallback? onOpenTerminalChat,
  VoidCallback? onOpenTerminalPlatforms,
  bool closeOnSignIn = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AccountPage(
      controller: controller,
      serverUrl: serverUrl,
      initialLoginEmail: initialLoginEmail,
      onOpenUserRooms: onOpenUserRooms,
      onOpenTerminalChat: onOpenTerminalChat,
      onOpenTerminalPlatforms: onOpenTerminalPlatforms,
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
  bool _showInvite = false;

  @override
  void initState() {
    super.initState();
    _email.text = widget.initialLoginEmail;
    widget.controller.addListener(_handleControllerChanged);
    unawaited(_loadDevicesIfNeeded());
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
    setState(() {});
  }

  Future<void> _loadDevicesIfNeeded({bool force = false}) async {
    if (!widget.controller.signedIn) {
      return;
    }
    if (!force && widget.controller.devices.isNotEmpty) {
      return;
    }
    await widget.controller.refreshDevices();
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
      await _loadDevicesIfNeeded(force: true);
      if (!mounted) {
        return;
      }
      if (widget.controller.terminalReady) {
        context.showAppMessage('登录成功，本机终端已就绪');
      } else {
        context.showAppMessage('登录成功，但本机终端还没领取成功，可在本页重试');
      }
      if (widget.closeOnSignIn) {
        widget.onClose?.call();
      }
    } on AccountException catch (error) {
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
      await _loadDevicesIfNeeded(force: true);
      if (!mounted) {
        return;
      }
      context.showAppMessage('邀请已兑换，账号已登录');
      if (setup != null) {
        await _showTotpSetup(setup, title: '邀请已兑换');
      }
      if (widget.closeOnSignIn) {
        widget.onClose?.call();
      }
    } on AccountException catch (error) {
      if (mounted) {
        context.showAppError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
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
    final email = widget.controller.user?.email ?? 'DoBuilder';
    final label = Uri.encodeComponent('DoBuilder:$email');
    final query = Uri(
      queryParameters: <String, String>{
        'secret': secret,
        'issuer': 'DoBuilder',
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
      ..writeln('DoBuilder 认证器配置${oneTime ? '（只显示一次）' : '（来自本机记录）'}')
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
      final code = await widget.controller.service.createInvite(email);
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
    } on AccountException catch (error) {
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
    } on AccountException catch (error) {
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
    } catch (error) {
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
    } catch (error) {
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
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(
                        padding: const EdgeInsets.only(right: AppSpacing.xs),
                        child: controller.signedIn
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

  /// 对话框标题栏：标题 + 当前邮箱 + 登录后操作 + 关闭。
  Widget _buildHeader(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        Icon(Icons.person_rounded, size: 18, color: scheme.primary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          '账号',
          style: TextStyle(
            fontSize: AppTextSizes.title,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        if (controller.signedIn) ...<Widget>[
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              controller.user?.email ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.outline,
              ),
            ),
          ),
        ] else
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

  /// 一行紧凑提示，取代原来的整块引导卡片；点「怎么绑定」看完整说明。
  Widget _buildBindHint(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.qr_code_2, size: 16, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '第一次用？认证器要先绑定',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          TextButton(
            onPressed: _showBindHelp,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            ),
            child: const Text('怎么绑定'),
          ),
        ],
      ),
    );
  }

  /// 绑定说明放在弹窗里：主界面只留一行入口，避免一屏塞五段说明。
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
                  'DoBuilder 账号没有自助注册：二维码（TOTP secret）只在创建账号那一次给出，'
                  '没绑定过就收不到 6 位验证码。',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                _BindStep(
                  title: '主账号（本机做过 bootstrap）',
                  detail: '从本机 owner-bootstrap.json 直接生成二维码',
                ),
                _BindStep(title: '成员（拿到邀请码）', detail: '兑换成功后一次性弹出二维码，当场扫进认证器'),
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
                setState(() => _showInvite = true);
              },
              child: const Text('我有邀请码'),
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
        _buildBindHint(context),
        const SizedBox(height: AppSpacing.md),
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
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.xs,
          children: <Widget>[
            TextButton(
              onPressed: () => setState(() => _showInvite = !_showInvite),
              child: const Text('邀请码兑换'),
            ),
            TextButton(
              onPressed: _showQrForExisting,
              child: const Text('已有二维码'),
            ),
          ],
        ),
        if (_showInvite) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          _buildInviteForm(context),
        ],
        const SizedBox(height: AppSpacing.md),
        Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.4)),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '服务器：${widget.serverUrl}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.outline,
          ),
        ),
      ],
    );
  }

  /// 邀请码兑换：内联小卡片，展开时另一张自动收起。
  Widget _buildInviteForm(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            controller: _invite,
            decoration: const InputDecoration(
              labelText: '邀请码',
              helperText: '由房主或已加入的用户生成，一次性使用',
              isDense: true,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          FilledButton.tonal(
            onPressed: _submitting ? null : _redeem,
            child: const Text('兑换并登录'),
          ),
        ],
      ),
    );
  }

  // ---- 已登录 -------------------------------------------------------------

  Widget _buildSignedIn(BuildContext context) {
    final controller = widget.controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildProfileCard(context),
        const SizedBox(height: AppSpacing.sm),
        _buildTerminalSummary(context),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: () => _openAfterClose(widget.onOpenTerminalChat),
              icon: const Icon(Icons.forum_outlined, size: 16),
              label: const Text('去分身对话'),
            ),
            OutlinedButton.icon(
              onPressed: () => _openAfterClose(widget.onOpenUserRooms),
              icon: const Icon(Icons.groups_outlined, size: 16),
              label: const Text('去用户聊天室'),
            ),
            TextButton.icon(
              onPressed: _inviteUser,
              icon: const Icon(Icons.person_add_alt_1, size: 16),
              label: const Text('邀请用户'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: <Widget>[
            _SectionTitle(title: '我的设备'),
            const Spacer(),
            if (widget.onOpenTerminalPlatforms != null)
              TextButton.icon(
                onPressed: () =>
                    _openAfterClose(widget.onOpenTerminalPlatforms),
                icon: const Icon(Icons.devices_other_outlined, size: 16),
                label: const Text('去终端管理'),
              ),
            IconButton(
              tooltip: '刷新设备列表',
              onPressed: controller.devicesLoading
                  ? null
                  : () => unawaited(controller.refreshDevices()),
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Text(
            '这里只显示当前有效的设备；分身的新增、配对、恢复与删除都在「终端」页。',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        ),
        _buildDevices(context),
        const SizedBox(height: AppSpacing.md),
        _buildDetails(context),
      ],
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
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            scheme.primary.withValues(alpha: 0.16),
            scheme.surfaceContainerLow,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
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
                        radius: 28,
                      ),
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: scheme.surface, width: 2),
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
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            name.isEmpty ? '未设置昵称' : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.titleLarge,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                          ),
                          child: Text(
                            isOwner ? '主账号' : '成员',
                            style: TextStyle(
                              fontSize: AppTextSizes.caption,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '修改昵称',
                          onPressed: _editDisplayName,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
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
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 本机终端一行：图标 + 标题 + 右侧状态 / 操作。
  Widget _buildTerminalSummary(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final Widget icon;
    final Widget status;
    switch (controller.terminalPhase) {
      case AccountTerminalPhase.provisioning:
        icon = const SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
        status = Text(
          '领取中…',
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: scheme.onSurfaceVariant,
          ),
        );
      case AccountTerminalPhase.ready:
        icon = Icon(Icons.dns_outlined, size: 16, color: scheme.primary);
        final limits = controller.terminalLimits;
        status = Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '已就绪',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.primary,
              ),
            ),
            if (limits != null) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              Text(
                '分身实例 ${limits.used}/${limits.satellites}',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.outline,
                ),
              ),
            ],
          ],
        );
      case AccountTerminalPhase.failed:
        return _TerminalBar(
          icon: Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: scheme.error,
          ),
          title: controller.terminalError.isEmpty
              ? '本机终端领取失败'
              : controller.terminalError,
          titleColor: scheme.error,
          trailing: TextButton(
            onPressed: () => unawaited(controller.ensureTerminal()),
            child: const Text('重试领取'),
          ),
        );
      case AccountTerminalPhase.idle:
        icon = Icon(Icons.dns_outlined, size: 16, color: scheme.outline);
        status = Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '未领取',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.outline,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            TextButton(
              onPressed: () => unawaited(controller.ensureTerminal()),
              child: const Text('立即领取'),
            ),
          ],
        );
    }
    return _TerminalBar(icon: icon, title: '本机终端', trailing: status);
  }

  /// 诊断信息折叠区：普通用户平时不看，排查时再展开。
  Widget _buildDetails(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    final device = controller.device;
    final terminal = controller.terminal;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Material(
        color: scheme.surfaceContainerLow,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            childrenPadding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            leading: Icon(
              Icons.info_outline_rounded,
              size: 16,
              color: scheme.outline,
            ),
            title: Text(
              '详细信息',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            children: <Widget>[
              _KeyValue(label: '服务器', value: controller.serverUrl),
              if (device != null)
                _KeyValue(label: '设备标识', value: device.deviceId),
              if (terminal != null) ...<Widget>[
                _KeyValue(label: '终端 ID', value: terminal.terminalId),
                _KeyValue(label: '房间', value: terminal.room),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDevices(BuildContext context) {
    final controller = widget.controller;
    final scheme = Theme.of(context).colorScheme;
    if (controller.devicesLoading && controller.devices.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (controller.devicesError.isNotEmpty) {
      return Text(
        controller.devicesError,
        style: TextStyle(fontSize: AppTextSizes.caption, color: scheme.error),
      );
    }
    if (controller.devices.isEmpty) {
      return Text(
        '还没有设备记录。',
        style: TextStyle(fontSize: AppTextSizes.caption, color: scheme.outline),
      );
    }
    final currentId = controller.device?.deviceId ?? '';
    return Column(
      children: <Widget>[
        for (final device in controller.devices)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: _DeviceTile(
              device: device,
              current:
                  device.deviceId.isNotEmpty && device.deviceId == currentId,
            ),
          ),
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.device, required this.current});

  final AccountDevice device;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kind = device.isPrimary
        ? (device.active ? '主终端 · 激活中' : '主终端 · 待机')
        : device.isSatellite
        ? '分身'
        : '旧版终端';
    final status = device.online ? '在线' : '离线';
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            device.isPrimary ? Icons.computer_rounded : Icons.dns_outlined,
            size: 20,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${device.name}${current ? ' · 本机' : ''}',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$kind · $status'
                  '${device.platform.isEmpty ? '' : ' · ${device.platform}'}'
                  '${device.hostname.isEmpty ? '' : ' · ${device.hostname}'}',
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 已登录状态下头像右侧的更多操作；退出与删号都要二次确认。
enum _AccountMenuAction { logout, logoutAll, deleteAccount }

/// 一行状态条：图标 + 标题 + 右侧状态或操作。
class _TerminalBar extends StatelessWidget {
  const _TerminalBar({
    required this.icon,
    required this.title,
    this.titleColor,
    this.trailing,
  });

  final Widget icon;
  final String title;
  final Color? titleColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.md),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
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
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: titleColor ?? scheme.onSurface,
              ),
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

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Text(
      title,
      style: TextStyle(
        fontSize: AppTextSizes.title,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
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
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.outline,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.outline,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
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
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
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
      final label = Uri.encodeComponent('DoBuilder');
      return 'otpauth://totp/$label?secret=$secret&issuer=DoBuilder'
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
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.outline,
                ),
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
