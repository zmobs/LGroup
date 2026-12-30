import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import '../core/app_logger.dart';
import '../core/pending_save_registry.dart';

/// 把主窗口最小化到系统托盘。
///
/// 最小化或点击关闭按钮后窗口会隐藏并保留进程，托盘图标单击可恢复；
/// 托盘菜单提供「显示主窗口」和「退出」。仅从托盘选择「退出」才会真正退出进程。
class TrayService with WindowListener {
  TrayService._();

  static final TrayService instance = TrayService._();

  static const String _windowsIconAsset = 'assets/tray_icon.ico';
  static const String _macosIconAsset = 'assets/tray_icon_macos.png';

  /// 分身端在 macOS 菜单栏用独立图标，跟主终端区分开。
  static const String _macosSatelliteIconAsset =
      'assets/tray_icon_satellite_macos.png';
  static const String _windowsAlertIconAsset = 'assets/tray_icon_alert.ico';
  static const String _macosAlertIconAsset = 'assets/tray_icon_alert_macos.png';

  TrayIcon? _trayIcon;
  MenuItem? _attentionItem;
  int _attentionCount = 0;

  /// 最近一条后台提醒的提示文字；托盘 tooltip 的第二行显示它。
  String? _alert;

  /// 聊天消息到达的提示文字与未读数；与提醒分开，互不覆盖。
  String? _chatAlert;
  int _chatUnread = 0;

  /// 本机命令行请求权限确认时的提示文字；与聊天提醒分开，互不覆盖。
  String? _confirmAlert;

  /// 聊天提醒的图标闪烁：QQ 那样交替两个图标，直到用户把窗口拉回来。
  Timer? _flashTimer;
  bool _flashOn = false;

  /// 点击托盘「待确认提醒」时回到应用并打开提醒中心。
  void Function()? onOpenAttention;

  /// 保留菜单和菜单项引用，避免 Dart 侧回收后监听失效。
  final List<Object> _retained = <Object>[];
  bool _ready = false;
  bool _quitting = false;

  /// 托盘 tooltip 与默认退出项使用的应用名。
  String _appLabel = 'LGroup';

  /// 窗口当前是否被隐藏到托盘（最小化 / 关闭按钮 / 开机静默启动）。
  ///
  /// 应用生命周期在桌面端不一定跟着窗口可见性走，提醒投递把这里也当作
  /// 「不在前台」的判据，避免窗口藏在托盘里还把提醒当成用户看得见。
  bool get isWindowHidden => _windowHidden || (launchHidden && !_windowShown);

  /// 本次进程是否以「静默启动」拉起（开机自启）。
  ///
  /// 必须在 [initialize] 之前赋值：启动补偿的提醒在窗口真正显示出来之前
  /// 就要按后台处理，否则开机静默启动时它们会以为用户看得见。
  bool launchHidden = false;

  bool _windowHidden = false;
  bool _windowShown = false;

  /// 主窗口当前是否获得焦点；没收到过焦点事件时按「有焦点」处理，避免启动瞬间
  /// 把用户看得见的窗口当成后台。
  bool _windowFocused = true;

  /// 窗口有焦点（用户正在用它）。托盘闪烁只在没有焦点时做。
  bool get isWindowFocused => _windowFocused;

  /// Windows 与 macOS 支持驻留；图标资源格式不同（.ico / .png）。
  bool get isSupported => Platform.isWindows || Platform.isMacOS;

  String get _iconAsset => Platform.isMacOS
      ? (isSatelliteArtifact ? _macosSatelliteIconAsset : _macosIconAsset)
      : _windowsIconAsset;

  String get _alertIconAsset =>
      Platform.isMacOS ? _macosAlertIconAsset : _windowsAlertIconAsset;

