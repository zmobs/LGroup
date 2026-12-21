import 'dart:io';

import 'package:dobuilder_app_core/app_core.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

export 'package:dobuilder_app_core/app_core.dart'
    show AppLaunchResult, AppLaunchRunner, LaunchTarget, defaultAppLaunchRunner;

/// 可启动程序清单的 Flutter 侧包装。
///
/// 模型、校验与 JSON 存储都在 `packages/app_core`（daemon 与 Flutter 共用一份）；
/// 这里只负责 ChangeNotifier、日志和 `<数据目录>/chat/launch_targets.json` 的绑定。
class LaunchTargetStore extends ChangeNotifier {
  LaunchTargetStore();

  /// 界面、BotCapabilities 与测试共用的一份清单。
  static final LaunchTargetStore instance = LaunchTargetStore();

  static const int maxTargets = LaunchTargetStoreCore.maxTargets;
  static const int maxNameLength = LaunchTargetStoreCore.maxNameLength;
  static const int maxArgs = LaunchTargetStoreCore.maxArgs;
  static const int maxArgLength = LaunchTargetStoreCore.maxArgLength;

  LaunchTargetStoreCore? _core;

  bool get isReady => _core != null;

  List<LaunchTarget> get all => _core?.all ?? const <LaunchTarget>[];

  List<LaunchTarget> forPlatform([String? platform]) =>
      _core?.forPlatform(platform) ?? const <LaunchTarget>[];

  LaunchTarget? find(String query, {String? platform}) =>
      _core?.find(query, platform: platform);

  Future<void> init(Directory dataDirectory) async {
    final core = LaunchTargetStoreCore(
      file: File(p.join(dataDirectory.path, 'chat', 'launch_targets.json')),
    );
    await core.load();
    _core = core;
    notifyListeners();
    if (core.lastError.isNotEmpty) {
      AppLogger.instance.warn('RemoteBot', core.lastError);
    }
  }

  /// 添加一条启动项；参数不合法时抛 [ArgumentError]，由界面提示。
  Future<LaunchTarget> add({
    required String name,
    required String path,
    List<String> args = const <String>[],
    String? platform,
  }) async {
    final core = _core;
    if (core == null) {
      throw StateError('数据目录还没就绪');
    }
    final target = await core.add(
      name: name,
      path: path,
      args: args,
      platform: platform,
    );
    notifyListeners();
    AppLogger.instance.info(
      'RemoteBot',
      '新增可启动程序：${target.id}（${target.path}）',
    );
    return target;
  }

  Future<void> remove(String id) async {
    final core = _core;
    if (core == null) {
      return;
    }
    await core.remove(id);
    notifyListeners();
    AppLogger.instance.info('RemoteBot', '移除可启动程序：$id');
  }
}
