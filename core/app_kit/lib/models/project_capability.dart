// ignore_for_file: prefer_initializing_formals
import 'dart:convert';

import 'deployer.dart';
import 'serve_runner.dart';

/// 工程能力种类。
///
/// 工程默认不具备任何能力；在工程根 `.dobuilder/capabilities.json` 中声明后
/// 才会出现对应入口。构建、运行、发布拆成独立能力，便于不同工程自由组合。
///
/// 「本地调试」不是独立种类：它是 [run] 的一种执行形态（[RunMode.server] /
/// [RunMode.static]），清单里旧的 `kind: "serve"` 仍会解析成 `run` + 对应形态。
enum CapabilityKind {
  build(label: '构建', iconKey: 'build'),
  run(label: '运行', iconKey: 'play'),
  open(label: '打开', iconKey: 'open'),
  publish(label: '发布', iconKey: 'cloud');

  const CapabilityKind({required this.label, required this.iconKey});

  final String label;
  final String iconKey;

  static CapabilityKind? parse(Object? value) {
    if (value is! String) {
      return null;
    }
    final normalized = value.trim().toLowerCase();
    for (final kind in values) {
      if (kind.name == normalized) {
        return kind;
      }
    }
    return null;
  }
}

/// 运行入口的执行形态。
///
/// 「运行」是业务阶段，形态只决定怎么把它跑起来：
/// - [artifact]：打开已构建的产物（可执行文件 / 安装包 / 依赖构建环境的程序），
///   受源码新鲜度（`stale`）约束，是缺省形态；
/// - [server]：从源码起一个常驻的开发服务器（`flutter run -d web-server`、
///   `go run .` 或工程自带脚本），占端口、可停止，不等构建、不判过期；
/// - [static]：用内置静态服务器托管构建产物目录（`staticRoot`）。
enum RunMode {
  artifact(label: '打开产物', jsonValue: null),
  server(label: '开发服务器', jsonValue: 'server'),
  static(label: '静态托管', jsonValue: 'static');

  const RunMode({required this.label, required this.jsonValue});

  final String label;

  /// 写回清单的取值；缺省 [artifact] 不落盘，保持清单精简。
  final String? jsonValue;

  static RunMode? parse(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value.trim().toLowerCase()) {
      'server' || 'serve' || 'dev-server' => RunMode.server,
      'static' => RunMode.static,
      'artifact' || 'open' => RunMode.artifact,
      _ => null,
    };
  }
}

/// 构建执行方式。
///
/// - [local]：工程自带脚本在本机起进程构建（v1/v2 唯一方式，缺省）；
/// - [github]：push 到远端后由 GitHub Actions 构建，再把产物取回本机。
enum BuildRunner {
  local(label: '本地构建'),
  github(label: 'GitHub Actions 构建');

  const BuildRunner({required this.label});

  final String label;

  static BuildRunner parse(Object? value) {
    if (value is! String) {
      return BuildRunner.local;
    }
    return switch (value.trim().toLowerCase()) {
      'github' => BuildRunner.github,
      _ => BuildRunner.local,
    };
  }

  /// 缺省 [local] 不落盘，保持旧清单写盘结果不变。
  String? get jsonValue => switch (this) {
    BuildRunner.local => null,
    BuildRunner.github => 'github',
  };
}

/// 「GitHub Actions 构建」的声明式配置。
///
/// 凭据不在这里：token 只走本机链（环境变量 → ~/.config/dobuilder/github_token
/// → git credential），清单是可提交、团队共享的，禁止写入任何秘密。
class GitHubBuildConfig {
  const GitHubBuildConfig({
    this.repo = '',
    this.workflow = '',
    this.ref = '',
    this.inputs = const <String, String>{},
    this.artifact = '',
    this.artifactPath = '',
  });

  /// `owner/repo`；为空时取工程 origin 的第一段路径。
  final String repo;

  /// workflow 文件名，如 `build-release.yml`。
  final String workflow;

  /// 触发分支 / tag；为空时取当前分支。
  final String ref;

  /// workflow_dispatch 的输入参数，参与构建签名。
  final Map<String, String> inputs;

  /// 要下载的 artifact 名。
  final String artifact;

  /// 解压落点，相对工程根；为空时落到 `build/dobuilder/<env>`。
  final String artifactPath;

  bool get isValid => workflow.trim().isNotEmpty && artifact.trim().isNotEmpty;

  Map<String, Object?> toJson() => {
    if (repo.trim().isNotEmpty) 'repo': repo,
    'workflow': workflow,
    if (ref.trim().isNotEmpty) 'ref': ref,
    if (inputs.isNotEmpty) 'inputs': inputs,
    'artifact': artifact,
    if (artifactPath.trim().isNotEmpty) 'artifactPath': artifactPath,
  };

  factory GitHubBuildConfig.fromJson(Object? raw) {
    if (raw is! Map) {
      return const GitHubBuildConfig();
    }
    final json = Map<String, dynamic>.from(raw);
    String text(Object? value) => value is String ? value.trim() : '';
    final inputs = <String, String>{};
    final rawInputs = json['inputs'];
    if (rawInputs is Map) {
      rawInputs.forEach((key, value) {
        if (key is String && key.trim().isNotEmpty && value != null) {
          inputs[key.trim()] = '$value';
        }
      });
    }
    return GitHubBuildConfig(
      repo: text(json['repo']),
      workflow: text(json['workflow']),
      ref: text(json['ref']),
      inputs: Map.unmodifiable(inputs),
      artifact: text(json['artifact']),
      artifactPath: text(json['artifactPath']),
    );
  }
}

