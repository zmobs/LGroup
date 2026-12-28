import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_center_exception.dart';
import 'app_definition.dart';
import 'app_registry.dart';
import 'user_manifest.dart';

/// 下载器替身：单测注入本地字节，生产走 [PortableAppInstaller.defaultFetcher]。
typedef AppPackageFetcher = Future<List<int>> Function(
  AppArtifact artifact, {
  void Function(int received, int total)? onProgress,
});

/// 安装过程进度回调：phase 为 `download` / `verify` / `extract` / `commit`。
typedef AppInstallProgress = void Function(String phase, int done, int total);

/// 便携包安装器：下载 → sha256 校验 → 解包 → 原子落盘。
///
/// 设计边界：
/// - 只处理 [AppDefinition] 里声明的产物；URL / 路径 / 命令一律来自定义，调用方不能传。
/// - 安装目录固定为 `<storeRoot>/<appId>/<version>/`，不同版本并存不互相覆盖。
/// - 任何失败都不留下半成品目录：下载进临时文件、解包进临时目录，最后原子换名。
/// - 下载缓存按 sha256 去重，多个应用引用同一个包只占一份磁盘。
class PortableAppInstaller {
  PortableAppInstaller({
    required this.storeRoot,
    required this.cacheRoot,
    AppPackageFetcher? fetcher,
    http.Client? httpClient,
    this.timeout = const Duration(minutes: 5),
  }) : _fetcher = fetcher ?? defaultFetcher(httpClient ?? http.Client());

  final String storeRoot;
  final String cacheRoot;
  final AppPackageFetcher _fetcher;
  final Duration timeout;

  static const String _markerName = '.dobuilder-install.json';
  static const String _installSuffix = '.dobuilder-tmp';
  static const String _backupSuffix = '.dobuilder-old';

  /// 默认下载器：依次尝试主源与镜像，任何一个成功即返回；记录 HTTP 错误。
  static AppPackageFetcher defaultFetcher(http.Client client) {
    return (AppArtifact artifact, {void Function(int, int)? onProgress}) async {
      final errors = <String>[];
      for (final url in artifact.urls) {
        try {
          final response = await client
              .send(http.Request('GET', Uri.parse(url)))
              .timeout(const Duration(seconds: 30));
          if (response.statusCode != 200) {
            errors.add('$url → HTTP ${response.statusCode}');
            await response.stream.drain<void>();
            continue;
          }
          final total = response.contentLength ?? artifact.size;
          var received = 0;
          final chunks = <List<int>>[];
          await for (final chunk in response.stream.timeout(
            const Duration(seconds: 30),
          )) {
            chunks.add(chunk);
            received += chunk.length;
            onProgress?.call(received, total);
          }
          return chunks.expand((chunk) => chunk).toList(growable: false);
        } on TimeoutException {
          errors.add('$url → 超时');
        } catch (error) {
          errors.add('$url → $error');
        }
      }
      throw PortableAppInstallException('全部下载源失败：${errors.join('；')}');
    };
  }

  String installDirOf(String appId, String version) =>
      p.join(storeRoot, appId, version);

  /// 读取本机已安装状态；标记文件缺失或损坏时按未安装处理。
  InstallState? readState(String appId, String version) {
    final marker = File(p.join(installDirOf(appId, version), _markerName));
    if (!marker.existsSync()) {
      return null;
    }
    try {
      return InstallState.tryParse(jsonDecode(marker.readAsStringSync()));
    } catch (_) {
      return null;
    }
  }

