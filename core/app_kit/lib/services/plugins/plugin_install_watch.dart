import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:path/path.dart' as p;

/// 监听管理台（独立进程）改写过的本机状态文件。
///
/// 管理台与主程序是两个进程：管理台装/停/卸载插件或改应用高级设置时，主程序
/// 手里的目录与配置都是旧的。这里按文件签名（存在性 + mtime + 大小）轮询，
/// 变化时回调，由调用方决定怎么热加载（插件目录 reload / 应用页重新检测）。
///
/// 只监听两个「管理面」文件，不做通用文件监视：
/// - `<数据Dir>/plugins/installed.json`
/// - `<数据Dir>/apps/config.json`
class LocalManageWatch {
  LocalManageWatch({
    required Directory dataDirectory,
    this.interval = const Duration(seconds: 2),
    this.onPluginsChanged,
    this.onAppsConfigChanged,
  }) : _pluginsFile = File(
         p.join(dataDirectory.path, 'plugins', 'installed.json'),
       ),
       _appsConfigFile = File(
         p.join(dataDirectory.path, 'apps', 'config.json'),
       );

  final Duration interval;
  final VoidCallback? onPluginsChanged;
  final VoidCallback? onAppsConfigChanged;

  final File _pluginsFile;
  final File _appsConfigFile;

  Timer? _timer;
  String _pluginsSignature = '';
  String _appsSignature = '';

  /// 开始轮询；重复调用只保留一个定时器。
  ///
  /// flutter_test 里不启动真实定时器：周期定时器会让 widget 测试在收尾阶段
  /// 一直有待处理任务（表现为整条用例超时）。测试要验证行为请直接调
  /// [checkNow]。
  void start() {
    if (_timer != null || _runningInTest) {
      return;
    }
    _pluginsSignature = _signatureOf(_pluginsFile);
    _appsSignature = _signatureOf(_appsConfigFile);
    _timer = Timer.periodic(interval, (_) => unawaited(checkNow()));
  }

  /// flutter_test 会在测试进程里设置 `FLUTTER_TEST=true`。
  static bool get _runningInTest =>
      Platform.environment['FLUTTER_TEST'] == 'true';

  /// 立即比对一次（测试与「窗口重新获得焦点」时用）。
  Future<void> checkNow() async {
    final plugins = _signatureOf(_pluginsFile);
    if (plugins != _pluginsSignature) {
      _pluginsSignature = plugins;
      onPluginsChanged?.call();
    }
    final apps = _signatureOf(_appsConfigFile);
    if (apps != _appsSignature) {
      _appsSignature = apps;
      onAppsConfigChanged?.call();
    }
  }

  /// 停止轮询并丢弃定时器；可以再次 [start]。
  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// `存在性|mtime|大小`；读不到时用空串（文件被删也算一次变化）。
  String _signatureOf(File file) {
    try {
      if (!file.existsSync()) {
        return '';
      }
      final stat = file.statSync();
      return '1|${stat.modified.millisecondsSinceEpoch}|${stat.size}';
    } on FileSystemException {
      return '';
    }
  }
}