/// 运行入口在「产物存在、但当前源码还没重新构建」时的处理策略。
///
/// - [warn]（缺省）：仍然允许运行上次构建的产物，界面上标注构建时间与「当前
///   源码有改动」，把「是否新鲜」交给用户判断；
/// - [block]：严格模式，源码没重新构建就不许运行，只给「验证包」这类不能含糊
///   的入口用；
/// - [build]：先构建依赖环境（命中缓存则跳过），成功后再打开产物；构建失败
///   就不启动。
///
/// 旧产物是否允许运行与「构建缓存是否命中」是两件事：缓存只说明产物对应哪份
/// 源码，不该单独决定运行许可（见 `doc/engineering-module.md`）。
enum RunStalePolicy {
  warn,
  block,
  build;

  static RunStalePolicy parse(Object? value) {
    if (value is! String) {
      return RunStalePolicy.warn;
    }
    return switch (value.trim().toLowerCase()) {
      'block' => RunStalePolicy.block,
      'build' => RunStalePolicy.build,
      _ => RunStalePolicy.warn,
    };
  }

  /// 写回清单的取值；默认值不落盘，保持清单精简。
  String? get jsonValue => switch (this) {
    RunStalePolicy.warn => null,
    RunStalePolicy.block => 'block',
    RunStalePolicy.build => 'build',
  };
}

/// 能力要执行的脚本。
class CapabilityScript {
  const CapabilityScript({
    this.path = '',
    this.arguments = const [],
    this.workingDirectory = '',
  });

  /// 脚本路径；可相对工程根，保存时由 `resolveBuildPath` 解析。
  final String path;

  final List<String> arguments;

  /// 工作目录；空串表示沿用脚本所在目录。
  final String workingDirectory;

  bool get isConfigured => path.trim().isNotEmpty;

  Map<String, Object?> toJson() => {
    'path': path,
    'arguments': arguments,
    'workingDirectory': workingDirectory,
  };

  factory CapabilityScript.fromJson(Map<String, dynamic> json) {
    final arguments = <String>[];
    final rawArguments = json['arguments'];
    if (rawArguments is List) {
      for (final item in rawArguments) {
        if (item is String && item.isNotEmpty) {
          arguments.add(item);
        }
      }
    }
    String text(Object? value) => value is String ? value.trim() : '';
    return CapabilityScript(
      path: text(json['path']),
      arguments: arguments,
      workingDirectory: text(json['workingDirectory']),
    );
  }
}

/// 一个工程能力。
class ProjectCapability {
  const ProjectCapability({
    required this.id,
    required this.kind,
    this.label = '',
    this.script,
    this.artifacts = const [],
    this.url = '',
    this.buildId = '',
    this.environment = '',
    this.staticRoot = '',
    this.mode = RunMode.artifact,
    this.cache = true,
    this.stale = RunStalePolicy.warn,
    this.vars = const {},
    this.runner = BuildRunner.local,
    this.runnerId = '',
    this.workingDirectory = '',
    this.port,
    this.healthUrl = '',
    this.github,
  });

  /// 工程内唯一 id，用于保存指纹基线与匹配运行记录。
  final String id;
  final CapabilityKind kind;
  final String label;
  final CapabilityScript? script;

  /// 产物通配符（文件）；支持 `*` `/` `?` `/` `**`，可相对工程根。
  final List<String> artifacts;

  /// open 能力要打开的网址；长驻运行入口（[RunMode.server] / [RunMode.static]）
  /// 则在端口就绪后自动打开它。
  final String url;

  /// publish / run 依赖的构建能力 id；执行前会先按缓存门禁构建。
  final String buildId;

  /// v2 运行 / 发布能力选用的构建环境名（如 `debug`）；当未显式写 `buildId`
  /// 时按 `build.<environment>` 解析到生命周期里的对应环境构建。
  final String environment;

  /// [RunMode.static] 托管的静态目录（相对工程根或绝对）；配置后由 LGroup
  /// 内置服务器提供，无需外部脚本。
  final String staticRoot;

  /// 运行入口的执行形态；仅对 [CapabilityKind.run] 有意义，缺省 [RunMode.artifact]。
  final RunMode mode;

  /// 是否按源码指纹跳过重复执行；构建类默认开启。
  final bool cache;

  /// 源码变了但没重新构建时，运行入口是「照常运行旧产物」还是「禁止运行」。
  final RunStalePolicy stale;

  /// 执行时注入进程的环境变量（v2 构建环境的 `vars`）。
  final Map<String, String> vars;

  /// 构建执行方式；仅对 [CapabilityKind.build] 有意义，缺省本地。
  final BuildRunner runner;

  /// GitHub Actions 构建配置；[runner] 为 github 时必须有。
  final GitHubBuildConfig? github;

  String get title => label.trim().isNotEmpty ? label.trim() : kind.label;

