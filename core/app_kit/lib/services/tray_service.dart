import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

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

  TrayIcon? _trayIcon;
  MenuItem? _attentionItem;
  int _attentionCount = 0;

  /// 最近一条后台提醒的提示文字；托盘 tooltip 的第二行显示它。
  String? _alert;

  /// 点击托盘「待确认提醒」时回到应用并打开提醒中心。
  void Function()? onOpenAttention;

  /// 保留菜单和菜单项引用，避免 Dart 侧回收后监听失效。
  final List<Object> _retained = <Object>[];
  bool _ready = false;
  bool _quitting = false;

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

  /// Windows 与 macOS 支持驻留；图标资源格式不同（.ico / .png）。
  bool get isSupported => Platform.isWindows || Platform.isMacOS;

  String get _iconAsset =>
      Platform.isMacOS ? _macosIconAsset : _windowsIconAsset;

  Future<void> initialize({
    bool startHidden = false,
    String appLabel = 'DoBuilder',
    String? exitLabel,
  }) async {
    launchHidden = startHidden;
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
      final attentionItem = MenuItem.createWithLabelAndType(
        '待确认提醒',
        MenuItemType.normal,
      );
      final exitItem = MenuItem.createWithLabelAndType(
        exitLabel ?? '退出 $appLabel',
        MenuItemType.normal,
      );
      if (showItem == null || attentionItem == null || exitItem == null) {
        menu.dispose();
        throw StateError('无法创建托盘菜单项');
      }
      showItem.addListener((event) {
        if (event is MenuItemClickedEvent) {
          unawaited(showWindow());
        }
      });
      attentionItem.addListener((event) {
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
      menu.addItem(attentionItem);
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
        ..add(attentionItem)
        ..add(exitItem);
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

  void _refreshAttentionBadge() {
    if (!_ready || _trayIcon == null) {
      return;
    }
    _attentionItem?.label = _attentionCount > 0
        ? '待确认提醒（$_attentionCount）'
        : '待确认提醒';
    final summary = _attentionCount > 0
        ? 'DoBuilder · $_attentionCount 条待确认提醒'
        : 'DoBuilder';
    final alert = _alert;
    _trayIcon!.setTooltip(alert == null ? summary : '$summary\n$alert');
  }

  Future<void> showWindow() async {
    try {
      // 单实例的激活回调可能早于 initialize（启动瞬间就有转发请求进来）。
      if (!_ready) {
        await windowManager.ensureInitialized();
      }
      AppLogger.instance.info('Tray', '显示主窗口');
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
