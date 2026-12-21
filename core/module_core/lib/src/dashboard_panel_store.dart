import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 数据大盘面板配置：顶部实时面板选中的面板 id 与顺序。
///
/// 只保存 id 列表（未知 id 由前端按本机目录过滤，不在这里裁剪）：跨设备
/// 同步时某台设备没装某个插件，也不该在写回时把别的设备的面板删掉。
class DashboardPanelPrefs {
  const DashboardPanelPrefs({this.homePanelIds = const <String>[]});

  static const int currentVersion = 1;

  final List<String> homePanelIds;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': currentVersion,
    'homePanelIds': homePanelIds,
  };

  /// 非字符串 / 空白 / 重复的 id 忽略，保留原顺序。
  static DashboardPanelPrefs fromJson(Map<Object?, Object?> raw) {
    final rawIds = raw['homePanelIds'];
    final ids = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        if (item is! String) {
          continue;
        }
        final id = item.trim();
        if (id.isNotEmpty && !ids.contains(id)) {
          ids.add(id);
        }
      }
    }
    return DashboardPanelPrefs(homePanelIds: List.unmodifiable(ids));
  }
}

/// 遇到读写失败时的回调：内核不依赖日志库，由前端注入（Flutter 接
/// `AppLogger`，worker 接 `AgentLogger`）。
typedef DashboardPanelStoreErrorHandler = void Function(
  String message,
  Object error,
  StackTrace stackTrace,
);

/// `dashboard_panels.json` 的读写封装。
///
/// 文件放在账号级模块目录（`<data>/modules/<accountId>/`；未登录沿用
/// `<data>`），与 `dashboard_rules.json` 同级。写入走「临时文件 + rename」
/// 原子替换；文件不存在 / 空内容返回 null 表示「从未配置」；损坏时经
/// [onError] 记录并按未配置处理。
class DashboardPanelStore {
  DashboardPanelStore(Directory dataDirectory, {this.onError})
    : _dataDirectory = dataDirectory;

  Directory _dataDirectory;
  final DashboardPanelStoreErrorHandler? onError;

  File get file => File(p.join(_dataDirectory.path, 'dashboard_panels.json'));

  Future<void> setDirectory(Directory directory) async {
    if (p.equals(
      p.normalize(directory.path),
      p.normalize(_dataDirectory.path),
    )) {
      return;
    }
    _dataDirectory = directory;
  }

  Future<DashboardPanelPrefs?> load() async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        return null;
      }
      final raw = jsonDecode(content);
      if (raw is! Map) {
        throw const FormatException('面板配置根节点必须是对象');
      }
      return DashboardPanelPrefs.fromJson(raw);
    } on FileSystemException {
      return null;
    } catch (error, stackTrace) {
      onError?.call('数据大盘面板配置文件损坏，按未配置处理：${file.path}', error, stackTrace);
      return null;
    }
  }

  Future<void> save(DashboardPanelPrefs prefs) async {
    await _dataDirectory.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(jsonEncode(prefs.toJson()), flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    } catch (error, stackTrace) {
      onError?.call('保存数据大盘面板配置失败：${file.path}', error, stackTrace);
      rethrow;
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    }
  }

  /// 删除本地配置（远端墓碑同步落地时使用）。
  Future<void> clear() async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (error, stackTrace) {
      onError?.call('清除数据大盘面板配置失败：${file.path}', error, stackTrace);
      rethrow;
    }
  }
}
