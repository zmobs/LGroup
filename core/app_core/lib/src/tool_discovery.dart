import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一个可发现的 CLI 工具候选（代码内固定清单，不接受界面/模型注入）。
class ToolCandidate {
  const ToolCandidate({
    required this.id,
    required this.executableNames,
    this.appId = '',
    this.versionArgs = const <String>['--version'],
  });

  /// 规范小写 id，上报与界面使用。
  final String id;

  /// 在 PATH 里查找的可执行文件名（不含平台后缀）。
  final List<String> executableNames;

  /// 对应的受管应用 id；空串表示只是本机工具，未纳入受管应用。
  final String appId;

  /// 读取版本的固定参数；失败时版本留空。
  final List<String> versionArgs;
}

/// v1 候选清单：只扫这些名字，不递归磁盘、不执行任意二进制。
const List<ToolCandidate> kToolDiscoveryCandidates = <ToolCandidate>[
  ToolCandidate(
    id: 'rsync',
    executableNames: <String>['rsync'],
    appId: 'rsync',
  ),
  ToolCandidate(
    id: '7z',
    executableNames: <String>['7z', '7za', '7zz'],
    versionArgs: <String>['i'],
  ),
  ToolCandidate(id: 'tar', executableNames: <String>['tar']),
  ToolCandidate(
    id: 'unzip',
    executableNames: <String>['unzip'],
    versionArgs: <String>['-v'],
  ),
  ToolCandidate(
    id: 'zip',
    executableNames: <String>['zip'],
    versionArgs: <String>['-v'],
  ),
  ToolCandidate(id: 'curl', executableNames: <String>['curl']),
  ToolCandidate(id: 'wget', executableNames: <String>['wget']),
  ToolCandidate(id: 'jq', executableNames: <String>['jq']),
  ToolCandidate(id: 'sqlite3', executableNames: <String>['sqlite3']),
  ToolCandidate(
    id: 'ssh',
    executableNames: <String>['ssh'],
    versionArgs: <String>['-V'],
  ),
  ToolCandidate(
    id: 'scp',
    executableNames: <String>['scp'],
    versionArgs: <String>['-h'],
  ),
  ToolCandidate(id: 'git', executableNames: <String>['git'], appId: 'git'),
  ToolCandidate(id: 'node', executableNames: <String>['node']),
  ToolCandidate(id: 'npm', executableNames: <String>['npm']),
  ToolCandidate(id: 'python3', executableNames: <String>['python3', 'python']),
  ToolCandidate(id: 'docker', executableNames: <String>['docker']),
  ToolCandidate(
    id: 'ffmpeg',
    executableNames: <String>['ffmpeg'],
    versionArgs: <String>['-version'],
  ),
  ToolCandidate(id: 'make', executableNames: <String>['make']),
  ToolCandidate(id: 'gcc', executableNames: <String>['gcc']),
  ToolCandidate(id: 'rg', executableNames: <String>['rg']),
];

final RegExp _toolNamePattern = RegExp(r'^[a-z0-9][a-z0-9._+-]{0,31}$');
final RegExp _appIdPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$');

/// 设备上发现的一个可用 CLI 工具（不含路径）。
class DiscoveredTool {
  const DiscoveredTool({
    required this.name,
    this.version = '',
    this.appId = '',
  });

  final String name;
  final String version;
  final String appId;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'version': version,
    if (appId.isNotEmpty) 'appId': appId,
  };

  static DiscoveredTool? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final name = raw['name'];
    if (name is! String || !_toolNamePattern.hasMatch(name.trim())) {
      return null;
    }
    final version = raw['version'];
    final appId = raw['appId'];
    final parsedAppId = appId is String && _appIdPattern.hasMatch(appId.trim())
        ? appId.trim()
        : '';
    return DiscoveredTool(
      name: name.trim(),
      version: sanitizeToolVersion(version is String ? version : ''),
      appId: parsedAppId,
    );
  }
}

/// 一次本机工具扫描的结果。
class ToolDiscoveryReport {
  const ToolDiscoveryReport({required this.scannedAt, required this.tools});

  final int scannedAt;
  final List<DiscoveredTool> tools;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'scannedAt': scannedAt,
    'tools': <Map<String, dynamic>>[for (final tool in tools) tool.toJson()],
  };

  static ToolDiscoveryReport? tryParse(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final scannedAt = raw['scannedAt'];
    final rawTools = raw['tools'];
    if (rawTools is! List) {
      return null;
    }
    final tools = <DiscoveredTool>[];
    final seen = <String>{};
    for (final item in rawTools) {
      final tool = DiscoveredTool.tryParse(item);
      if (tool == null || !seen.add(tool.name)) {
        continue;
      }
      tools.add(tool);
      if (tools.length >= kMaxDiscoveredTools) {
        break;
      }
    }
    tools.sort((a, b) => a.name.compareTo(b.name));
    return ToolDiscoveryReport(
      scannedAt: scannedAt is num ? scannedAt.toInt() : 0,
      tools: tools,
    );
  }
}

