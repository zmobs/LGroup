import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../models/deployer.dart';
import '../models/project_capability.dart';
import '../models/serve_runner.dart';

/// 工程自带的能力清单：`<工程根>/.dobuilder/capabilities.json`。
///
/// 清单只描述「这个工程具备哪些能力」以及每项能力怎么执行，不写任何本机状态
/// （源码指纹与执行时间留在 `recent_projects.json`），避免团队提交互相覆盖。
class ProjectCapabilitiesManifest {
  const ProjectCapabilitiesManifest(this.capabilities);

  final ProjectCapabilities capabilities;

  static const String relativePath = '.dobuilder/capabilities.json';

  static String pathFor(String projectPath) =>
      p.join(projectPath, '.dobuilder', 'capabilities.json');

  static Future<ProjectCapabilities> read(String projectPath) async {
    final file = File(pathFor(projectPath));
    if (!await file.exists()) {
      return ProjectCapabilities.empty;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      // v3：显式 `version: 3` 是权威标记；没有版本号的旧清单再按容器写法判断
      // （`deploy.verify`、仅 `manualUrl` 的部署容器，或环境声明 `runner`）。
      // 只写 `manualUrl` 的 v3 容器不能被误当成 v2 的平铺 deploy。
      if (decoded is Map) {
        final version = decoded['version'];
        if (version == 3 || version == '3' || _isV3(decoded)) {
          return _parseV3(decoded, projectPath);
        }
      }
      // v2：出现 `lifecycle` 根节点即按新结构解析。
      if (decoded is Map && decoded['lifecycle'] is Map) {
        return _parseV2(decoded, projectPath);
      }
      return _parseV1(decoded, projectPath);
    } on Object catch (error) {
      AppLogger.instance.warn(
        'Capability',
        '读取工程能力清单失败：$projectPath',
        error: error,
      );
      return ProjectCapabilities.empty;
    }
  }

  /// 是否 v3 清单：`lifecycle.deploy` 是容器（`verify`，或只有 `manualUrl`），
  /// 或任一构建环境声明了 `runner`（当前只有 github 是非缺省值）。其余按 v2 兼容读取。
  static bool _isV3(Map decoded) {
    final lifecycle = decoded['lifecycle'];
    if (lifecycle is! Map) {
      return false;
    }
    final deploy = lifecycle['deploy'];
    if (deploy is Map) {
      if (deploy.containsKey('verify')) {
        return true;
      }
      // v3 的 deploy 容器可以只有 manualUrl（没有 verify）；v2 的平铺 deploy
      // 把 url / scheme 放在同一层，用这两个键区分，避免把 v2 的验证地址吞掉。
      final flatVerify =
          deploy.containsKey('url') || deploy.containsKey('scheme');
      if (deploy.containsKey('manualUrl') && !flatVerify) {
        return true;
      }
    }
    final build = lifecycle['build'];
    if (build is Map && build['environments'] is Map) {
      for (final value in (build['environments'] as Map).values) {
        if (value is Map && value.containsKey('runner')) {
          return true;
        }
      }
    }
    return false;
  }

