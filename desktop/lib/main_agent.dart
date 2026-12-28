import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:lgroup_chat_core/lgroup_chat_core.dart' show ChatClientInfo;
import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/core/app_info.dart';
import 'package:lgroup_app_kit/core/app_lifecycle_tracker.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/secret_protector.dart';

import 'screens/agent/agent_app.dart';

import 'package:lgroup_app_kit/services/agent/agent_runtime.dart';
import 'package:lgroup_app_kit/services/components/browser_window_service.dart';
import 'package:lgroup_app_kit/services/components/cef_browser_bridge.dart';
import 'package:lgroup_app_kit/services/components/media_provider_service.dart';
import 'package:lgroup_app_kit/widgets/browser/browser_provider_chooser.dart';
import 'package:lgroup_app_kit/widgets/media_provider_chooser.dart';
import 'package:lgroup_app_kit/widgets/browser/browser_window.dart';
import 'package:lgroup_app_kit/services/agent/agent_settings.dart';
import 'package:lgroup_app_kit/services/agent/satellite_paths.dart';
import 'package:lgroup_app_kit/services/single_instance_service.dart';
import 'package:lgroup_app_kit/services/tray_service.dart';

/// 分身端入口：无数据、无解锁、无备份的后台执行节点。
///
/// 与主力端共享 `services/chat`、`BotCapabilities`、应用与任务服务，但不装配
/// 任何数据层：目录里只有配置、凭据、日志、任务、提醒与应用注册。
Future<void> main(List<String> args) async {
  // 绑定与 runApp 必须在同一个 zone 里初始化，否则调试模式每次启动都会报
  // Zone mismatch。这里把整个启动流程（含 binding）放进同一个 zone。
  await runZonedGuarded<Future<void>>(() => _bootstrap(args), (
    error,
    stackTrace,
  ) {
    AppLogger.instance.error(
      'Zone',
      '未捕获的异步异常',
      error: error,
      stackTrace: stackTrace,
    );
    stderr.writeln('[agent] 未捕获异常：$error');
  });
}

Future<void> _bootstrap(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  ChatClientInfo.configureForCurrentHost(
    name: 'lgroup-agent',
    version: AppInfo.clientVersion,
  );
  AppLifecycleTracker.instance.attach();
  BrowserWindowLaunch.launcher = InAppBrowserWindowLauncher();
  final cefBridge = MethodChannelCefBrowserBridge();
  BrowserCefLaunch.bridge = cefBridge;
  BrowserCefLaunch.launcher = CefBrowserWindowLauncher(bridge: cefBridge);
  BrowserProviderChoice.chooser = InAppBrowserProviderChooser();
  MediaProviderChoice.chooser = InAppMediaProviderChooser();

  // 日志先于一切初始化：读钥匙串、抢单实例锁都可能长时间卡住，
  // 一旦卡在这些步骤里，没有日志就等于没有任何排查线索。
  final agentRoot = resolveSatelliteRoot();
  await agentRoot.create(recursive: true);
  await AppLogger.instance.init(agentRoot);
  AppLogger.instance.info(
    'Agent',
    'LGroup ${AppArtifact.satellite.label}启动，目录：${agentRoot.path}',
  );

  // macOS 的密钥需要先拿到钥匙串主密钥，之后读配置才能解密。
  //
  // 钥匙串可能弹授权框（例如换过签名）：这里超时后继续启动，界面会提示
  // 凭据无法加密保存，而不是留一个永远空白的窗口。
  String? startupWarning;
  try {
    await SecretProtector.initialize().timeout(const Duration(seconds: 8));
  } catch (error, stackTrace) {
    startupWarning = '钥匙串主密钥不可用：请在系统弹窗里点「始终允许」，终端凭据暂时无法加密保存或解密';
    AppLogger.instance.warn(
      'Agent',
      '读取钥匙串主密钥失败，继续以降级模式启动',
      error: error,
      stackTrace: stackTrace,
    );
  }
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  // 独立单实例：状态目录与端口都和主力端不同，同机安装也不会互相挤掉。
  final singleInstance = SingleInstanceService(agentRoot, 47831);
  var isPrimary = await singleInstance.tryStartPrimary();
  if (!isPrimary) {
    try {
      await singleInstance.activatePrimaryWindow();
    } catch (_) {
      // macOS 侧没有窗口激活通道，忽略即可。
    }
    // 上次异常退出可能留下残留锁：清理后重试一次，仍失败才认为已有实例在跑。
    isPrimary = await singleInstance.retryAfterStaleLock();
    if (!isPrimary) {
      exit(0);
    }
  }

  FlutterError.onError = (details) {
    AppLogger.instance.error(
      'Flutter',
      '未处理的界面异常：${details.library}',
      error: details.exception,
      stackTrace: details.stack,
    );
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    AppLogger.instance.error(
      'Platform',
      '未处理的平台异常',
      error: error,
      stackTrace: stackTrace,
    );
    return true;
  };

  final settings = AgentSettings(agentRoot);
  final runtime = AgentRuntime(settings: settings);
  try {
    await runtime.start();
  } catch (error, stackTrace) {
    AppLogger.instance.error(
      'Agent',
      '分身启动失败',
      error: error,
      stackTrace: stackTrace,
    );
  }

  // 先把界面挂上去，再初始化托盘：window_manager 的 show 依赖引擎已经出帧，
  // 反过来的顺序在 macOS 上会让窗口一直不出现。
  runApp(
    AgentApp(
      runtime: runtime,
      settings: settings,
      startupWarning: startupWarning,
    ),
  );

  final startHidden = args.contains('--autostart');
  await TrayService.instance.initialize(
    startHidden: startHidden,
    appLabel: 'LGroup 分身',
    exitLabel: '退出 LGroup 分身',
  );
  // 已有实例运行时再次启动，把托盘里藏着的主窗口叫回来。
  singleInstance.setActivationHandler(() {
    unawaited(TrayService.instance.showWindow());
  });
  if (!startHidden) {
    await TrayService.instance.showWindow();
  }
}
