import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'errors.dart';
import 'market_client.dart';
import 'plugin_package.dart';

/// 发布后安装冒烟：从市场解析 → 下载产物 → 校验 SHA256 → 解包 → 重新校验插件包。
///
/// 只读市场接口，不依赖管理台登录态；下载走真正的市场地址，避免本机发布代理
/// 只转发写接口时误判。
Future<Map<String, Object?>> runMarketSmoke({
  required MarketApi market,
  required String serverUrl,
  required String pluginId,
  String? expectedVersion,
  String? target,
  http.Client? client,
}) async {
  final parsedTarget = _parseTarget(target);
  final resolved = await market.resolve(
    pluginId,
    platform: parsedTarget.$1,
    arch: parsedTarget.$2,
  );
  if (resolved == null) {
    throw PluginPublishException(
      '市场没有可安装的 $pluginId（${parsedTarget.$1}/${parsedTarget.$2}）',
      code: 'not_found',
      exitCode: 9,
    );
  }
  final version = (expectedVersion ?? '').trim();
  if (version.isNotEmpty && resolved.version != version) {
    throw PluginPublishException(
      '市场当前版本是 ${resolved.version}，不是期望的 $version',
      code: 'version_mismatch',
      exitCode: 7,
    );
  }
  final artifact = resolved.artifact;
  final downloadUrl = Uri.parse('$serverUrl/api/market/download').replace(
    queryParameters: <String, String>{
      'plugin': resolved.pluginId,
      'version': resolved.version,
      'platform': artifact.platform,
      'arch': artifact.arch,
    },
  );
  final httpClient = client ?? http.Client();
  final ownsClient = client == null;
  final List<int> bytes;
  try {
    final response = await httpClient
        .get(downloadUrl)
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw PluginPublishException(
        '下载市场插件包失败：HTTP ${response.statusCode}',
        code: 'download_failed',
        exitCode: 4,
      );
    }
    bytes = response.bodyBytes;
  } on PluginPublishException {
    rethrow;
  } on Object catch (error) {
    throw PluginPublishException(
      '下载市场插件包失败：$error',
      code: 'download_failed',
      exitCode: 4,
    );
  } finally {
    if (ownsClient) {
      httpClient.close();
    }
  }

  final digest = crypto.sha256.convert(bytes).toString();
  final expectedSha = artifact.sha256.trim().toLowerCase();
  if (expectedSha.isNotEmpty && digest != expectedSha) {
    throw PluginPublishException(
      '市场插件包 SHA256 不一致：期望 $expectedSha，实际 $digest',
      code: 'checksum_mismatch',
      exitCode: 8,
    );
  }
  if (artifact.size > 0 && bytes.length != artifact.size) {
    throw PluginPublishException(
      '市场插件包大小不一致：期望 ${artifact.size}，实际 ${bytes.length}',
      code: 'size_mismatch',
      exitCode: 8,
    );
  }

  final archive = ZipDecoder().decodeBytes(bytes);
  final files = <String>[];
  final temp = Directory.systemTemp.createTempSync('dobuilder_market_smoke_');
  try {
    for (final file in archive.files) {
      if (!file.isFile) {
        continue;
      }
      final normalized = file.name.replaceAll('\\', '/');
      if (normalized.startsWith('/') ||
          normalized.contains('../') ||
          normalized == '..') {
        throw PluginPublishException(
          '市场插件包包含非法路径：$normalized',
          code: 'pack_invalid',
          exitCode: 8,
        );
      }
      if (normalized == 'tests' ||
          normalized.startsWith('tests/') ||
          normalized == '_testkit' ||
          normalized.startsWith('_testkit/')) {
        throw PluginPublishException(
          '市场插件包包含测试文件：$normalized',
          code: 'pack_invalid',
          exitCode: 8,
        );
      }
      files.add(normalized);
      final segments = normalized.split('/').where((part) => part.isNotEmpty);
      final output = File(p.joinAll(<String>[temp.path, ...segments]));
      await output.parent.create(recursive: true);
      await output.writeAsBytes(file.content, flush: true);
    }
    final package = await loadPluginPackage(temp);
    if (package.manifest.id != resolved.pluginId ||
        package.manifest.version.toString() != resolved.version) {
      throw PluginPublishException(
        '市场包 manifest 与解析结果不一致：'
        '${package.manifest.id} ${package.manifest.version} != '
        '${resolved.pluginId} ${resolved.version}',
        code: 'pack_invalid',
        exitCode: 8,
      );
    }
  } on PluginPublishException {
    rethrow;
  } on Object catch (error) {
    throw PluginPublishException(
      '市场插件包校验失败：$error',
      code: 'pack_invalid',
      exitCode: 8,
    );
  } finally {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  }
  files.sort();
  return <String, Object?>{
    'pluginId': resolved.pluginId,
    'version': resolved.version,
    'target': artifact.target,
    'sha256': digest,
    'size': bytes.length,
    'files': files,
    'packageValid': true,
  };
}

(String, String) _parseTarget(String? raw) {
  final target = (raw ?? '').trim().toLowerCase();
  if (target.isNotEmpty) {
    final parts = target.split('-');
    if (parts.length == 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return (parts[0], parts[1]);
    }
    throw PluginPublishException(
      'target 格式应为 platform-arch：$target',
      code: 'usage',
      exitCode: 2,
    );
  }
  if (Platform.isWindows) {
    return ('windows', 'x64');
  }
  if (Platform.isMacOS) {
    return ('macos', 'arm64');
  }
  return ('linux', 'x64');
}

/// 用 zip 字节构造市场下载测试包（仅测试/本地冒烟用）。
List<int> encodePluginZip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    final data = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, data.length, data));
  }
  return ZipEncoder().encode(archive);
}