  /// v1：`capabilities[]`（含 build）+ 根节点 `remoteVersion`。
  ///
  /// 行为与重构前一致（items 原样保留），额外把构建能力反向合成为一个
  /// [BuildLifecycle] 视图，供后续按环境执行与缓存，不影响既有调用方。
  static ProjectCapabilities _parseV1(Object? decoded, String projectPath) {
    Object? rawList;
    Object? rawRemote;
    if (decoded is List) {
      rawList = decoded;
    } else if (decoded is Map) {
      rawList = decoded['capabilities'];
      rawRemote = decoded['remoteVersion'];
    }
    if (rawList is! List) {
      return ProjectCapabilities.empty;
    }
    final items = <ProjectCapability>[];
    final seen = <String>{};
    for (var index = 0; index < rawList.length; index++) {
      final capability = ProjectCapability.fromJson(
        rawList[index],
        index: index,
      );
      if (capability == null) {
        continue;
      }
      // id 重复时保留第一项，避免状态互相覆盖。
      if (!seen.add(capability.id)) {
        AppLogger.instance.warn(
          'Capability',
          '能力 id 重复，已忽略：${capability.id}（$projectPath）',
        );
        continue;
      }
      _warnIfRunnerMisconfigured(rawList[index], capability, projectPath);
      items.add(capability);
    }
    RemoteVersion? remoteVersion;
    if (rawRemote != null) {
      remoteVersion = RemoteVersion.fromJson(rawRemote);
      if (remoteVersion == null) {
        AppLogger.instance.warn(
          'Capability',
          'remoteVersion 配置非法，已忽略（$projectPath）',
        );
      } else {
        _warnIfManualUrlDropped(rawRemote, remoteVersion, projectPath);
      }
    }
    // 裸列表写法没有根节点，也就没有 remoteVersion。
    if (rawList.isEmpty && remoteVersion == null) {
      return ProjectCapabilities.empty;
    }
    final builds = items
        .where((item) => item.kind == CapabilityKind.build)
        .toList();
    BuildLifecycle? build;
    if (builds.isNotEmpty) {
      final environments = <String, BuildEnvironment>{};
      for (final capability in builds) {
        environments[capability.id] = BuildEnvironment.fromLegacyCapability(
          capability,
        );
      }
      build = BuildLifecycle(
        defaultEnvironment: builds.first.id,
        environments: environments,
      );
    }
    return ProjectCapabilities(
      items,
      remoteVersion: remoteVersion,
      build: build,
    );
  }

  /// v2：`lifecycle.build.environments` + `lifecycle.deploy` + 仅剩额外动作的
  /// `capabilities[]`。
  ///
  /// 为在重构期保持执行编排与 UI 不变，这里把每个构建环境合成一个
  /// [CapabilityKind.build] 能力注入 [ProjectCapabilities.items]（id 约定为
  /// `build.<env>`）；run / serve / publish 通过 `environment` 或 `buildId`
  /// 指向它。
  static ProjectCapabilities _parseV2(
    Map<dynamic, dynamic> decoded,
    String projectPath,
  ) {
    final lifecycle = Map<String, dynamic>.from(decoded['lifecycle'] as Map);
    RemoteVersion? remoteVersion;
    final rawDeploy = lifecycle['deploy'];
    if (rawDeploy is Map) {
      remoteVersion = RemoteVersion.fromJson(rawDeploy);
      if (remoteVersion == null) {
        AppLogger.instance.warn('Capability', 'deploy 配置非法，已忽略（$projectPath）');
      } else {
        _warnIfManualUrlDropped(rawDeploy, remoteVersion, projectPath);
      }
    }
    final parsed = _parseBuildAndExtras(decoded, projectPath);
    final hasBuild = parsed.build != null && parsed.build!.isNotEmpty;
    if (parsed.items.isEmpty &&
        remoteVersion == null &&
        !hasBuild &&
        parsed.artifacts == null) {
      return ProjectCapabilities.empty;
    }
    return ProjectCapabilities(
      parsed.items,
      remoteVersion: remoteVersion,
      build: parsed.build,
      artifacts: parsed.artifacts,
      openEnabled: parsed.openEnabled,
    );
  }