  String get primaryArtifact => artifacts.isEmpty ? '' : artifacts.first.trim();

  /// 构建配置签名：脚本 / 参数 / 工作目录 / 环境变量 / 产物通配符任一变化，
  /// 都说明产物对不上当前配置，缓存必须失效。
  ///
  /// 执行方式（runner）与其 GitHub 配置（workflow / ref / inputs / artifact）
  /// 也参与签名：从本地切到 Actions、或改 inputs，旧产物都不能复用。
  /// 只包含会影响产物的字段：改 label、改 `cache` 不会触发重新构建。
  String get buildSignature => jsonEncode({
    'script': script?.toJson() ?? const <String, Object?>{},
    'artifacts': artifacts,
    'vars': vars,
    'environment': environment,
    'runner': runner.name,
    if (runner == BuildRunner.github) 'github': github?.toJson(),
  });

  /// 该构建能力是否由远端 Actions 执行。
  bool get isRemoteBuild =>
      kind == CapabilityKind.build && runner == BuildRunner.github;

  /// run 的内置运行器 id（清单里的 `runner` 字段，如 `flutter-web`）。
  ///
  /// 与 [script] 互斥：配了运行器就由 LGroup 负责检测工具链、构造命令和
  /// 等待就绪，不需要工程自带脚本。可用类型见 `models/serve_runner.dart`。
  final String runnerId;

  /// 内置运行器的工作目录（相对工程根或绝对）；为空表示工程根。
  final String workingDirectory;

  /// 内置运行器期望的端口；为空表示自动分配。
  final int? port;

  /// 健康检查地址（`/healthz` 这类相对路径按服务地址解析）；
  /// 为空时只探 TCP 端口通断。
  final String healthUrl;

  /// [RunMode.static] 配了 staticRoot 时走内置服务器，不需要脚本。
  bool get usesBuiltInServer =>
      kind == CapabilityKind.run &&
      mode == RunMode.static &&
      staticRoot.trim().isNotEmpty;

  /// run 配了内置运行器：由 LGroup 起进程，不需要脚本。
  bool get usesRunner =>
      kind == CapabilityKind.run &&
      mode != RunMode.static &&
      runnerId.trim().isNotEmpty;

  /// 长驻运行入口：开发服务器 / 静态托管，需要「启动 / 停止」而不是打开产物。
  bool get isLongRunning =>
      kind == CapabilityKind.run && mode != RunMode.artifact;

  /// 打开已构建产物的运行入口：受源码新鲜度约束、可回退到依赖的构建能力。
  bool get opensArtifact =>
      kind == CapabilityKind.run && mode == RunMode.artifact;

  bool get requiresScript =>
      (kind == CapabilityKind.build && runner == BuildRunner.local) ||
      (kind == CapabilityKind.run &&
          !opensArtifact &&
          !usesBuiltInServer &&
          !usesRunner) ||
      kind == CapabilityKind.publish;

  /// 清单里的端口：整数、数字字符串，或 `auto` / 空（自动分配）。
  static int? parseRunnerPort(Object? raw) {
    if (raw is int) {
      return raw > 0 ? raw : null;
    }
    if (raw is String) {
      final value = raw.trim().toLowerCase();
      if (value.isEmpty || value == 'auto') {
        return null;
      }
      final parsed = int.tryParse(value);
      if (parsed != null && parsed > 0) {
        return parsed;
      }
    }
    return null;
  }

  bool get isValid {
    if (isRemoteBuild) {
      return github?.isValid ?? false;
    }
    switch (kind) {
      case CapabilityKind.build:
      case CapabilityKind.publish:
        return script?.isConfigured ?? false;
      case CapabilityKind.open:
        return url.trim().isNotEmpty || primaryArtifact.isNotEmpty;
      case CapabilityKind.run:
        return _runIsValid;
    }
  }

  bool get _runIsValid {
    switch (mode) {
      case RunMode.static:
        return staticRoot.trim().isNotEmpty;
      case RunMode.server:
        // 开发服务器从源码起：有内置运行器或脚本即可，不需要预先构建产物。
        if (usesRunner) {
          return ServeRunnerSpec.isKnown(runnerId);
        }
        return script?.isConfigured ?? false;
      case RunMode.artifact:
        if (usesRunner && !ServeRunnerSpec.isKnown(runnerId)) {
          return false;
        }
        // 打开产物的运行入口要有产物或依赖的构建环境，否则点了也没东西可起。
        return primaryArtifact.isNotEmpty || buildId.trim().isNotEmpty;
    }
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    if (kind == CapabilityKind.run && mode.jsonValue != null)
      'mode': mode.jsonValue,
    'label': label,
    if (script != null) 'script': script!.toJson(),
    'artifacts': artifacts,
    if (url.trim().isNotEmpty) 'url': url,
    if (buildId.trim().isNotEmpty) 'buildId': buildId,
    if (environment.trim().isNotEmpty) 'environment': environment,
    if (staticRoot.trim().isNotEmpty) 'staticRoot': staticRoot,
    'cache': cache,
    if (stale.jsonValue != null) 'stale': stale.jsonValue,
    if (vars.isNotEmpty) 'vars': vars,
    if (usesRunner) 'runner': runnerId,
    if (usesRunner && workingDirectory.trim().isNotEmpty)
      'workingDirectory': workingDirectory,
    if (usesRunner && port != null) 'port': port,
    if (usesRunner && healthUrl.trim().isNotEmpty) 'healthUrl': healthUrl,
    if (runner.jsonValue != null) 'runner': runner.jsonValue,
    if (runner == BuildRunner.github && github != null)
      'github': github!.toJson(),
  };

