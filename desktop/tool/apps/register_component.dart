import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

/// 把一份组件制品登记进 `config/apps/<id>.json` 的纯函数部分。
///
/// 只合并 artifacts 里的同平台/同架构条目，其它字段原样保留；调用方负责写盘。
Map<String, Object?> registerComponentArtifact({
  required Map<String, Object?> definitionJson,
  required String platform,
  required String arch,
  required String sha256,
  required int size,
  required String url,
  String executable = 'bin/ffmpeg.exe',
  String unpackRoot = '',
  List<String> mirrors = const <String>[],
  String format = 'zip',
}) {
  if (!_artifactPlatforms.contains(platform)) {
    throw ArgumentError('platform 只支持 ${_artifactPlatforms.join(' / ')}');
  }
  if (arch != 'x64' && arch != 'arm64') {
    throw ArgumentError('arch 只支持 x64 / arm64');
  }
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
    throw ArgumentError('sha256 必须是 64 位小写十六进制');
  }
  if (size <= 0) {
    throw ArgumentError('size 必须大于 0');
  }
  if (url.trim().isEmpty) {
    throw ArgumentError('url 不能为空');
  }

  final merged = Map<String, Object?>.from(definitionJson);
  final surfaces = merged['surfaces'];
  if (surfaces is! List || !surfaces.contains('component')) {
    throw ArgumentError('目标定义不是组件：缺少 surfaces: ["component"]');
  }
  merged['launchable'] = false;

  final artifacts = <Map<String, Object?>>[
    for (final raw in (merged['artifacts'] as List? ?? const <Object?>[]))
      if (raw is Map) Map<String, Object?>.from(raw),
  ];
  final entry = <String, Object?>{
    'platform': platform,
    'arch': arch,
    'source': 'external',
    'url': url.trim(),
    if (mirrors.isNotEmpty) 'mirrors': mirrors,
    'sha256': sha256,
    'size': size,
    'format': format,
    'unpackRoot': unpackRoot,
    'executable': executable,
  };
  final index = artifacts.indexWhere(
    (item) => item['platform'] == platform && item['arch'] == arch,
  );
  if (index >= 0) {
    artifacts[index] = entry;
  } else {
    artifacts.add(entry);
  }
  merged['artifacts'] = artifacts;
  return merged;
}

const Set<String> _artifactPlatforms = <String>{'windows', 'macos', 'linux'};

/// 用法：
///   dart run tool/apps/register_component.dart \
///     --id ffmpeg --version 7.1.0 --platform windows --arch x64 \
///     --zip build/ffmpeg-7.1.0-win64.zip \
///     --url https://cdn.example.com/components/ffmpeg-7.1.0-win64.zip \
///     [--mirrors https://cos.example.com/...] [--executable bin/ffmpeg.exe]
///
/// 登记后需要重新生成快照并发布：
///   dart run tool/apps/build_snapshot.dart
void main(List<String> args) {
  final options = _parseArgs(args);
  if (options == null) {
    exit(2);
  }
  final id = options['id']!;
  final version = options['version']!;
  final platform = options['platform']!;
  final arch = options['arch']!;
  final zipPath = options['zip']!;
  final url = options['url']!;

  final zipFile = File(zipPath);
  if (!zipFile.existsSync()) {
    stderr.writeln('找不到制品：$zipPath');
    exit(2);
  }
  final configFile = File(p.join('config', 'apps', '$id.json'));
  if (!configFile.existsSync()) {
    stderr.writeln('找不到 ${configFile.path}；请先创建组件定义（surfaces: ["component"]）');
    exit(2);
  }

  final bytes = zipFile.readAsBytesSync();
  final digest = sha256.convert(bytes).toString();

  Object? decoded;
  try {
    decoded = jsonDecode(configFile.readAsStringSync());
  } catch (error) {
    stderr.writeln('${configFile.path} 不是合法 JSON：$error');
    exit(2);
  }
  if (decoded is! Map) {
    stderr.writeln('${configFile.path} 根节点必须是对象');
    exit(2);
  }
  final definitionJson = Map<String, Object?>.from(decoded);
  if (definitionJson['version'] != version) {
    stderr.writeln('版本不一致：定义是 ${definitionJson['version']}，参数是 $version');
    exit(2);
  }

  final merged = registerComponentArtifact(
    definitionJson: definitionJson,
    platform: platform,
    arch: arch,
    sha256: digest,
    size: bytes.length,
    url: url,
    executable: options['executable'] ?? 'bin/ffmpeg.exe',
    unpackRoot: options['unpackRoot'] ?? '',
    mirrors: <String>[
      for (final key in <String>['mirrors', 'mirror'])
        if (options[key] case final value?)
          for (final item in value.split(','))
            if (item.trim().isNotEmpty) item.trim(),
    ],
  );

  final parsed = AppDefinition.tryParse(merged);
  if (parsed == null || !parsed.isComponent) {
    stderr.writeln('合并后的定义无法解析或不再是被组件');
    exit(1);
  }

  final content = '${const JsonEncoder.withIndent('    ').convert(merged)}\n';
  configFile.writeAsStringSync(content);
  stdout
    ..writeln('已登记 $id@$version $platform/$arch')
    ..writeln('  sha256: $digest')
    ..writeln('  size  : ${bytes.length}')
    ..writeln('下一步：dart run tool/apps/build_snapshot.dart');
}

Map<String, String>? _parseArgs(List<String> args) {
  const required = <String>['id', 'version', 'platform', 'arch', 'zip', 'url'];
  final options = <String, String>{};
  for (var index = 0; index < args.length; index++) {
    final arg = args[index];
    if (!arg.startsWith('--')) {
      stderr.writeln('无法识别的参数：$arg');
      return null;
    }
    final key = arg.substring(2);
    if (index + 1 >= args.length) {
      stderr.writeln('参数 --$key 缺少值');
      return null;
    }
    options[key] = args[++index];
  }
  final missing = <String>[
    for (final key in required)
      if ((options[key] ?? '').trim().isEmpty) '--$key',
  ];
  if (missing.isNotEmpty) {
    stderr.writeln('缺少参数：${missing.join(' ')}');
    return null;
  }
  return options;
}