  Future<void> initialize({
    bool startHidden = false,
    String appLabel = 'LGroup',
    String? exitLabel,
    bool showAttentionItem = true,
  }) async {
    launchHidden = startHidden;
    _appLabel = appLabel;
    if (!isSupported || _ready) {
      return;
    }

    TrayIcon? icon;
    try {
      await windowManager.ensureInitialized();
      windowManager.addListener(this);
      // 拦截关闭按钮，改为隐藏到托盘，保留进程。
      await windowManager.setPreventClose(true);
      icon = TrayIcon.create();
      if (icon == null) {
        throw StateError('无法创建托盘图标');
      }

      final image = ImageAsset.fromAsset(_iconAsset);
      if (image == null) {
        throw StateError('无法加载托盘图标资源：$_iconAsset');
      }
      icon.icon = image;
      icon.setTooltip(appLabel);

      final menu = Menu.create();
      if (menu == null) {
        throw StateError('无法创建托盘菜单');
      }
      final showItem = MenuItem.createWithLabelAndType(
        '显示主窗口',
        MenuItemType.normal,
      );
      final attentionItem = showAttentionItem
          ? MenuItem.createWithLabelAndType('待确认信息', MenuItemType.normal)
          : null;
      final exitItem = MenuItem.createWithLabelAndType(
        exitLabel ?? '退出 $appLabel',
        MenuItemType.normal,
      );
      if (showItem == null ||
          (showAttentionItem && attentionItem == null) ||
          exitItem == null) {
        menu.dispose();
        throw StateError('无法创建托盘菜单项');
      }
      showItem.addListener((event) {
        if (event is MenuItemClickedEvent) {
          unawaited(showWindow());
        }
      });
      attentionItem?.addListener((event) {
        if (event is MenuItemClickedEvent) {
          unawaited(showWindow());
          onOpenAttention?.call();
        }
      });
      exitItem.addListener((event) {
        if (event is MenuItemClickedEvent) {
          unawaited(exitApp());
        }
      });
      menu.addItem(showItem);
      if (attentionItem != null) {
        menu.addItem(attentionItem);
      }
      menu.addSeparator();
      menu.addItem(exitItem);
      icon.setContextMenu(menu);
      // 默认触发方式是「不自动弹出」，必须显式指定右键，否则托盘右键没有菜单。
      icon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);

      icon.addListener(_handleTrayEvent);
      if (!icon.setVisible(true)) {
        menu.dispose();
        throw StateError('托盘图标无法显示');
      }

      _trayIcon = icon;
      _attentionItem = attentionItem;
      _retained
        ..add(menu)
        ..add(showItem)
        ..add(exitItem);
      final retainedAttention = attentionItem;
      if (retainedAttention != null) {
        _retained.add(retainedAttention);
      }
      _ready = true;
      _refreshAttentionBadge();
      AppLogger.instance.info('Tray', '系统托盘已启用，最小化后可从托盘恢复');

      if (startHidden) {
        // 开机自启动时不打扰用户，直接驻留托盘；托盘不可用时保持窗口可见。
        try {
          await windowManager.waitUntilReadyToShow(null, () async {
            if (_ready) {
              await windowManager.hide();
              _windowHidden = true;
            }
          });
        } catch (error, stackTrace) {
          AppLogger.instance.error(
            'Tray',
            '开机自启动隐藏窗口失败，将继续显示主窗口',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
    } catch (error, stackTrace) {
      icon?.dispose();
      // 关闭拦截可能已经生效：托盘没建起来时必须放开，否则（×）会失效。
      try {
        await windowManager.setPreventClose(false);
      } catch (_) {}
      AppLogger.instance.error(
        'Tray',
        '系统托盘初始化失败，最小化将保持普通行为',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _handleTrayEvent(TrayIconEvent event) {
    switch (event) {
      case TrayIconClickedEvent():
      case TrayIconDoubleClickedEvent():
        unawaited(showWindow());
      case TrayIconRightClickedEvent():
        break;
    }
  }

  @override
  void onWindowMinimize() {
    if (!_ready) {
      return;
    }
    unawaited(_hideToTray());
  }

  @override
  void onWindowClose() {
    if (!_ready || _quitting) {
      return;
    }
    // 关闭按钮不退出进程，而是隐藏到托盘，保持单实例与进程驻留。
    unawaited(_hideToTray());
  }

  @override
  void onWindowFocus() {
    _windowFocused = true;
    // 窗口回到前台（含从托盘恢复）就不再闪：与 QQ 的“点开即停”一致。
    stopChatAttention();
  }

  @override
  void onWindowBlur() {
    _windowFocused = false;
  }

  Future<void> _hideToTray() async {
    try {
      await windowManager.hide();
      _windowHidden = true;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tray',
        '隐藏窗口到托盘失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 更新托盘上的待确认提醒数量；没有托盘时不产生副作用。
  void setAttentionCount(int count) {
    final normalized = count < 0 ? 0 : count;
    if (normalized == _attentionCount && _attentionItem != null) {
      return;
    }
    _attentionCount = normalized;
    // 提醒都处理完了就别再显示最后一条的内容，避免托盘里留着过期提示。
    if (normalized == 0) {
      _alert = null;
    }
    _refreshAttentionBadge();
  }

  /// 后台提醒的托盘兜底：改写提示文字，点击托盘菜单仍回到提醒中心。
  void notifyAttention(String title, String message) {
    if (!_ready || _trayIcon == null) {
      return;
    }
    final brief = message.length > 60
        ? '${message.substring(0, 60)}…'
        : message;
    _alert = brief.isEmpty ? title : '$title：$brief';
    _refreshAttentionBadge();
  }

  /// 聊天消息到达：tooltip 写摘要，托盘图标按 QQ 的方式闪烁。
  ///
  /// 不并入 [setAttentionCount]：聊天未读不是「待确认提醒」，混进菜单角标
  /// 会让用户以为要处理提醒。闪烁一直持续到窗口被拉回前台（[showWindow] /
  /// 焦点回归），中途再来消息只更新文案与条数，不重启动画。
  void flashChatAttention(int count, String preview) {
    if (!_ready || _trayIcon == null) {
      return;
    }
    final unread = count <= 0 ? 1 : count;
    _chatUnread = unread;
    final text = preview.trim();
    final brief = text.length > 60 ? '${text.substring(0, 60)}…' : text;
    _chatAlert = brief.isEmpty
        ? '智能对话：$unread 条新消息'
        : '智能对话：$unread 条新消息 · $brief';
    _refreshAttentionBadge();
    _startFlashIcon();
  }

  /// 本机 CLI 请求权限确认：tooltip 写摘要并让托盘图标闪烁。
  ///
  /// 与聊天闪烁分开管理：窗口重新获得焦点只停聊天（[onWindowFocus]），
  /// 这个闪烁要持续到确认框关闭，由调用方显式 [stopConfirmAttention]。
  void flashConfirmAttention(String title, String message) {
    if (!_ready || _trayIcon == null) {
      return;
    }
    final brief = message.length > 60
        ? '${message.substring(0, 60)}…'
        : message;
    _confirmAlert = brief.isEmpty ? title : '$title：$brief';
    _refreshAttentionBadge();
    _startFlashIcon();
  }

  /// 停止 CLI 权限确认的闪烁与提示（确认框关闭时调用）。
  void stopConfirmAttention() {
    if (_confirmAlert == null) {
      return;
    }
    _confirmAlert = null;
    if (_chatAlert == null) {
      _stopFlashIcon();
    }
    _refreshAttentionBadge();
  }

  /// 停止聊天闪烁并清掉聊天提示（窗口回到前台时调用）。
  void stopChatAttention() {
    final hadState = _flashTimer != null || _chatAlert != null;
    _chatAlert = null;
    _chatUnread = 0;
    // 还有 CLI 确认在等用户处理时，托盘要继续闪。
    if (_confirmAlert == null) {
      _stopFlashIcon();
    }
    if (hadState) {
      _refreshAttentionBadge();
    }
  }

  void _startFlashIcon() {
    if (!_ready || _trayIcon == null) {
      return;
    }
    _ensureFlashTimer();
    if (!_flashOn) {
      _flashOn = true;
      final alert = ImageAsset.fromAsset(_alertIconAsset);
      if (alert != null) {
        _trayIcon!.icon = alert;
      }
    }
  }

  void _stopFlashIcon() {
    _flashTimer?.cancel();
    _flashTimer = null;
    if (_flashOn) {
      _flashOn = false;
      final normal = ImageAsset.fromAsset(_iconAsset);
      if (normal != null && _trayIcon != null) {
        _trayIcon!.icon = normal;
      }
    }
  }

  void _ensureFlashTimer() {
    final existing = _flashTimer;
    if (existing != null && existing.isActive) {
      return;
    }
    _flashTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      final icon = _trayIcon;
      if (icon == null) {
        return;
      }
      _flashOn = !_flashOn;
      final next = ImageAsset.fromAsset(
        _flashOn ? _alertIconAsset : _iconAsset,
      );
      if (next != null) {
        icon.icon = next;
      }
    });
  }

  void _refreshAttentionBadge() {
    if (!_ready || _trayIcon == null) {
      return;
    }
    _attentionItem?.label = _attentionCount > 0
        ? '待确认信息（$_attentionCount）'
        : '待确认信息';
    var summary = _attentionCount > 0
        ? '$_appLabel · $_attentionCount 条待确认信息'
        : _appLabel;
    if (_chatUnread > 0) {
      summary = '$summary · $_chatUnread 条新消息';
    }
    final lines = <String>[summary];
    final alert = _alert;
    if (alert != null) {
      lines.add(alert);
    }
    final chatAlert = _chatAlert;
    if (chatAlert != null) {
      lines.add(chatAlert);
    }
    final confirmAlert = _confirmAlert;
    if (confirmAlert != null) {
      lines.add(confirmAlert);
    }
    _trayIcon!.setTooltip(lines.join('\n'));
  }

  Future<void> showWindow() async {
    try {
      // 单实例的激活回调可能早于 initialize（启动瞬间就有转发请求进来）。
      if (!_ready) {
        await windowManager.ensureInitialized();
      }
      AppLogger.instance.info('Tray', '显示主窗口');
      _windowFocused = true;
      stopChatAttention();
      await windowManager.show();
      await windowManager.focus();
      _windowHidden = false;
      _windowShown = true;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tray',
        '从托盘恢复窗口失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> exitApp() async {
    if (_quitting) {
      return;
    }
    _quitting = true;
    try {
      _ready = false;
      _flashTimer?.cancel();
      _flashTimer = null;
      _flashOn = false;
      _chatAlert = null;
      _chatUnread = 0;
      _confirmAlert = null;
      try {
        await windowManager.setPreventClose(false);
      } catch (_) {}
      windowManager.removeListener(this);
      final icon = _trayIcon;
      _trayIcon = null;
      _attentionItem = null;
      _retained.clear();
      icon?.dispose();
      // 触发一次生命周期回调，让日记等页面处理未落盘的编辑内容。
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );
      await PendingSaveRegistry.flushAll(timeout: const Duration(seconds: 5));
      await windowManager.destroy();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Tray',
        '退出应用失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