  static ProjectCapability? fromJson(Object? raw, {required int index}) {
    if (raw is! Map) {
      return null;
    }
    final json = Map<String, dynamic>.from(raw);
    String text(Object? value) => value is String ? value.trim() : '';
    final rawKind = text(json['kind']).toLowerCase();
    // `serve` 是历史别名：语义上就是「运行」，执行形态按字段推断为开发服务器 /
    // 静态托管，不再单独占一个顶层种类。
    final kind = switch (rawKind) {
      'serve' => CapabilityKind.run,
      _ => CapabilityKind.parse(rawKind),
    };
    if (kind == null) {
      return null;
    }
    final rawId = text(json['id']);
    final artifacts = <String>[];
    final rawArtifacts = json['artifacts'];
    if (rawArtifacts is String) {
      if (rawArtifacts.trim().isNotEmpty) {
        artifacts.add(rawArtifacts.trim());
      }
    } else if (rawArtifacts is List) {
      for (final item in rawArtifacts) {
        if (item is String && item.trim().isNotEmpty) {
          artifacts.add(item.trim());
        }
      }
    }
    CapabilityScript? script;
    final rawScript = json['script'];
    if (rawScript is Map) {
      script = CapabilityScript.fromJson(Map<String, dynamic>.from(rawScript));
    } else if (json['scriptPath'] is String) {
      // 兼容把脚本字段直接平铺在能力上的写法。
      script = CapabilityScript(
        path: text(json['scriptPath']),
        workingDirectory: text(json['workingDirectory']),
        arguments: const [],
      );
    }
    final environment = text(json['environment']);
    var buildId = text(json['buildId']);
    // v2：只写 environment 时，按约定解析到生命周期构建 `build.<env>`。
    if (buildId.isEmpty && environment.isNotEmpty) {
      buildId = 'build.$environment';
    }
    final vars = <String, String>{};
    final rawVars = json['vars'];
    if (rawVars is Map) {
      rawVars.forEach((key, value) {
        if (key is String && value is String && key.trim().isNotEmpty) {
          vars[key.trim()] = value;
        }
      });
    }
    final runner = BuildRunner.parse(json['runner']);
    GitHubBuildConfig? github;
    if (runner == BuildRunner.github && json['github'] is Map) {
      github = GitHubBuildConfig.fromJson(json['github']);
    }
    final staticRoot = text(json['staticRoot']);
    final runnerId = kind == CapabilityKind.run ? text(json['runner']) : '';
    final mode = kind == CapabilityKind.run
        ? (RunMode.parse(json['mode']) ??
              _inferRunMode(rawKind, staticRoot, runnerId))
        : RunMode.artifact;
    final capability = ProjectCapability(
      id: rawId.isEmpty ? '${kind.name}_$index' : rawId,
      kind: kind,
      label: text(json['label']),
      script: script,
      artifacts: artifacts,
      url: text(json['url']),
      buildId: buildId,
      environment: environment,
      staticRoot: staticRoot,
      mode: mode,
      cache: json['cache'] is bool ? json['cache'] as bool : true,
      stale: RunStalePolicy.parse(json['stale']),
      runnerId: runnerId,
      workingDirectory: text(json['workingDirectory']),
      port: parseRunnerPort(json['port']),
      healthUrl: text(json['healthUrl']),
      vars: vars,
      runner: runner,
      github: github,
    );
    return capability.isValid ? capability : null;
  }

  /// 未显式写 `mode` 时按字段推断执行形态：
  /// `staticRoot` → 静态托管；需要端口的运行器（flutter-web / go / java）或
  /// 历史 `kind: serve` → 开发服务器；其余 → 打开产物。
  static RunMode _inferRunMode(
    String rawKind,
    String staticRoot,
    String runnerId,
  ) {
    if (staticRoot.isNotEmpty) {
      return RunMode.static;
    }
    final spec = ServeRunnerSpec.find(runnerId);
    if (spec != null && spec.requiresPort) {
      return RunMode.server;
    }
    if (rawKind == 'serve') {
      return RunMode.server;
    }
    return RunMode.artifact;
  }
}

/// 「生命周期·构建」里的一个具名环境（如 debug / release）。
///
/// 对应 capabilities.json v2 中 `lifecycle.build.environments.<name>` 下的一个
/// `{}`。字段为白名单解析，未知键忽略不报错，为「后续给不同环境配变量或能力」
/// 预留扩展位。
class BuildEnvironment {
  const BuildEnvironment({
    required this.name,
    this.label = '',
    this.script = const CapabilityScript(),
    this.artifacts = const [],
    this.cache = true,
    this.vars = const {},
    this.runner = BuildRunner.local,
    this.github,
  });

  /// 环境名，如 `debug` / `release`；作为合成构建能力 id 与状态 key 的一部分。
  final String name;

  /// 展示名；为空时用 [name]。
  final String label;

