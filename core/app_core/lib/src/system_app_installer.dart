import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_definition.dart';
import 'installers/installer_handler.dart';
import 'installers/installer_registry.dart';

/// 一次「下载并交给系统安装器」的结果。
class SystemInstallResult {
  const SystemInstallResult({
    required this.ok,
    this.exitCode = 0,
    this.message = '',
  });

  final bool ok;
  final int exitCode;

  /// 失败原因；成功时为空。
  final String message;
}

/// 下载或校验阶段的失败。
class SystemInstallException implements Exception {
  const SystemInstallException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 从应用定义里的下载产物（dmg / pkg）安装：下载 → sha256 校验 → 系统安装器。
///
/// 设计边界（与 [PortableAppInstaller] 一致）：
/// - 只处理定义声明的产物：URL、参数、目标平台全部来自定义，调用方只能选
///   「用哪条来源」，不能传路径或任意命令；
/// - 只处理系统安装包（`AppArtifact.isPortable == false`）；zip / tar.gz 是
///   「解包即用」的便携产物，走 [PortableAppInstaller]；
/// - sha256 不符一律拒绝，没有「跳过校验」的开关。
class SystemAppInstaller {
  SystemAppInstaller({
    http.Client? httpClient,
    Directory? downloadRoot,
    List<InstallerHandler>? handlers,
  }) : _client = httpClient ?? http.Client(),
       _downloadRoot = downloadRoot,
       _handlers = handlers ?? InstallerRegistry.handlers;

  final http.Client _client;
  final Directory? _downloadRoot;
  final List<InstallerHandler> _handlers;

  /// 当前平台 / 架构下可以「下载后交给系统安装器」的来源。
  List<AppInstallSource> downloadableSources(
    AppDefinition definition, {
    required String platform,
    required String arch,
  }) {
    return <AppInstallSource>[
      for (final source in definition.installSourcesFor(platform, arch: arch))
        if (source.kind == AppInstallSourceKind.archive &&
            source.artifact != null &&
            !source.artifact!.isPortable)
          source,
    ];
  }

  /// 按平台键 + 扩展名挑安装器；测试通过 [handlers] 注入替身。
  InstallerHandler? handlerFor(String platformKey, String extension) {
    for (final handler in _handlers) {
      if (handler.platformKey == platformKey &&
          handler.extensions.contains(extension)) {
        return handler;
      }
    }
    return null;
  }

  Future<SystemInstallResult> install(
    AppDefinition definition,
    AppInstallSource source, {
    required String platformKey,
    List<String>? args,
    void Function(String stage, int received, int total)? onProgress,
  }) async {
    final artifact = source.artifact;
    if (artifact == null || artifact.isPortable) {
      throw SystemInstallException('${definition.id} 的这条来源不是系统安装包');
    }
    final extension = artifact.format.wireName;
    final handler = handlerFor(platformKey, extension);
    if (handler == null) {
      throw SystemInstallException(
        '当前平台没有 ${extension} 安装器（${artifact.platform}/${artifact.arch}）',
      );
    }
    if (artifact.sha256.isEmpty) {
      throw SystemInstallException('${definition.key} 的产物缺少 sha256');
    }

    final bytes = await _download(artifact, onProgress: onProgress);
    final actual = sha256.convert(bytes).toString();
    if (actual != artifact.sha256.toLowerCase()) {
      throw SystemInstallException(
        'sha256 不符：期望 ${artifact.sha256}，实际 $actual；已拒绝安装',
      );
    }

    final root = _downloadRoot ?? Directory.systemTemp;
    await root.create(recursive: true);
    final workDir = await root.createTemp('lgroup_installer_');
    final file = File(p.join(workDir.path, 'installer.$extension'));
    try {
      await file.writeAsBytes(bytes, flush: true);
      onProgress?.call('install', 1, 1);
      final result = await handler.run(
        InstallerRunRequest(
          installerPath: file.path,
          args: args ?? handler.defaultArgs,
        ),
      );
      if (result.ok) {
        return const SystemInstallResult(ok: true);
      }
      final detail = result.message.isNotEmpty
          ? result.message
          : '安装器退出码 ${result.exitCode}'
                '${result.stderr.isEmpty ? '' : '：${result.stderr}'}';
      return SystemInstallResult(
        ok: false,
        exitCode: result.exitCode,
        message: detail,
      );
    } finally {
      try {
        await workDir.delete(recursive: true);
      } catch (_) {
        // 临时目录清不掉不影响安装结果。
      }
    }
  }

  Future<Uint8List> _download(
    AppArtifact artifact, {
    void Function(String stage, int received, int total)? onProgress,
  }) async {
    final errors = <String>[];
    for (final url in artifact.urls) {
      try {
        final response = await _client
            .send(http.Request('GET', Uri.parse(url)))
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) {
          errors.add('$url → HTTP ${response.statusCode}');
          await response.stream.drain<void>();
          continue;
        }
        final total = response.contentLength ?? artifact.size;
        final bytes = BytesBuilder(copy: false);
        onProgress?.call('download', 0, total);
        await for (final chunk in response.stream) {
          bytes.add(chunk);
          onProgress?.call('download', bytes.length, total);
        }
        return bytes.takeBytes();
      } on TimeoutException {
        errors.add('$url → 超时');
      } catch (error) {
        errors.add('$url → $error');
      }
    }
    throw SystemInstallException('全部下载源失败：${errors.join('；')}');
  }
}
