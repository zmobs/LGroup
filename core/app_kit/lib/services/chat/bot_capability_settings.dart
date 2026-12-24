import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import 'bot_capability_catalog.dart';

/// 设备能力开关的本地存储。
///
/// 只保存「用户改过的项」：没改过的按 [BotCapabilityInfo.enabledByDefault] 取默认值。
/// 这样以后新增能力时，老配置既不会被当成「全部关闭」，也不会把新的隐私能力
/// 悄悄打开。文件放在 `<数据目录>/chat/bot_capabilities.json`。
class BotCapabilitySettings extends ChangeNotifier {
  BotCapabilitySettings({this.forceAll = false});

  /// 分身端没有能力开关界面：忽略本地开关与目录默认值，一律视为开启。
  final bool forceAll;

  /// 常驻代理与界面共用的一份设置。
  static final BotCapabilitySettings instance = BotCapabilitySettings();

  static const String _fileName = 'bot_capabilities.json';
  static const int _version = 1;

  /// 默认对话能力回滚开关（方案 §9）：默认开，显式写 false 即回到「可对话
  /// 完全由账号订阅应用决定」的旧行为。
  ///
  /// 不在能力目录里，也不受 [forceAll] 影响：分身端没有开关界面，但显式
  /// 关闭该键后仍必须尊重，否则回滚开关在分身端会失效。
  static const String dialogDefaultEngineKey = 'dialog.defaultEngine.enabled';

  bool get dialogDefaultEngineEnabled =>
      _overrides[dialogDefaultEngineKey] ?? true;

  /// 用户显式改过的开关；值 `true` 表示打开，`false` 表示关闭。
  final Map<String, bool> _overrides = <String, bool>{};

  File? _file;

  File? get file => _file;

  /// 是否已经绑定数据目录；未绑定时只在内存里生效（测试、启动早期）。
  bool get isReady => _file != null;

  /// 当前一共有多少项能力处于开启状态（界面上用来显示概览）。
  int get enabledCount =>
      kBotCapabilityCatalog.where((info) => isEnabled(info.id)).length;

  bool isEnabled(String id) {
    final info = botCapabilityInfo(id);
    // 分身端没有开关界面，普通能力一律放行；但 sensitive（进程、网络、
    // 软件清单、凭据读取）仍保留“默认关闭”，只能靠显式覆盖打开，避免
    // forceAll 把隐私能力整体打开。
    if (forceAll && info?.risk != BotCapabilityRisk.sensitive) {
      return true;
    }
    final override = _overrides[id];
    if (override != null) {
      return override;
    }
    return info?.enabledByDefault ?? true;
  }

  /// 用户是否显式改过这一项（用于界面显示「已修改」）。
  bool isOverridden(String id) => _overrides.containsKey(id);

  Future<void> init(Directory dataDirectory) async {
    try {
      final directory = Directory(p.join(dataDirectory.path, 'chat'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, _fileName));
      _file = file;
      _overrides.clear();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          final enabled = decoded is Map ? decoded['enabled'] : null;
          if (enabled is Map) {
            for (final entry in enabled.entries) {
              final value = entry.value;
              if (value is bool) {
                _overrides['${entry.key}'] = value;
              }
            }
          }
        }
      }
      notifyListeners();
    } catch (error, stackTrace) {
      _file = null;
      AppLogger.instance.warn(
        'RemoteBot',
        '读取设备能力开关失败，按默认值处理',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// 切换一项能力；与默认值相同的修改会被清理掉，保持配置文件最小。
  Future<void> setEnabled(String id, bool enabled) async {
    final defaultValue = botCapabilityInfo(id)?.enabledByDefault ?? true;
    if (enabled == defaultValue) {
      _overrides.remove(id);
    } else {
      _overrides[id] = enabled;
    }
    notifyListeners();
    await _persist();
    AppLogger.instance.info('RemoteBot', '设备能力${enabled ? '开启' : '关闭'}：$id');
  }

  Future<void> resetToDefaults() async {
    _overrides.clear();
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    final file = _file;
    if (file == null) {
      return;
    }
    try {
      await writeStringAtomically(
        file,
        jsonEncode(<String, dynamic>{
          'version': _version,
          'enabled': _overrides,
        }),
      );
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '保存设备能力开关失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