  /// 该环境的构建脚本（命令 / 参数 / 工作目录）。
  final CapabilityScript script;

  /// 该环境的产物通配符；用于就绪判定与打开产物。
  final List<String> artifacts;

  /// 是否按源码指纹跳过重复构建。
  final bool cache;

  /// 该环境的构建变量，执行时注入脚本进程环境（local runner）。
  final Map<String, String> vars;

  /// 构建执行方式；缺省本地。
  final BuildRunner runner;

  /// GitHub Actions 构建配置；[runner] 为 github 时必须有。
  final GitHubBuildConfig? github;

  /// 生命周期构建环境的统一 id，v1 反查与 v2 合成构建能力共用此约定。
  String get id => 'build.$name';

  String get title => label.trim().isNotEmpty ? label.trim() : name;

  bool get hasScript => script.isConfigured;

  bool get isRemote => runner == BuildRunner.github;

  /// 该环境配置是否有效：本地要有脚本，GitHub 要有 workflow/artifact。
  bool get isValid =>
      isRemote ? (github?.isValid ?? false) : script.isConfigured;

  Map<String, Object?> toJson() => {
    if (label.trim().isNotEmpty) 'label': label,
    if (!isRemote) 'script': script.toJson(),
    'artifacts': artifacts,
    'cache': cache,
    if (vars.isNotEmpty) 'vars': vars,
    if (runner.jsonValue != null) 'runner': runner.jsonValue,
    if (isRemote && github != null) 'github': github!.toJson(),
  };

  factory BuildEnvironment.fromJson(String name, Object? raw) {
    final json = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    String text(Object? value) => value is String ? value.trim() : '';
    final artifacts = <String>[];
    final rawArtifacts = json['artifacts'];
    if (rawArtifacts is String) {
      if (rawArtifacts.trim().isNotEmpty) {
        artifacts.add(rawArtifacts.trim());
      }
    } else if (rawArtifacts is List) {
      for (final item in rawArtifacts) {
        if (item is String && item.trim().isNotEmpty) {
          artifacts.add(item.trim());
        }
      }
    }
    final rawScript = json['script'];
    final script = rawScript is Map
        ? CapabilityScript.fromJson(Map<String, dynamic>.from(rawScript))
        : const CapabilityScript();
    final vars = <String, String>{};
    final rawVars = json['vars'];
    if (rawVars is Map) {
      rawVars.forEach((key, value) {
        if (key is String && value is String && key.trim().isNotEmpty) {
          vars[key.trim()] = value;
        }
      });
    }
    final runner = BuildRunner.parse(json['runner']);
    GitHubBuildConfig? github;
    if (runner == BuildRunner.github && json['github'] is Map) {
      github = GitHubBuildConfig.fromJson(json['github']);
    }
    return BuildEnvironment(
      name: name,
      label: text(json['label']),
      script: script,
      artifacts: artifacts,
      cache: json['cache'] is bool ? json['cache'] as bool : true,
      vars: vars,
      runner: runner,
      github: github,
    );
  }

  /// 由 v1 的一个构建能力合成等价环境，保证旧清单也能产出生命周期结构。
  factory BuildEnvironment.fromLegacyCapability(ProjectCapability capability) {
    return BuildEnvironment(
      name: capability.id,
      label: capability.label,
      script: capability.script ?? const CapabilityScript(),
      artifacts: capability.artifacts,
      cache: capability.cache,
    );
  }
}

/// 「构建完毕」的判定策略，来自清单 `lifecycle.build.completion`。
enum BuildCompletion {
  /// 任一环境构建完毕即算完成。
  any,

  /// 全部环境都构建完毕才算完成。
  all,

  /// 只认默认环境（未配置时的行为，保持向后兼容）。
  onlyDefault;

  static BuildCompletion parse(Object? value) {
    if (value is! String) {
      return BuildCompletion.onlyDefault;
    }
    return switch (value.trim().toLowerCase()) {
      'any' => BuildCompletion.any,
      'all' => BuildCompletion.all,
      _ => BuildCompletion.onlyDefault,
    };
  }

  /// 写回清单的取值；[onlyDefault] 是默认值，不必落盘。
  String? get jsonValue => switch (this) {
    BuildCompletion.any => 'any',
    BuildCompletion.all => 'all',
    BuildCompletion.onlyDefault => null,
  };
}

/// 「生命周期·构建」：一个工程可含多个具名环境，并指定参与主状态灯的默认环境。
class BuildLifecycle {
  const BuildLifecycle({
    required this.defaultEnvironment,
    required this.environments,
    this.completion = BuildCompletion.onlyDefault,
  });

  static const BuildLifecycle? none = null;

  /// `completion` 缺省（只认默认环境）时参与「构建完毕」判定的环境名。
  final String defaultEnvironment;

  /// 有序环境表，键为环境名。
  final Map<String, BuildEnvironment> environments;

  /// 「构建完毕」的判定策略：任一 / 全部 / 只看默认环境。
  final BuildCompletion completion;

  bool get isEmpty => environments.isEmpty;
  bool get isNotEmpty => environments.isNotEmpty;

  BuildEnvironment? byName(String name) => environments[name.trim()];

  BuildEnvironment? get defaultEnv => environments[defaultEnvironment];

