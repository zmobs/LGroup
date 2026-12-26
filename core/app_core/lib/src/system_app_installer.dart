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

/// 任务被主动取消。与 [SystemInstallException] 区分：下载器不会把它当作
/// 可切换镜像重试的源错误，而是直接向上抛给能力层转成「已取消」终态。
class SystemInstallCanceledException implements Exception {
  const SystemInstallCanceledException();

  @override
  String toString() => '安装已取消';
}

/// 静默安装失败时的引导兜底：拿到已下载、已通过 sha256 复核的安装器路径，
/// 由调用方在分身上打开安装器 GUI（挂载 dmg / 启动 pkg 安装器）并等待用户
/// 完成；返回 true 表示引导安装完成（是否真的装好由调用方检测确认）。
typedef GuidedInstaller = Future<bool> Function(String installerPath);

/// 分身远程安装允许的定义下载域名白名单（代码侧固定，不接受模型或任务参数传入）。
///
/// GitHub Release 下载会 302 到 objects.githubusercontent.com，重定向同样要过白名单。
const Set<String> kRemoteInstallAllowedHosts = <String>{
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'mirrors.tuna.tsinghua.edu.cn',
};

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
    Set<String> allowedHosts = const <String>{},
  }) : _client = httpClient ?? http.Client(),
       _downloadRoot = downloadRoot,
       _handlers = handlers ?? InstallerRegistry.handlers,
       _allowedHosts = <String>{
         for (final host in allowedHosts) host.trim().toLowerCase(),
       };

  final http.Client _client;
  final Directory? _downloadRoot;
  final List<InstallerHandler> _handlers;

  /// 代码侧固定的下载域名白名单；非空时主源、镜像与重定向都必须在名单内。
  ///
  /// 分身远程安装必须传白名单，避免签名/下发定义被替换后下载任意地址；
  /// 桌面本机安装由用户在确认弹窗里看到完整 URL，保持可空。
  final Set<String> _allowedHosts;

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
    bool Function()? isCanceled,
    GuidedInstaller? guidedFallback,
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
    _validateUrls(artifact.urls);

    final bytes = await _download(
      artifact,
      onProgress: onProgress,
      isCanceled: isCanceled,
    );
    if (isCanceled?.call() == true) {
      throw const SystemInstallCanceledException();
    }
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
      var detail = result.message.isNotEmpty
          ? result.message
          : '安装器退出码 ${result.exitCode}'
                '${result.stderr.isEmpty ? '' : '：${result.stderr}'}';
      if (guidedFallback != null) {
        // 静默失败常见于安装器需要 GUI 交互（dmg 内嵌 SLA、授权弹窗等）：
        // 转引导模式，在分身上打开安装器由用户手动完成。
        onProgress?.call('guided', 1, 1);
        try {
          final guided = await guidedFallback(file.path);
          if (guided) {
            return SystemInstallResult(
              ok: true,
              message: '静默安装失败，已引导用户在分身上完成安装',
            );
          }
          detail = '$detail；已转引导安装但未确认完成';
        } on SystemInstallCanceledException {
          rethrow;
        } catch (error) {
          detail = '$detail；引导安装兜底失败：$error';
        }
      }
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

  /// 校验主源与镜像都在 https + 白名单内；白名单为空时只要求 https。
  void _validateUrls(List<String> urls) {
    if (urls.isEmpty) {
      throw const SystemInstallException('产物缺少下载地址');
    }
    for (final url in urls) {
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
        throw SystemInstallException('下载地址必须是 https URL：$url');
      }
      if (_allowedHosts.isNotEmpty &&
          !_allowedHosts.contains(uri.host.toLowerCase())) {
        throw SystemInstallException('下载域名不在白名单内：$url');
      }
    }
  }

  /// 手动跟随重定向（最多 5 跳），每一跳都重新过 https / 白名单检查。
  Future<http.StreamedResponse> _open(Uri initial) async {
    var current = initial;
    for (var hop = 0; hop <= 5; hop++) {
      _validateUrls(<String>[current.toString()]);
      final request = http.Request('GET', current)..followRedirects = false;
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 30));
      final location = response.headers['location'];
      if (response.statusCode >= 300 &&
          response.statusCode < 400 &&
          location != null &&
          location.isNotEmpty) {
        await response.stream.drain<void>();
        current = current.resolve(location);
        continue;
      }
      return response;
    }
    throw SystemInstallException('下载重定向次数过多：$initial');
  }

  Future<Uint8List> _download(
    AppArtifact artifact, {
    void Function(String stage, int received, int total)? onProgress,
    bool Function()? isCanceled,
  }) async {
    final errors = <String>[];
    for (final url in artifact.urls) {
      if (isCanceled?.call() == true) {
        throw const SystemInstallCanceledException();
      }
      try {
        final response = await _open(Uri.parse(url));
        if (response.statusCode != 200) {
          errors.add('$url → HTTP ${response.statusCode}');
          await response.stream.drain<void>();
          continue;
        }
        final total = response.contentLength ?? artifact.size;
        final bytes = BytesBuilder(copy: false);
        onProgress?.call('download', 0, total);
        await for (final chunk in response.stream) {
          // await for 抛异常时会 cancel 订阅，及时断开在途下载；
          // 不能让下面的 catch 把取消当成可重试的源错误。
          if (isCanceled?.call() == true) {
            throw const SystemInstallCanceledException();
          }
          bytes.add(chunk);
          onProgress?.call('download', bytes.length, total);
        }
        return bytes.takeBytes();
      } on SystemInstallCanceledException {
        rethrow;
      } on TimeoutException {
        errors.add('$url → 超时');
      } catch (error) {
        errors.add('$url → $error');
      }
    }
    throw SystemInstallException('全部下载源失败：${errors.join('；')}');
  }
}
