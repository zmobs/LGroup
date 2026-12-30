import 'dart:io';

import 'package:flutter/material.dart';

import '../data/app_paths.dart';
import '../data/diary_repository.dart';
import '../data/password_repository.dart';
import '../data/project_repository.dart';
import '../modules/dashboard/application/attention_delivery.dart';
import '../modules/dashboard/application/attention_rule_service.dart';
import '../modules/dashboard/application/reminder_service.dart';
import '../services/apps/app_invocation_service.dart';
import '../services/apps/app_manager_service.dart';
import '../services/apps/app_catalog_store.dart';
import '../services/backup/backup_service.dart';
import '../services/chat/account_controller.dart';
import '../services/chat/chat_service.dart';
import '../services/git_status_service.dart';
import '../services/network/network_channel_supervisor.dart';
import '../services/startup_service.dart';
import '../services/update/app_update_controller.dart';
import '../services/vault/vault_folder_service.dart';

/// 应用级依赖集合，由组合根一次性创建。
class AppDependencies {
  const AppDependencies({
    required this.diaryRepository,
    required this.projectRepository,
    required this.dataDirectory,
    this.passwordRepository,
    this.backupService,
    this.vaultFolderService,
    this.appPaths,
    this.gitStatusService,
    this.diaryReminders,
    this.attentionRules,
    this.attentionDelivery,
    this.startupService,
    this.appUpdateController,
    this.appManager,
    this.appInvocation,
    this.appCatalog,
    this.accountController,
    this.chatServiceProvider,
    this.networkSupervisorProvider,
    this.hubEnabled = false,
    this.onRequestUnlock,
    this.onDataDirectoryChanged,
    this.onPrepareDirectorySwitch,
    this.onDirectorySwitchCancelled,
    this.onRestored,
    this.onLock,
    this.onPullReminders,
    this.themeMode = ThemeMode.system,
    this.onThemeModeChanged,
  });

  final DiaryRepository diaryRepository;
  final PasswordRepository? passwordRepository;
  final ProjectRepository projectRepository;
  final BackupService? backupService;
  final VaultFolderService? vaultFolderService;
  final Directory dataDirectory;
  final AppPaths? appPaths;
  final GitStatusService? gitStatusService;
  final ReminderService? diaryReminders;
  final AttentionRuleService? attentionRules;
  final AttentionDelivery? attentionDelivery;
  final StartupService? startupService;

  /// 主终端应用更新控制器：启动静默检查、全局升级提示与设置页共用。
  final AppUpdateController? appUpdateController;

  /// 第三方应用检测与安装服务，全局单一实例。
  final AppManagerService? appManager;

  /// 第三方应用的受控调用服务，与 [appManager] 共用同一份定位逻辑。
  final AppInvocationService? appInvocation;

  /// 应用中心目录：离线快照 + 服务端定义 + 账号订阅。
  ///
  /// 页面、机器人与分身 UI 都从这里取「当前订阅的应用」，不再读代码目录。
  final AppCatalogStore? appCatalog;

  /// 应用级账号状态（登录 / 本机终端 / 设备列表）。
  ///
  /// 由组合根创建，账号对话框、用户聊天室、终端聊天室共用同一份：登录不再是某个
  /// 页面内部的状态。测试宿主没有账号能力时不注入，云端页面按「未登录」渲染。
  final AccountController? accountController;

  /// 主终端合并云端连接提供者（聊天 + 执行共用一条 socket）。
  ///
  /// 由组合根注入；为空时首页退回自建连接，供测试 / 无组合根宿主使用。
  final ChatService? Function()? chatServiceProvider;

  /// 内置网络通道统一监督器提供者；由组合根注入，页面只读快照与触发刷新。
  final NetworkChannelSupervisor? Function()? networkSupervisorProvider;

  /// 主终端中心化开关（`config.json` 的 `hub.enabled`）：开启后聊天页接主终端
  /// 本地 Hub daemon，不再依赖云端账号/连接。
  final bool hubEnabled;

  final Future<bool> Function()? onRequestUnlock;
  final Future<bool> Function(AppPaths paths)? onDataDirectoryChanged;

  /// 复制并切换目录前释放正在使用的数据库/文件句柄。
  final Future<void> Function()? onPrepareDirectorySwitch;

  /// 复制失败时恢复被 [onPrepareDirectorySwitch] 暂停的连接。
  final Future<void> Function()? onDirectorySwitchCancelled;

  final Future<String?> Function(String password)? onRestored;
  final VoidCallback? onLock;

  /// 信息页「拉取最新」：立即只拉一次提醒模块；返回是否已登录并触发同步。
  final Future<bool> Function()? onPullReminders;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeModeChanged;
}

/// 通过 InheritedWidget 向下提供依赖，避免逐层透传构造参数。
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.dependencies, required super.child});

  final AppDependencies dependencies;

  static AppDependencies of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope.of() called without an AppScope ancestor');
    return scope!.dependencies;
  }

  static AppDependencies? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<AppScope>()?.dependencies;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) {
    return oldWidget.dependencies != dependencies;
  }
}