  factory BuildLifecycle.fromJson(Object? raw) {
    final json = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final environments = <String, BuildEnvironment>{};
    final rawEnvs = json['environments'];
    if (rawEnvs is Map) {
      rawEnvs.forEach((key, value) {
        if (key is String && key.trim().isNotEmpty) {
          final name = key.trim();
          environments[name] = BuildEnvironment.fromJson(name, value);
        }
      });
    }
    var defaultEnvironment = json['default'] is String
        ? (json['default'] as String).trim()
        : '';
    if (defaultEnvironment.isEmpty ||
        !environments.containsKey(defaultEnvironment)) {
      defaultEnvironment = environments.keys.isNotEmpty
          ? environments.keys.first
          : '';
    }
    return BuildLifecycle(
      defaultEnvironment: defaultEnvironment,
      environments: environments,
      completion: BuildCompletion.parse(json['completion']),
    );
  }

  Map<String, Object?> toJson() => {
    if (defaultEnvironment.isNotEmpty) 'default': defaultEnvironment,
    if (completion.jsonValue != null) 'completion': completion.jsonValue,
    'environments': {
      for (final entry in environments.entries) entry.key: entry.value.toJson(),
    },
  };
}

/// 远端产物的来源。
///
/// 目前只接 GitHub Actions 运行产出的 artifact；Release 资产后续作为第二个
/// 来源接入，复用同一套「平台 → 产物」状态模型。
enum ArtifactSource {
  githubActions(label: 'GitHub Actions 产物');

  const ArtifactSource({required this.label});

  final String label;

  static ArtifactSource? parse(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value.trim().toLowerCase()) {
      'github-actions' || 'actions' => ArtifactSource.githubActions,
      _ => null,
    };
  }
}

/// 一个预期产物的声明：平台 + GitHub Actions artifact 名。
class ArtifactTarget {
  const ArtifactTarget({required this.platform, required this.artifact});

  /// 展示用平台名，如 windows / macos / linux。
  final String platform;

  /// Actions artifact 的准确名字；不做前缀或模糊匹配。
  final String artifact;

  String get title => platform.trim().isEmpty ? artifact : platform.trim();

  Map<String, Object?> toJson() => {'platform': platform, 'artifact': artifact};
}

/// 「生命周期·产物」声明：按本地 HEAD 去 GitHub 查有没有对应的运行与产物。
///
/// 只读观测配置，不触发构建也不下载。来源、工作流与目标平台都由工程清单声明，
/// LGroup 不猜 workflow / job 的平台含义；本地构建的「构建」维度与此独立。
class ArtifactsLifecycle {
  const ArtifactsLifecycle({
    this.source = ArtifactSource.githubActions,
    this.repo = '',
    this.ref = '',
    this.workflow = '',
    this.targets = const [],
  });

  final ArtifactSource source;

  /// `owner/repo`；空串时取工程 origin。
  final String repo;

  /// 只统计该分支 / tag 上的运行；空串表示不按分支过滤。
  final String ref;

  /// workflow 文件名，如 `build.yml`。
  final String workflow;

  /// 预期产出的平台与 artifact 名；全部存在且未过期才算齐全。
  final List<ArtifactTarget> targets;

  bool get isValid => workflow.trim().isNotEmpty && targets.isNotEmpty;

  /// 清单变化后旧检查结果应失效；列表页用它判断缓存是否还对应同一份声明。
  String get cacheKey => jsonEncode(toJson());

  Map<String, Object?> toJson() => {
    'source': switch (source) {
      ArtifactSource.githubActions => 'github-actions',
    },
    if (repo.trim().isNotEmpty) 'repo': repo,
    if (ref.trim().isNotEmpty) 'ref': ref,
    'workflow': workflow,
    'targets': [for (final target in targets) target.toJson()],
  };

  static ArtifactsLifecycle? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final json = Map<String, dynamic>.from(raw);
    String text(Object? value) => value is String ? value.trim() : '';
    final rawSource = json['source'];
    final ArtifactSource? source;
    if (rawSource == null ||
        (rawSource is String && rawSource.trim().isEmpty)) {
      source = ArtifactSource.githubActions;
    } else {
      source = ArtifactSource.parse(rawSource);
    }
    if (source == null) {
      return null;
    }
    final workflow = text(json['workflow']);
    final rawTargets = json['targets'];
    if (workflow.isEmpty || rawTargets is! List) {
      return null;
    }
    final targets = <ArtifactTarget>[];
    final seenPlatforms = <String>{};
    for (final rawTarget in rawTargets) {
      if (rawTarget is! Map) {
        continue;
      }
      final platform = text(rawTarget['platform']);
      final artifact = text(rawTarget['artifact']);
      if (platform.isEmpty || artifact.isEmpty) {
        continue;
      }
      // 同一平台重复声明只保留第一条，避免齐全度计数虚高。
      if (!seenPlatforms.add(platform.toLowerCase())) {
        continue;
      }
      targets.add(ArtifactTarget(platform: platform, artifact: artifact));
    }
    if (targets.isEmpty) {
      return null;
    }
    return ArtifactsLifecycle(
      source: source,
      repo: text(json['repo']),
      ref: text(json['ref']),
      workflow: workflow,
      targets: List.unmodifiable(targets),
    );
  }
}

