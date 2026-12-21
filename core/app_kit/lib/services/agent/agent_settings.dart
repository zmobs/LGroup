import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../models/chat_models.dart';

/// 分身 UI 的本机配置：role=chat 连接地址与本机展示偏好。
///
/// 只读写分身自己的 `ui.json`，不碰主力端的数据目录。这里**不是** daemon
/// 的运行态权威源：`dobuilder-agent serve` 的 Worker 地址、终端身份、显示名与
/// runtimeEnabled 开关一律以 `agent/` 的 `AgentConfigStore` 为准，UI 改名走控制面
/// `settings.set`。分身不配置大模型：任务由主力端拆解后以结构化指令下发。
///
/// 文件名刻意不叫 `config.json`：UI 与 worker 可能共用一个实例根（见
/// `satellite_paths.dart`），而 `config.json` 是 worker 的终端身份。历史上两者
/// 都叫 `config.json`，UI 一旦真的写进 worker 目录就会把配对信息覆盖掉。
class AgentSettings {
  AgentSettings(this.rootDirectory);

  static const String fileName = 'ui.json';

  /// 旧版 UI 的偏好文件名；只读，用来做一次性兼容。
  static const String legacyFileName = 'config.json';

  static const int schemaVersion = 1;

  final Directory rootDirectory;

  File get file => File(p.join(rootDirectory.path, fileName));

  /// 旧版 UI 偏好文件（也是 daemon 的身份文件，读的时候要判类型）。
  File get legacyFile => File(p.join(rootDirectory.path, legacyFileName));

  Future<Map<String, dynamic>> _read() async {
    final primary = await _readJson(file);
    if (primary != null) {
      return primary;
    }
    final legacy = await _readJson(legacyFile);
    // 只有明确不是 worker 配置（没有 terminalId / slotId）时才当旧偏好读；
    // 否则共用目录时会把 worker 的配对信息当成 UI 设置，甚至写坏。
    if (legacy != null &&
        legacy['terminalId'] == null &&
        legacy['slotId'] == null) {
      return legacy;
    }
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>?> _readJson(File target) async {
    try {
      if (!await target.exists()) {
        return null;
      }
      final raw = await target.readAsString();
      if (raw.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      return decoded.map((key, value) => MapEntry('$key', value));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Agent',
        '读取分身配置失败，按未配置处理：${target.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _write(Map<String, dynamic> values) async {
    await rootDirectory.create(recursive: true);
    final payload = <String, dynamic>{'version': schemaVersion, ...values};
    await writeStringAtomically(
      file,
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  /// 已配置的 Worker 地址；空串表示还没接过云端。
  Future<String> readServerUrl() async {
    final values = await _read();
    final value = values['serverUrl'];
    return value is String ? value.trim() : '';
  }

  /// 分身这台设备的备注名，申领终端时作为 label 与聊天显示名。
  Future<String> readDisplayName() async {
    final values = await _read();
    final value = values['displayName'];
    final text = value is String ? value.trim() : '';
    if (text.isNotEmpty) {
      return text;
    }
    final host = Platform.localHostname.trim();
    return host.isEmpty ? 'DoBuilder 分身' : host;
  }

  Future<String> readRoom() async {
    final values = await _read();
    final value = values['room'];
    final text = value is String ? value.trim() : '';
    return text.isEmpty ? kChatDefaultRoom : text;
  }

  /// 保存连接信息。换地址不自动清凭据：由调用方决定是否重新申领。
  Future<void> saveConnection({
    required String serverUrl,
    required String displayName,
    String? room,
  }) async {
    final values = await _read();
    values['serverUrl'] = serverUrl.trim();
    values['displayName'] = displayName.trim();
    if (room != null && room.trim().isNotEmpty) {
      values['room'] = room.trim();
    }
    await _write(values);
  }

  /// 分身端的数据目录：只放日志、凭据、任务、提醒与应用注册，不落用户数据。
  Directory get dataDirectory => rootDirectory;
}