  /// v3：`lifecycle.deploy` 是容器（`verify` + `manualUrl`），构建环境可声明
  /// `runner: github`。其余与 v2 一致：构建环境合成 `build.<env>` 能力，
  /// run / serve / publish 仍通过 `environment` / `buildId` 指向它。
  static ProjectCapabilities _parseV3(
    Map<dynamic, dynamic> decoded,
    String projectPath,
  ) {
    final lifecycle = Map<String, dynamic>.from(decoded['lifecycle'] as Map);

    DeploymentLifecycle? deployment;
    RemoteVersion? verify;
    var manualUrl = '';
    final rawDeploy = lifecycle['deploy'];
    if (rawDeploy is Map) {
      final rawVerify = rawDeploy['verify'];
      if (rawVerify is Map) {
        verify = RemoteVersion.fromJson(rawVerify);
        if (verify == null) {
          AppLogger.instance.warn(
            'Capability',
            'deploy.verify 配置非法，已忽略（$projectPath）',
          );
        }
      }
      final rawManual = rawDeploy['manualUrl'];
      if (rawManual is String && rawManual.trim().isNotEmpty) {
        final candidate = rawManual.trim();
        manualUrl = RemoteVersion.validateManualUrl(candidate) == null
            ? candidate
            : '';
        if (manualUrl.isEmpty) {
          AppLogger.instance.warn(
            'Capability',
            'deploy.manualUrl 配置非法，已忽略（$projectPath）',
          );
        }
      }
      // 兼容：verify 里也写了 manualUrl 时，容器级为空则回退到 verify。
      if (manualUrl.isEmpty && verify != null && verify.manualUrl.isNotEmpty) {
        manualUrl = verify.manualUrl;
      }
      final target = _parseDeployTarget(rawDeploy['deployer'], projectPath);
      if (verify != null || manualUrl.isNotEmpty || target != null) {
        deployment = DeploymentLifecycle(
          verify: verify,
          manualUrl: manualUrl,
          target: target,
        );
      }
    }

    final parsed = _parseBuildAndExtras(decoded, projectPath);
    final hasBuild = parsed.build != null && parsed.build!.isNotEmpty;
    if (parsed.items.isEmpty &&
        deployment == null &&
        !hasBuild &&
        parsed.artifacts == null) {
      return ProjectCapabilities.empty;
    }
    return ProjectCapabilities(
      parsed.items,
      // 旧调用方（工程页、能力面板）仍读 remoteVersion；v3 把 verify 同时
      // 镜像到该字段，新代码优先读 deployment，避免两边行为分叉。
      remoteVersion: verify,
      deployment: deployment,
      build: parsed.build,
      artifacts: parsed.artifacts,
      openEnabled: parsed.openEnabled,
    );
  }

  /// v2/v3 共用的「构建环境 + 额外能力 + 产物声明 + open 开关」解析结果。
  static ({
    List<ProjectCapability> items,
    BuildLifecycle? build,
    ArtifactsLifecycle? artifacts,
    bool openEnabled,
  })
  _parseBuildAndExtras(Map decoded, String projectPath) {
    final lifecycle = Map<String, dynamic>.from(decoded['lifecycle'] as Map);
    final items = <ProjectCapability>[];
    final seen = <String>{};
    BuildLifecycle? build;
    ArtifactsLifecycle? artifacts;
    final rawArtifacts = lifecycle['artifacts'];
    if (rawArtifacts != null) {
      artifacts = ArtifactsLifecycle.fromJson(rawArtifacts);
      if (artifacts == null || !artifacts.isValid) {
        AppLogger.instance.warn(
          'Capability',
          'artifacts 配置无效（缺少 workflow 或 targets），已忽略（$projectPath）',
        );
        artifacts = null;
      }
    }
    var openEnabled = true;
    final rawOpen = lifecycle['open'];
    if (rawOpen is Map && rawOpen['enabled'] == false) {
      openEnabled = false;
    }
    final rawBuild = lifecycle['build'];
    if (rawBuild is Map) {
      build = BuildLifecycle.fromJson(rawBuild);
      for (final env in build.environments.values) {
        final capability = ProjectCapability(
          id: env.id,
          kind: CapabilityKind.build,
          label: env.title,
          script: env.hasScript ? env.script : null,
          artifacts: env.artifacts,
          cache: env.cache,
          environment: env.name,
          vars: env.vars,
          runner: env.runner,
          github: env.github,
        );
        if (capability.isValid && seen.add(capability.id)) {
          items.add(capability);
        } else if (!capability.isValid) {
          AppLogger.instance.warn(
            'Capability',
            '构建环境 ${env.name} 配置无效（缺脚本或 GitHub workflow/artifact），已忽略（$projectPath）',
          );
        }
      }
    }
    final rawCapabilities = decoded['capabilities'];
    if (rawCapabilities is List) {
      for (var index = 0; index < rawCapabilities.length; index++) {
        final capability = ProjectCapability.fromJson(
          rawCapabilities[index],
          index: index,
        );
        if (capability == null) {
          continue;
        }
        // 构建属于生命周期，忽略额外能力列表中残留的 build 项。
        if (capability.kind == CapabilityKind.build && build != null) {
          continue;
        }
        if (!seen.add(capability.id)) {
          AppLogger.instance.warn(
            'Capability',
            '能力 id 重复，已忽略：${capability.id}（$projectPath）',
          );
          continue;
        }
        _warnIfRunnerMisconfigured(
          rawCapabilities[index],
          capability,
          projectPath,
        );
        items.add(capability);
      }
    }
    return (
      items: items,
      build: build,
      artifacts: artifacts,
      openEnabled: openEnabled,
    );
  }