  /// 按定义安装一个应用；已经装过同一个 sha256 时直接返回，不重复下载。
  Future<InstallState> install(
    AppDefinition definition, {
    String platform = AppArtifactTargets.windows,
    String arch = AppArtifactTargets.x64,
    AppInstallProgress? onProgress,
  }) async {
    final artifact = definition.artifactFor(platform, arch);
    if (artifact == null) {
      throw PortableAppInstallException(
        '${definition.key} 没有适配 $platform/$arch 的产物',
      );
    }
    if (artifact.sha256.isEmpty) {
      throw PortableAppInstallException('${definition.key} 的产物缺少 sha256');
    }
    if (artifact.source == ArtifactSource.managed) {
      throw PortableAppInstallException('托管在 R2 的产物需要服务端票据，P2 之后再支持');
    }

    final target = Directory(installDirOf(definition.id, definition.version));
    final existing = readState(definition.id, definition.version);
    if (existing != null && existing.sha256 == artifact.sha256) {
      onProgress?.call('verify', 1, 1);
      return existing;
    }

    final bytes = await _fetchBytes(artifact, onProgress);
    onProgress?.call('verify', bytes.length, bytes.length);
    final actual = sha256.convert(bytes).toString();
    if (actual != artifact.sha256.toLowerCase()) {
      throw PortableAppInstallException(
        'sha256 不符：期望 ${artifact.sha256}，实际 $actual；已拒绝解压',
      );
    }

    final cacheFile = File(
      p.join(cacheRoot, 'downloads', artifact.sha256, 'package.bin'),
    );
    if (!_matchesCache(cacheFile, artifact.sha256)) {
      await _writeAtomically(cacheFile, bytes);
    }

    final tempDir = Directory(
      '${target.path}$_installSuffix-${DateTime.now().microsecondsSinceEpoch}',
    );
    await tempDir.create(recursive: true);
    try {
      await _extract(
        bytes: bytes,
        format: artifact.format,
        unpackRoot: artifact.unpackRoot,
        destDir: tempDir.path,
      );
      final installed = InstallState(
        appId: definition.id,
        version: definition.version,
        installDir: target.path,
        sha256: artifact.sha256,
        installedAt: DateTime.now(),
      );
      await File(p.join(tempDir.path, _markerName))
          .writeAsString(jsonEncode(installed.toJson()));
      _replaceDirectory(tempDir, target);
      onProgress?.call('commit', 1, 1);
      return installed;
    } catch (error) {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
      if (error is PortableAppInstallException) {
        rethrow;
      }
      throw PortableAppInstallException('解包失败：$error');
    }
  }

  Future<List<int>> _fetchBytes(
    AppArtifact artifact,
    AppInstallProgress? onProgress,
  ) async {
    final cacheFile = File(
      p.join(cacheRoot, 'downloads', artifact.sha256, 'package.bin'),
    );
    if (_matchesCache(cacheFile, artifact.sha256)) {
      onProgress?.call('download', 1, 1);
      return cacheFile.readAsBytes();
    }
    final bytes = await _fetcher(
      artifact,
      onProgress: (done, total) => onProgress?.call('download', done, total),
    );
    if (bytes.isEmpty) {
      throw PortableAppInstallException('下载内容为空');
    }
    return bytes;
  }

  bool _matchesCache(File file, String expectedSha) {
    if (!file.existsSync()) {
      return false;
    }
    try {
      return sha256.convert(file.readAsBytesSync()).toString() ==
          expectedSha.toLowerCase();
    } catch (_) {
      return false;
    }
  }

