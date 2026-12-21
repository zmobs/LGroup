import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// owner 在「可启动程序」里添加的一条启动项。
///
/// 模型只能按 [id] 或 [name] 选择，不能传路径或命令行；路径与参数完全由
/// owner 在本机决定。Flutter 宿主与无头 agent 共用这份模型与存储。
class LaunchTarget {
  const LaunchTarget({
    required this.id,
    required this.name,
    required this.path,
    this.args = const <String>[],
    this.platform = '',
  });

  factory LaunchTarget.fromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}'.trim();
    final name = '${json['name'] ?? ''}'.trim();
    final path = '${json['path'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty || path.isEmpty) {
      throw const FormatException('启动项缺少 id / name / path');
    }
    final rawArgs = json['args'];
    final args = rawArgs is List
        ? <String>[
            for (final item in rawArgs)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : const <String>[];
    return LaunchTarget(
      id: id,
      name: name,
      path: path,
      args: args,
      platform: '${json['platform'] ?? ''}'.trim(),
    );
  }

  /// 稳定标识，由名称生成；模型与审计日志都用它。
  final String id;

  /// 界面上显示、模型也能直接使用的名称。
  final String name;

  /// 本机绝对路径；`.app` 目录与可执行文件都支持。
  final String path;

  /// owner 预置的启动参数，模型不能追加或修改。
  final List<String> args;

  /// 添加这条记录的平台；空串表示所有平台通用。
  final String platform;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'path': path,
    if (args.isNotEmpty) 'args': args,
    if (platform.isNotEmpty) 'platform': platform,
  };
}

/// 可启动程序清单的纯 Dart 存储。
///
/// 文件格式与 Flutter 侧完全一致（`{"version":1,"targets":[...]}`），
/// 只是路径由调用方决定：Flutter 用 `<数据目录>/chat/launch_targets.json`，
/// daemon 用 `<实例目录>/launch_targets.json`。
class LaunchTargetStoreCore {
  LaunchTargetStoreCore({required this.file});

  static const int maxTargets = 50;
  static const int maxNameLength = 40;
  static const int maxArgs = 10;
  static const int maxArgLength = 200;

  final File file;
  final List<LaunchTarget> _targets = <LaunchTarget>[];
  String lastError = '';

  bool get isReady => true;

  List<LaunchTarget> get all => List<LaunchTarget>.unmodifiable(_targets);

  List<LaunchTarget> forPlatform([String? platform]) {
    final key = platform ?? Platform.operatingSystem;
    return <LaunchTarget>[
      for (final target in _targets)
        if (target.platform.isEmpty || target.platform == key) target,
    ];
  }