const int kMaxDiscoveredTools = 64;

typedef ToolPathLookup = String? Function(String executableName);
typedef ToolVersionReader = Future<String> Function(
  String executable,
  List<String> args,
);

/// 按候选清单扫描 PATH 中的工具；结果不含路径，只报名称与版本。
Future<ToolDiscoveryReport> discoverTools({
  Iterable<ToolCandidate> candidates = kToolDiscoveryCandidates,
  List<String>? searchPaths,
  Set<String> managedAppIds = const <String>{},
  ToolPathLookup? lookup,
  ToolVersionReader? readVersion,
  Duration timeout = const Duration(milliseconds: 1500),
  DateTime? now,
}) async {
  final dirs = searchPaths ?? _defaultSearchPaths();
  final lookupPath = lookup ?? (name) => _lookupInDirectories(name, dirs);
  final versionReader =
      readVersion ??
      (executable, args) => _readVersion(executable, args, timeout);
  final tools = <DiscoveredTool>[];
  final seen = <String>{};
  for (final candidate in candidates) {
    if (!_toolNamePattern.hasMatch(candidate.id) ||
        seen.contains(candidate.id)) {
      continue;
    }
    String? executable;
    for (final name in candidate.executableNames) {
      executable = lookupPath(name);
      if (executable != null && executable.isNotEmpty) {
        break;
      }
    }
    if (executable == null || executable.isEmpty) {
      continue;
    }
    String version = '';
    try {
      version = sanitizeToolVersion(
        await versionReader(executable, candidate.versionArgs),
      );
    } on Object {
      version = '';
    }
    final appId =
        candidate.appId.isNotEmpty && managedAppIds.contains(candidate.appId)
        ? candidate.appId
        : '';
    if (!seen.add(candidate.id)) {
      continue;
    }
    tools.add(
      DiscoveredTool(name: candidate.id, version: version, appId: appId),
    );
    if (tools.length >= kMaxDiscoveredTools) {
      break;
    }
  }
  tools.sort((a, b) => a.name.compareTo(b.name));
  return ToolDiscoveryReport(
    scannedAt: (now ?? DateTime.now()).millisecondsSinceEpoch,
    tools: tools,
  );
}

/// 版本文案清洗：只取首个非空行、去控制字符、截断到 48 字符。
String sanitizeToolVersion(String raw) {
  final line = raw
      .split(RegExp(r'[\r\n]+'))
      .map((item) => item.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ').trim())
      .firstWhere((item) => item.isNotEmpty, orElse: () => '');
  if (line.isEmpty) {
    return '';
  }
  final collapsed = line.replaceAll(RegExp(r'\s+'), ' ');
  return collapsed.length <= 48 ? collapsed : collapsed.substring(0, 48);
}

List<String> _defaultSearchPaths() {
  final path = Platform.environment['PATH'] ?? '';
  final separator = Platform.isWindows ? ';' : ':';
  return <String>[
    for (final entry in path.split(separator))
      if (entry.trim().isNotEmpty) entry.trim(),
  ];
}

String? _lookupInDirectories(String name, List<String> directories) {
  final suffixes = Platform.isWindows
      ? _windowsExecutableNames(name)
      : <String>[name];
  for (final dir in directories) {
    final trimmed = dir.startsWith('"') && dir.endsWith('"') && dir.length >= 2
        ? dir.substring(1, dir.length - 1)
        : dir;
    if (trimmed.isEmpty) {
      continue;
    }
    for (final candidate in suffixes) {
      final path = '$trimmed${Platform.pathSeparator}$candidate';
      if (File(path).existsSync()) {
        return path;
      }
    }
  }
  return null;
}

List<String> _windowsExecutableNames(String name) {
  final lower = name.toLowerCase();
  if (RegExp(r'\.(exe|cmd|bat|com)$').hasMatch(lower)) {
    return <String>[name];
  }
  final pathext = Platform.environment['PATHEXT'] ?? '.COM;.EXE;.BAT;.CMD';
  final suffixes = <String>[
    for (final entry in pathext.split(';'))
      if (entry.trim().isNotEmpty) entry.trim().toLowerCase(),
  ];
  if (suffixes.isEmpty) {
    suffixes.addAll(const <String>['.exe', '.cmd', '.bat']);
  }
  return <String>[for (final suffix in suffixes) '$name$suffix'];
}

Future<String> _readVersion(
  String executable,
  List<String> args,
  Duration timeout,
) async {
  try {
    final result = await Process.run(
      executable,
      args,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
      runInShell: false,
    ).timeout(timeout);
    final stdoutText = result.stdout is String ? result.stdout as String : '';
    final stderrText = result.stderr is String ? result.stderr as String : '';
    final text = sanitizeToolVersion(stdoutText);
    return text.isNotEmpty ? text : sanitizeToolVersion(stderrText);
  } on Object {
    return '';
  }
}