  /// 解析 `lifecycle.deploy.deployer`（P3 只定形）。
  ///
  /// 未知部署器丢弃并提示可用 id；清单里出现的凭据键一律剥离，只记警告——
  /// 凭据必须来自本机凭据库，不能进团队共享的清单。
  static DeployTarget? _parseDeployTarget(Object? raw, String projectPath) {
    if (raw is! Map) {
      return null;
    }
    final parsed = DeployTarget.parse(raw);
    final target = parsed.target;
    if (target == null) {
      final rawId = raw['id'];
      final id = rawId is String ? rawId.trim() : '';
      AppLogger.instance.warn(
        'Capability',
        id.isEmpty
            ? 'deploy.deployer 缺少 id，已忽略（$projectPath）'
            : '未知的部署器「$id」，已忽略；可用：'
                  '${kDeployerSpecs.keys.join(' / ')}（$projectPath）',
      );
      return null;
    }
    if (parsed.rejectedCredentialKeys.isNotEmpty) {
      AppLogger.instance.warn(
        'Capability',
        'deploy.deployer 的凭据键已剥离（凭据不进清单）：'
            '${parsed.rejectedCredentialKeys.join(' / ')}（$projectPath）',
      );
    }
    return target;
  }

  /// 运行器配置自检。
  ///
  /// 未知 id 会让能力在解析时被丢弃，这里留下可定位的警告；`runner` 与
  /// `script` 同时出现时按运行器执行，提示作者删掉脚本；非法端口按自动分配。
  static void _warnIfRunnerMisconfigured(
    Object? raw,
    ProjectCapability capability,
    String projectPath,
  ) {
    if (!capability.usesRunner) {
      return;
    }
    final runnerId = capability.runnerId.trim();
    if (!ServeRunnerSpec.isKnown(runnerId)) {
      AppLogger.instance.warn(
        'Capability',
        '未知的运行器「$runnerId」，已忽略「${capability.id}」；'
            '可用：${kServeRunnerSpecs.keys.join(' / ')}（$projectPath）',
      );
      return;
    }
    if (capability.script?.isConfigured ?? false) {
      AppLogger.instance.warn(
        'Capability',
        '「${capability.id}」同时配置了 script 与 runner，按 runner「$runnerId」执行（$projectPath）',
      );
    }
    final rawPort = raw is Map ? raw['port'] : null;
    if (rawPort != null && capability.port == null) {
      final text = '$rawPort'.trim().toLowerCase();
      if (text.isNotEmpty && text != 'auto') {
        AppLogger.instance.warn(
          'Capability',
          '「${capability.id}」的 port 取值「$rawPort」非法，已改为自动分配（$projectPath）',
        );
      }
    }
  }

  /// 手动部署地址非法时只丢弃该字段，这里补一条日志便于排查。
  static void _warnIfManualUrlDropped(
    Object? raw,
    RemoteVersion parsed,
    String projectPath,
  ) {
    if (parsed.manualUrl.isNotEmpty || raw is! Map) {
      return;
    }
    final rawUrl = raw['manualUrl'];
    if (rawUrl is String && rawUrl.trim().isNotEmpty) {
      AppLogger.instance.warn(
        'Capability',
        'deploy.manualUrl 配置非法，已忽略（$projectPath）',
      );
    }
  }
}