  /// 按 id 或名称解析；名称唯一包含匹配也接受。
  ///
  /// 路径不会被当成合法输入——模型传路径时在这里查不到，执行端直接拒绝。
  LaunchTarget? find(String query, {String? platform}) {
    final raw = query.trim();
    if (raw.isEmpty) {
      return null;
    }
    if (raw.contains('/') ||
        raw.contains('\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      return null;
    }
    final candidates = forPlatform(platform);
    final lowered = raw.toLowerCase();
    for (final target in candidates) {
      if (target.id == raw || target.name.toLowerCase() == lowered) {
        return target;
      }
    }
    final fuzzy = <LaunchTarget>[
      for (final target in candidates)
        if (target.name.toLowerCase().contains(lowered) ||
            lowered.contains(target.name.toLowerCase()))
          target,
    ];
    return fuzzy.length == 1 ? fuzzy.single : null;
  }

  Future<void> load() async {
    try {
      if (!await file.exists()) {
        _targets.clear();
        lastError = '';
        return;
      }
      _parse(await file.readAsString());
    } catch (error) {
      _targets.clear();
      lastError = '读取可启动程序清单失败：$error';
    }
  }

  /// 同步加载：daemon 启动时构造能力表用，文件很小。
  void loadSync() {
    try {
      if (!file.existsSync()) {
        _targets.clear();
        lastError = '';
        return;
      }
      _parse(file.readAsStringSync());
    } catch (error) {
      _targets.clear();
      lastError = '读取可启动程序清单失败：$error';
    }
  }

  void _parse(String raw) {
    _targets.clear();
    lastError = '';
    if (raw.trim().isEmpty) {
      return;
    }
    final decoded = jsonDecode(raw);
    final items = decoded is Map ? decoded['targets'] : null;
    if (items is! List) {
      return;
    }
    for (final item in items) {
      if (item is! Map) {
        continue;
      }
      try {
        _targets.add(
          LaunchTarget.fromJson(<String, dynamic>{
            for (final entry in item.entries) '${entry.key}': entry.value,
          }),
        );
      } on FormatException catch (error) {
        lastError = '跳过损坏的启动项：${error.message}';
      }
    }
  }

  /// 添加一条启动项；参数不合法时抛 [ArgumentError]。
  Future<LaunchTarget> add({
    required String name,
    required String path,
    List<String> args = const <String>[],
    String? platform,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('程序名称不能为空');
    }
    if (trimmedName.length > maxNameLength) {
      throw ArgumentError('程序名称最多 $maxNameLength 个字');
    }
    final trimmedPath = path.trim();
    if (trimmedPath.isEmpty || !p.isAbsolute(trimmedPath)) {
      throw ArgumentError('请选择程序的绝对路径');
    }
    if (!File(trimmedPath).existsSync() &&
        !Directory(trimmedPath).existsSync()) {
      throw ArgumentError('路径不存在：$trimmedPath');
    }
    final cleanedArgs = <String>[
      for (final arg in args)
        if (arg.trim().isNotEmpty) arg.trim(),
    ];
    if (cleanedArgs.length > maxArgs) {
      throw ArgumentError('启动参数最多 $maxArgs 个');
    }
    if (cleanedArgs.any((arg) => arg.length > maxArgLength)) {
      throw ArgumentError('单个启动参数最多 $maxArgLength 个字符');
    }
    if (_targets.length >= maxTargets) {
      throw ArgumentError('最多添加 $maxTargets 个可启动程序');
    }
    final target = LaunchTarget(
      id: _uniqueId(trimmedName),
      name: trimmedName,
      path: trimmedPath,
      args: cleanedArgs,
      platform: platform ?? Platform.operatingSystem,
    );
    _targets.add(target);
    await _persist();
    return target;
  }

  Future<void> remove(String id) async {
    final before = _targets.length;
    _targets.removeWhere((target) => target.id == id);
    if (_targets.length == before) {
      return;
    }
    await _persist();
  }

  String _uniqueId(String name) {
    final base = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final root = base.isEmpty ? 'app' : base;
    var candidate = root;
    var suffix = 2;
    while (_targets.any((target) => target.id == candidate)) {
      candidate = '$root-$suffix';
      suffix += 1;
    }
    return candidate;
  }

  Future<void> _persist() async {
    await file.parent.create(recursive: true);
    final payload = jsonEncode(<String, dynamic>{
      'version': 1,
      'targets': <Map<String, dynamic>>[
        for (final target in _targets) target.toJson(),
      ],
    });
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(payload, flush: true);
    try {
      await temporary.rename(file.path);
    } on FileSystemException {
      // Windows 上目标已存在时 rename 可能失败；删掉再换，窗口很小。
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    }
  }
}

/// 启动结果；[pid] 只在真正拉起进程时有值。
class AppLaunchResult {
  const AppLaunchResult({required this.ok, required this.message, this.pid});

  final bool ok;
  final String message;
  final int? pid;
}

/// 启动一个本机程序；测试注入假实现，不会真的开窗口。
typedef AppLaunchRunner = Future<AppLaunchResult> Function(
  String executable,
  List<String> arguments,
);

/// 默认实现：macOS 的 `.app` 目录交给 `open -a`，其余直接启动可执行文件。
Future<AppLaunchResult> defaultAppLaunchRunner(
  String executable,
  List<String> arguments,
) async {
  try {
    if (Platform.isMacOS &&
        executable.toLowerCase().endsWith('.app') &&
        Directory(executable).existsSync()) {
      final process = await Process.start('open', <String>[
        '-a',
        executable,
        '--args',
        ...arguments,
      ], mode: ProcessStartMode.detached);
      return AppLaunchResult(ok: true, message: '已交给系统启动', pid: process.pid);
    }
    final process = await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.detached,
    );
    return AppLaunchResult(ok: true, message: '已启动', pid: process.pid);
  } catch (error) {
    return AppLaunchResult(ok: false, message: '启动失败：$error');
  }
}
