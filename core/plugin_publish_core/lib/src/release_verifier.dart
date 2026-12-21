import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';

import 'models.dart';

/// 下载一个 Release 资产；发布编排传 `GitHubClient.downloadAsset`，测试可传内存 map。
typedef AssetFetcher = Future<List<int>> Function(
  ReleaseAssetInfo asset, {
  int maxBytes,
});

/// 校验一个 Release 是否满足市场同步的契约。
///
/// 规则来自 `doc/plugin-repo-convention.md` 与 `server/src/market.ts`：
/// - 必须有 `manifest.json`、`ui.json`；
/// - `manifest.id` / `manifest.version` 必须与插件 id / tag 一致；
/// - 每个 `<id>-<version>-<platform>-<arch>.zip` 必须有同名 `.sha256`，
///   内容是纯 64 位十六进制（不能带文件名）；
/// - 平台/架构只接受 `windows|macos` × `x64|arm64`；
/// - 可选下载 zip 复核摘要（默认只校验旁路格式与大小）。
Future<ReleaseVerification> verifyRelease({
  required GitHubReleaseInfo release,
  required AssetFetcher fetch,
  required String pluginId,
  required String version,
  Set<String> expectedTargets = const <String>{},
  bool verifyBytes = false,
  int maxZipBytes = 100 * 1024 * 1024,
  int maxJsonBytes = 1024 * 1024,
}) async {
  final issues = <String>[];
  final warnings = <String>[];
  final digests = <String, String>{};
  final targets = <String>[];
  String? manifestId;
  String? manifestVersion;
  var uiValid = false;

  final manifestAsset = release.asset('manifest.json');
  if (manifestAsset == null) {
    issues.add('Release 缺少 manifest.json');
  } else {
    final bytes = await _tryFetch(
      fetch,
      manifestAsset,
      maxBytes: maxJsonBytes,
      issues: issues,
    );
    if (bytes != null) {
      final map = _decodeMap(bytes);
      if (map == null) {
        issues.add('manifest.json 不是合法 JSON 对象');
      } else {
        manifestId = _string(map['id']);
        manifestVersion = _string(map['version']);
        if (manifestId != pluginId) {
          issues.add(
            'manifest.id=${manifestId ?? 'null'} 与插件 id $pluginId 不一致',
          );
        }
        if (manifestVersion != version) {
          issues.add(
            'manifest.version=${manifestVersion ?? 'null'} 与 tag 版本 $version 不一致',
          );
        }
        final hostApi = _int(map['hostApiVersion'] ?? map['apiVersion']);
        final uiSchema = _int(map['uiSchemaVersion'] ?? map['schemaVersion']);
        if (hostApi == null || hostApi < 1) {
          issues.add('manifest.hostApiVersion 缺失或不是 ≥1 的整数');
        }
        if (uiSchema == null || uiSchema < 1) {
          issues.add('manifest.uiSchemaVersion 缺失或不是 ≥1 的整数');
        }
        final uses = <String>{
          if (map['uses'] is List)
            for (final raw in map['uses'] as List)
              if (raw is String && raw.trim().isNotEmpty) raw.trim(),
        };
        final uiAsset = release.asset('ui.json') ?? release.asset('UI.json');
        if (uiAsset == null) {
          issues.add('Release 缺少 ui.json');
        } else {
          final uiBytes = await _tryFetch(
            fetch,
            uiAsset,
            maxBytes: maxJsonBytes,
            issues: issues,
          );
          if (uiBytes != null) {
            final uiMap = _decodeValue(uiBytes);
            if (uiMap == null) {
              issues.add('ui.json 不是合法 JSON');
            } else {
              final result = parsePluginUiDocument(
                uiMap,
                allowedActions: uses.isEmpty ? null : uses,
              );
              if (result.value == null || result.hasErrors) {
                issues.add('ui.json 校验失败：${summarizeIssues(result.issues)}');
              } else {
                uiValid = true;
              }
              for (final issue in result.warnings) {
                warnings.add('ui.json: ${issue.message}');
              }
            }
          }
        }
      }
    }
  }

  final prefix = '$pluginId-$version-';
  final zipAssets = <ReleaseAssetInfo>[
    for (final asset in release.assets)
      if (asset.name.startsWith(prefix) && asset.name.endsWith('.zip')) asset,
  ];
  if (zipAssets.isEmpty) {
    issues.add('Release 里没有 ${prefix}*.zip 产物');
  }

  for (final zip in zipAssets) {
    final target = zip.name.substring(
      prefix.length,
      zip.name.length - '.zip'.length,
    );
    if (!_targetPattern.hasMatch(target)) {
      issues.add('产物名 ${zip.name} 的 platform-arch 不合法');
      continue;
    }
    if (zip.size <= 0) {
      issues.add('产物 ${zip.name} 大小为 0 或缺失');
    } else if (zip.size > maxZipBytes) {
      issues.add('产物 ${zip.name} 超过大小上限 ${maxZipBytes ~/ 1024 ~/ 1024} MB');
    }
    final sidecarName = '${zip.name}.sha256';
    final sidecar = release.asset(sidecarName);
    if (sidecar == null) {
      issues.add('缺少 $sidecarName');
      continue;
    }
    final sidecarBytes = await _tryFetch(
      fetch,
      sidecar,
      maxBytes: 4096,
      issues: issues,
    );
    if (sidecarBytes == null) {
      continue;
    }
    final rawDigest = utf8.decode(sidecarBytes, allowMalformed: true).trim();
    if (!_digestPattern.hasMatch(rawDigest)) {
      issues.add('$sidecarName 必须是纯 64 位十六进制（不能带文件名）');
      continue;
    }
    final digest = rawDigest.toLowerCase();
    digests[target] = digest;
    targets.add(target);

    if (verifyBytes) {
      final zipBytes = await _tryFetch(
        fetch,
        zip,
        maxBytes: maxZipBytes,
        issues: issues,
      );
      if (zipBytes != null) {
        final actual = sha256.convert(zipBytes).toString();
        if (actual != digest) {
          issues.add('${zip.name} 实际 SHA256 与 $sidecarName 不一致');
        }
      }
    }
  }

  for (final expected in expectedTargets) {
    if (!digests.containsKey(expected)) {
      issues.add('缺少期望平台产物 $expected');
    }
  }

  final extraZips = <String>[
    for (final asset in release.assets)
      if (asset.name.endsWith('.zip') && !asset.name.startsWith(prefix))
        asset.name,
  ];
  if (extraZips.isNotEmpty) {
    warnings.add('Release 里还有不属于本插件的 zip：${extraZips.join('、')}');
  }

  targets.sort();
  return ReleaseVerification(
    ok: issues.isEmpty,
    issues: issues,
    warnings: warnings,
    targets: targets,
    digests: digests,
    manifestId: manifestId,
    manifestVersion: manifestVersion,
    uiValid: uiValid,
  );
}

final RegExp _targetPattern = RegExp(r'^(windows|macos)-(x64|arm64)$');
final RegExp _digestPattern = RegExp(r'^[a-fA-F0-9]{64}$');

Future<List<int>?> _tryFetch(
  AssetFetcher fetch,
  ReleaseAssetInfo asset, {
  required int maxBytes,
  required List<String> issues,
}) async {
  try {
    final bytes = await fetch(asset, maxBytes: maxBytes);
    if (bytes.length > maxBytes) {
      issues.add('资产 ${asset.name} 超过大小上限');
      return null;
    }
    return bytes;
  } on Object catch (error) {
    issues.add('下载资产 ${asset.name} 失败：$error');
    return null;
  }
}

Object? _decodeValue(List<int> bytes) {
  try {
    return jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return null;
  }
}

Map<String, Object?>? _decodeMap(List<int> bytes) {
  final value = _decodeValue(bytes);
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is String) {
      result[key] = entry.value;
    }
  }
  return result;
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return null;
}