/// 远端版本信息的取数方式。
///
/// LGroup 对两者都只做「HTTP GET 一个返回 JSON 的地址」，差别只在语义与
/// 校验，比对逻辑完全一致：`file` 指向静态 `version.json`，`endpoint` 指向
/// 服务端版本接口。
enum RemoteVersionScheme {
  file(label: '静态版本文件'),
  endpoint(label: '服务端接口');

  const RemoteVersionScheme({required this.label});

  final String label;

  static RemoteVersionScheme? parse(Object? value) {
    if (value is! String) {
      return null;
    }
    final normalized = value.trim().toLowerCase();
    for (final scheme in values) {
      if (scheme.name == normalized) {
        return scheme;
      }
    }
    return null;
  }
}

/// 工程在 `capabilities.json` 根节点声明的远端版本来源。
///
/// 与 `capabilities` 平级，是「工程级、可提交、团队共享」的声明式配置，不属于
/// [CapabilityKind] 执行型能力。缺失即代表该工程不参与远端版本对比。
class RemoteVersion {
  const RemoteVersion({
    required this.scheme,
    required this.url,
    this.commitField = 'commit',
    this.headers = const {},
    this.enabled = true,
    this.manualUrl = '',
  });

  final RemoteVersionScheme scheme;

  /// 可直接 GET 的完整地址；LGroup 不猜路径，地址即真源。
  final String url;

  /// 从返回体读取 commit 的键名，默认 `commit`。
  final String commitField;

  /// 额外请求头，仅放非敏感项（如自定义 UA）；token 等敏感信息不得写在这里。
  final Map<String, String> headers;

  /// 是否参与部署验证。显式写 `false` 表示「这个工程目前不部署」，部署维度
  /// 恒为绿；缺省为 true，仅在整段缺失时视为不参与。
  final bool enabled;

  /// 手动部署入口网页（如 GitHub Actions 的 workflow 页面）；为空表示该工程
  /// 不支持手动触发部署，界面不显示入口。LGroup 只负责打开，不代为触发。
  final String manualUrl;

  static RemoteVersion? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final json = Map<String, dynamic>.from(raw);
    final scheme = RemoteVersionScheme.parse(json['scheme']);
    if (scheme == null) {
      return null;
    }
    final url = json['url'] is String ? (json['url'] as String).trim() : '';
    if (validateUrl(url) != null) {
      return null;
    }
    final rawCommitField = json['commitField'];
    final commitField =
        rawCommitField is String && rawCommitField.trim().isNotEmpty
        ? rawCommitField.trim()
        : 'commit';
    final headers = <String, String>{};
    final rawHeaders = json['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((key, value) {
        if (key is String &&
            value is String &&
            key.trim().isNotEmpty &&
            value.trim().isNotEmpty) {
          headers[key.trim()] = value.trim();
        }
      });
    }
    final rawManualUrl = json['manualUrl'] is String
        ? (json['manualUrl'] as String).trim()
        : '';
    // 手动部署入口是可选辅助项：地址非法时只丢弃该字段，不影响版本对比。
    final manualUrl = validateManualUrl(rawManualUrl) == null
        ? rawManualUrl
        : '';
    return RemoteVersion(
      scheme: scheme,
      url: url,
      commitField: commitField,
      headers: headers,
      enabled: json['enabled'] != false,
      manualUrl: manualUrl,
    );
  }

  /// 校验手动部署页面地址；为空视为未配置（合法），否则只接受 http / https。
  static String? validateManualUrl(String url) {
    if (url.isEmpty) {
      return null;
    }
    if (url.length > 2048) {
      return 'deploy.manualUrl 过长';
    }
    if (url.contains(RegExp(r'[\u0000-\u001f\u007f]'))) {
      return 'deploy.manualUrl 含非法字符';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'deploy.manualUrl 必须是绝对地址：$url';
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return 'deploy.manualUrl 仅接受 http / https：$url';
    }
    return null;
  }

  /// url 合法返回 null，否则返回中文原因（供清单与测试使用）。
  ///
  /// 只接受绝对 https，或本机 loopback 的 http，避免误把本地开发地址
  /// （如 `:18841`）当成线上版本。
  static String? validateUrl(String url) {
    if (url.isEmpty) {
      return 'remoteVersion.url 不能为空';
    }
    if (url.length > 2048) {
      return 'remoteVersion.url 过长';
    }
    if (url.contains(RegExp(r'[\u0000-\u001f\u007f]'))) {
      return 'remoteVersion.url 含非法字符';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'remoteVersion.url 必须是绝对地址：$url';
    }
    if (uri.scheme == 'https') {
      return null;
    }
    if (uri.scheme == 'http' && _isLoopback(uri.host)) {
      return null;
    }
    return 'remoteVersion.url 仅接受 https（或本机 http）：$url';
  }

  static bool _isLoopback(String host) =>
      host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

/// 「生命周期·部署」容器。
///
/// v3 起 `lifecycle.deploy` 是一个容器：[verify] 是只读的部署验证（原
/// `RemoteVersion`），[manualUrl] 是手动部署入口网页（属于部署动作而非验证）。
/// 将来触发 / 回滚作为同层新增字段加入，不再改外层结构。
/// [verify] 为 null 表示不参与版本对比，部署维度默认为绿。
class DeploymentLifecycle {
  const DeploymentLifecycle({this.verify, this.manualUrl = '', this.target});