  /// 校验内容并解压到临时目录。路径越界与符号链接一律拒绝（zip slip）。
  Future<void> _extract({
    required List<int> bytes,
    required ArtifactFormat format,
    required String unpackRoot,
    required String destDir,
  }) async {
    final Archive archive;
    switch (format) {
      case ArtifactFormat.zip:
        archive = ZipDecoder().decodeBytes(bytes);
      case ArtifactFormat.tarGz:
        archive = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
      case ArtifactFormat.tarBz2:
        archive = TarDecoder().decodeBytes(BZip2Decoder().decodeBytes(bytes));
      case ArtifactFormat.dmg:
      case ArtifactFormat.pkg:
        throw PortableAppInstallException(
          '${format.wireName} 是系统安装包，需要走系统安装器，不是便携包',
        );
    }

    // 归档内路径一律按 posix 解释，避免 Windows 上 p.normalize 把 `/` 翻成 `\`。
    final archivePath = p.Context(style: p.Style.posix);
    final unpack = unpackRoot.trim().replaceAll(r'\', '/');
    // normalize('') 会得到 '.'，必须显式保持空串，否则空 unpackRoot 会
    // 把所有条目前缀当成 '.' 并让 ../ 路径在 isWithin 检查前被跳过。
    final root = unpack.isEmpty ? '' : archivePath.normalize(unpack);
    final dest = p.normalize(destDir);

    for (final file in archive.files) {
      if (file.isSymbolicLink) {
        throw PortableAppInstallException('归档包含符号链接，已拒绝：${file.name}');
      }
      var name = archivePath.normalize(file.name.replaceAll(r'\', '/'));
      if (name == '.' || name.isEmpty || archivePath.isAbsolute(name)) {
        throw PortableAppInstallException('归档路径不合法：${file.name}');
      }
      if (root.isNotEmpty) {
        if (name == root || name == '$root/') {
          continue;
        }
        if (archivePath.isWithin(root, name)) {
          name = archivePath.relative(name, from: root);
        } else {
          // 归档里不属于 unpackRoot 的顶层文件（如 LICENSE）直接跳过。
          continue;
        }
      }
      // posix 相对路径逐段拼到本地路径。父目录段一律拒绝（zip slip），
      // 不依赖 join 后的 isWithin——未规范化的路径可能绕过边界检查。
      final segments = name
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList();
      if (segments.any((part) => part == '..')) {
        throw PortableAppInstallException('归档路径越界：${file.name}');
      }
      final target = p.joinAll(<String>[dest, ...segments]);
      if (!p.isWithin(dest, target)) {
        throw PortableAppInstallException('归档路径越界：${file.name}');
      }
      if (file.isFile) {
        final out = File(target);
        await out.parent.create(recursive: true);
        await out.writeAsBytes(file.content, flush: true);
      } else {
        await Directory(target).create(recursive: true);
      }
    }
  }

  /// 写入临时文件后换名，避免半截文件被当成缓存命中。
  Future<void> _writeAtomically(File file, List<int> bytes) async {
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temp.writeAsBytes(bytes, flush: true);
      if (file.existsSync()) {
        await file.delete();
      }
      await temp.rename(file.path);
    } catch (error) {
      if (temp.existsSync()) {
        temp.deleteSync();
      }
      rethrow;
    }
  }

  /// 先把旧目录挪开，再把新目录换上来；换失败时回滚，不留空目录。
  void _replaceDirectory(Directory source, Directory target) {
    if (target.existsSync()) {
      final backup = Directory('${target.path}${_backupSuffix}');
      if (backup.existsSync()) {
        backup.deleteSync(recursive: true);
      }
      target.renameSync(backup.path);
      try {
        source.renameSync(target.path);
      } catch (error) {
        backup.renameSync(target.path);
        rethrow;
      }
      backup.deleteSync(recursive: true);
    } else {
      target.parent.createSync(recursive: true);
      source.renameSync(target.path);
    }
  }

  /// 卸载前检查反向依赖；还有应用依赖它时默认拒绝，返回依赖方清单。
  List<String> reverseDependents(
    String appId,
    String version,
    AppRegistry registry,
  ) {
    final target = '$appId@$version';
    final result = <String>[];
    for (final definition in registry.definitions) {
      for (final dependency in definition.dependencies) {
        if (dependency.key == target) {
          result.add(definition.key);
        }
      }
    }
    return result;
  }

  Future<bool> uninstall(
    String appId,
    String version, {
    required AppRegistry registry,
    bool force = false,
  }) async {
    final dependents = reverseDependents(appId, version, registry);
    if (dependents.isNotEmpty && !force) {
      throw PortableAppInstallException(
        '$appId@$version 仍被 ${dependents.join('、')} 依赖，已拒绝卸载',
      );
    }
    final dir = Directory(installDirOf(appId, version));
    if (!dir.existsSync()) {
      return false;
    }
    await dir.delete(recursive: true);
    return true;
  }
}
