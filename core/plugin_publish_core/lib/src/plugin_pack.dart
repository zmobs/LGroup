import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'errors.dart';
import 'plugin_package.dart';

/// 本地打包结果：平台无关插件 zip + SHA256 + 包内原始 manifest/ui。
final class PluginPackResult {
  const PluginPackResult({
    required this.package,
    required this.pluginId,
    required this.version,
    required this.target,
    required this.fileName,
    required this.sha256,
    required this.size,
    required this.bytes,
  });

  final PluginPackageInfo package;
  final String pluginId;
  final String version;
  final String target;
  final String fileName;
  final String sha256;
  final int size;
  final Uint8List bytes;

  Map<String, Object?> toJson() => <String, Object?>{
    'pluginId': pluginId,
    'version': version,
    'target': target,
    'fileName': fileName,
    'sha256': sha256,
    'size': size,
  };
}

const Set<String> _ignoredTopLevel = <String>{
  '.git',
  '.github',
  '.dart_tool',
  '.idea',
  '.vscode',
  'node_modules',
  'dist',
  'release',
  'build',
  'coverage',
  'test',
  'tests',
};

/// 把本地插件目录打成 zip（默认 `universal` 平台无关产物），并计算 SHA256。
///
/// 纯声明式 / QuickJS 插件没有平台原生编译步骤，本地打包后可直接上传市场，
/// 不再依赖 GitHub 仓库和 Actions。会跳过 `.git` / `.github` / `dist` /
/// `node_modules` / 测试目录等非运行期目录；manifest 引用的文件无论位于哪里都
/// 会被带上（缺失则报错）。
Future<PluginPackResult> packPluginPackage({
  required Directory directory,
  required String version,
  String target = 'universal',
}) async {
  final package = await loadPluginPackage(directory);
  final normalizedVersion = _normalizeVersion(version, package.manifest);
  final normalizedTarget = target.trim().toLowerCase();
  if (normalizedTarget != 'universal' &&
      !RegExp(r'^(windows|macos)-(x64|arm64)$').hasMatch(normalizedTarget)) {
    throw PluginPublishException(
      'target 必须是 universal 或 windows-x64 / macos-x64 / macos-arm64：$target',
      code: 'usage',
      exitCode: 2,
    );
  }

  final files = await _collectRuntimeFiles(directory, package.manifest);
  final archive = Archive();
  for (final file in files) {
    final relative = p.posix.joinAll(
      p.split(p.relative(file.path, from: directory.path)),
    );
    final bytes = await file.readAsBytes();
    archive.addFile(ArchiveFile(relative, bytes.length, bytes));
  }
  final encoded = ZipEncoder().encode(archive);
  if (encoded.isEmpty) {
    throw PluginPublishException(
      '插件包为空，无法打包：${directory.path}',
      code: 'plugin_invalid',
      exitCode: 8,
    );
  }
  final bytes = Uint8List.fromList(encoded);
  final digest = sha256.convert(bytes).toString();
  final fileName =
      '${package.manifest.id}-$normalizedVersion-$normalizedTarget.zip';
  return PluginPackResult(
    package: package,
    pluginId: package.manifest.id,
    version: normalizedVersion,
    target: normalizedTarget,
    fileName: fileName,
    sha256: digest,
    size: bytes.length,
    bytes: bytes,
  );
}

String _normalizeVersion(String raw, PluginManifest manifest) {
  var value = raw.trim();
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1);
  }
  final parsed = PluginVersion.tryParse(value);
  if (parsed == null) {
    throw PluginPublishException(
      '版本号要写成 semver，例如 1.0.0：$raw',
      code: 'usage',
      exitCode: 2,
    );
  }
  if (manifest.version != parsed) {
    throw PluginPublishException(
      'manifest.version=${manifest.version} 与 --version $value 不一致；'
      '打包前先把 manifest 改成 $value',
      code: 'version_mismatch',
      exitCode: 8,
    );
  }
  return parsed.toString();
}

Future<List<File>> _collectRuntimeFiles(
  Directory directory,
  PluginManifest manifest,
) async {
  final files = <File>[];
  final seen = <String>{};
  await for (final entity in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    final relative = p.relative(entity.path, from: directory.path);
    final parts = p.split(relative);
    if (parts.isEmpty) {
      continue;
    }
    if (parts.any((part) => part.isEmpty || part.startsWith('.'))) {
      continue;
    }
    if (_ignoredTopLevel.contains(parts.first)) {
      continue;
    }
    if (entity is Link) {
      throw PluginPublishException(
        '插件包不能包含符号链接或目录联接：$relative',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    if (entity is! File) {
      continue;
    }
    final key = p.posix.joinAll(parts);
    if (seen.add(key)) {
      files.add(entity);
    }
  }

  final required = <String>[
    'manifest.json',
    if (manifest.uiPath != null) manifest.uiPath!,
    if (manifest.cleanupPath != null) manifest.cleanupPath!,
    if (manifest.runtimePath != null) manifest.runtimePath!,
    if (manifest.iconPath != null) manifest.iconPath!,
    for (final panel in manifest.dashboardPanels) ...<String>[
      if (panel.cardPath != null) panel.cardPath!,
      if (panel.settingsPath != null) panel.settingsPath!,
    ],
  ];
  for (final path in required) {
    final key = p.posix.joinAll(p.split(path));
    if (seen.contains(key)) {
      continue;
    }
    final file = File(p.join(directory.path, path));
    if (!await file.exists()) {
      throw PluginPublishException(
        '插件包缺少 manifest 引用的文件：$path',
        code: 'plugin_invalid',
        exitCode: 8,
      );
    }
    seen.add(key);
    files.add(file);
  }
  files.sort(
    (a, b) => p.posix
        .joinAll(p.split(p.relative(a.path, from: directory.path)))
        .compareTo(
          p.posix.joinAll(p.split(p.relative(b.path, from: directory.path))),
        ),
  );
  return files;
}

/// CLI 打包命令写出的摘要旁路：纯 64 位十六进制，不带文件名。
String packSha256Sidecar(String digest) => '$digest\n';

/// 给人类输出用：从 zip 字节解出文件列表（测试/诊断可选用）。
List<String> zipFileNames(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  return <String>[
    for (final file in archive.files)
      if (file.isFile) file.name,
  ];
}