  /// 部署验证来源；为 null 时 UI 不显示版本对比入口。
  final RemoteVersion? verify;

  /// 手动部署入口网页；为空表示不支持手动触发。
  final String manualUrl;

  /// 部署器目标（`lifecycle.deploy.deployer`）。P3 只定形：已声明但未实现，
  /// 执行前必须先用 `isDeployerImplemented` 拦下。凭据已在解析时剥离。
  final DeployTarget? target;

  bool get isConfigured =>
      verify != null || manualUrl.trim().isNotEmpty || target != null;
}

/// 一个工程声明的全部能力与生命周期配置。
///
/// [items] 仍保留构建类能力（v1 原生、v2/v3 由 [build] 合成注入），保证执行编排与
/// UI 在重构期行为不变；[build] 是「生命周期·构建」的结构化视图（多环境）；
/// [deployment] 是「生命周期·部署」容器（含部署验证）；缺省即默认部署成功。
class ProjectCapabilities {
  const ProjectCapabilities(
    this.items, {
    this.remoteVersion,
    this._deployment,
    this.build,
    this.artifacts,
    this.openEnabled = true,
  });

  static const ProjectCapabilities empty = ProjectCapabilities([]);

  final List<ProjectCapability> items;

  /// 生命周期·构建（多环境）；为 null 表示工程未声明构建环境。
  final BuildLifecycle? build;

  /// 生命周期·远端产物声明；为 null 表示工程不展示 GitHub 产物状态。
  final ArtifactsLifecycle? artifacts;

  /// 生命周期·部署容器（v3）；v1/v2 的平铺 deploy 会被包装进来。
  final DeploymentLifecycle? _deployment;

  /// v1/v2 的平铺部署验证来源；v3 仍镜像 `deployment.verify`，供旧调用方过渡。
  final RemoteVersion? remoteVersion;

  /// 部署容器：显式声明的优先，否则把旧的平铺 [remoteVersion] 包装进来。
  DeploymentLifecycle? get deployment =>
      _deployment ??
      (remoteVersion == null
          ? null
          : DeploymentLifecycle(verify: remoteVersion));

  /// 是否提供「打开软件」入口（`lifecycle.open.enabled`）；false 时整块隐藏。
  final bool openEnabled;

  /// 手动部署入口：v3 从 deploy 容器取，v1/v2 回落到 verify 自带字段。
  String get manualUrl => (deployment?.manualUrl.isNotEmpty ?? false)
      ? deployment!.manualUrl
      : (remoteVersion?.manualUrl ?? '');

  bool get isEmpty => items.isEmpty && deployment == null;

  bool get isNotEmpty => items.isNotEmpty || deployment != null;

  /// 部署维度是否启用：有验证来源且未被显式关闭。
  bool get deployEnabled => remoteVersion?.enabled ?? false;

  ProjectCapability? byId(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    for (final item in items) {
      if (item.id == trimmed) {
        return item;
      }
    }
    return null;
  }

  Iterable<ProjectCapability> ofKind(CapabilityKind kind) =>
      items.where((item) => item.kind == kind);

  /// 解析 run / publish 依赖的构建能力；未配置或找不到时返回 null。
  ProjectCapability? buildFor(ProjectCapability capability) {
    final build = byId(capability.buildId);
    if (build != null && build.kind == CapabilityKind.build) {
      return build;
    }
    return null;
  }

  /// 首个发布能力（若有）。发布脚本自带构建与上传，是一键发布链的首选入口。
  ProjectCapability? get publish {
    for (final item in items) {
      if (item.kind == CapabilityKind.publish && item.isValid) {
        return item;
      }
    }
    return null;
  }
}

/// 某个能力上次成功执行时留下的本机状态。
class CapabilityState {
  const CapabilityState({
    this.fingerprint = '',
    this.completedAt,
    this.version = 0,
    this.buildSignature = '',
  });

  /// 上次成功执行时的源码指纹；空串表示从未成功或工程不是 Git 仓库。
  final String fingerprint;

  /// 上次成功执行时间（毫秒时间戳）。
  final int? completedAt;

  /// 写入这条基线的指纹算法版本；与当前版本不一致时基线作废。
  final int version;

  /// 上次成功执行时的构建配置签名；配置变了基线作废。
  final String buildSignature;

  Map<String, Object?> toJson() => {
    'fingerprint': fingerprint,
    'completedAt': completedAt,
    'version': version,
    'buildSignature': buildSignature,
  };

  factory CapabilityState.fromJson(Object? raw) {
    if (raw is! Map) {
      return const CapabilityState();
    }
    final fingerprint = raw['fingerprint'];
    final completedAt = raw['completedAt'];
    final version = raw['version'];
    final buildSignature = raw['buildSignature'];
    return CapabilityState(
      fingerprint: fingerprint is String ? fingerprint : '',
      completedAt: completedAt is int ? completedAt : null,
      version: version is int ? version : 0,
      buildSignature: buildSignature is String ? buildSignature : '',
    );
  }
}
