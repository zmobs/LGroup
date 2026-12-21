import 'capability_types.dart';

/// 可序列化的能力元数据：走网络、写文档、给 LLM 的都是它。
///
/// 运行期执行器在 `CapabilityDescriptor` 里，与这个纯数据对象分开。
class CapabilitySpec {
  CapabilitySpec({
    required this.id,
    required this.namespace,
    required this.trust,
    required this.title,
    required this.summary,
    required this.description,
    required this.parameters,
    this.resultSchema,
    this.examples = const <CapabilityExample>[],
    this.errors = const <String>[],
    this.platforms = const <String>{},
    this.hostRoles = const <CapabilityHostRole>{},
    this.permissions = const <String>{},
    this.risk = CapabilityRisk.standard,
    this.write = false,
    this.requiresDesktopSession = false,
    this.stateful = false,
    this.exposures = const <CapabilityExposure>{CapabilityExposure.cli},
    this.approval = ApprovalPolicy.none,
    this.scriptPath = const <String>[],
    this.version = '1.0.0',
    this.aliases = const <String>[],
    String? toolName,
  }) : toolName = toolName ?? id.replaceAll('.', '_');

  /// canonical id，例如 `os.power.shutdown`。
  final String id;
  final CapabilityNamespace namespace;
  final CapabilityTrust trust;
  final String title;

  /// 一句话说明，最多 160 字，给列表 / LLM。
  final String summary;

  /// 完整说明，最多 1200 字，给人看。
  final String description;

  /// JSON Schema。
  final Map<String, dynamic> parameters;
  final Map<String, dynamic>? resultSchema;
  final List<CapabilityExample> examples;

  /// 可能返回的错误码；至少一个。
  final List<String> errors;

  /// 平台兼容性第二维：支持的具体终端平台（windows / macos / linux ...）。空集 = 全部平台。
  final Set<String> platforms;

  /// 平台兼容性第一维：适用的终端角色（主终端 / 分身）。空集 = 两端通用。
  final Set<CapabilityHostRole> hostRoles;

  /// 展示分类，从命名空间派生，不进序列化契约。
  CapabilityTier get tier => CapabilityTier.of(namespace);

  final Set<String> permissions;
  final CapabilityRisk risk;
  final bool write;
  final bool requiresDesktopSession;
  final bool stateful;
  final Set<CapabilityExposure> exposures;
  final ApprovalPolicy approval;

  /// 脚本侧路径（例如 `['os','info']` → `app.os.info`）。
  ///
  /// 只有声明了非空路径且 exposures 含 script 的能力才会出现在 prelude 里。
  final List<String> scriptPath;
  final String version;

  /// 兼容旧调用方的别名（例如 `system.power`）。
  final List<String> aliases;

  /// 函数调用名，全局唯一。
  final String toolName;

  static final RegExp _idPattern = RegExp(
    r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$',
  );

  /// 是否暴露给运行时脚本。
  ///
  /// 脚本面只看这一个开关：prelude 与 LLM/MCP 文档都按它判断，
  /// 不再依赖旧的 `scriptable` 布尔。
  bool get isScriptable => exposures.contains(CapabilityExposure.script);

  /// 结构校验；返回空列表表示通过。
  ///
  /// 文档质量要求（示例、参数校验）由 [validateForDocs] 追加检查，
  /// 避免 P0 适配器因为还没有示例而无法注册。
  List<String> validate() {
    final issues = <String>[];
    if (!_idPattern.hasMatch(id)) {
      issues.add('id 必须是点分小写标识符：$id');
    }
    final prefix = id.contains('.') ? id.substring(0, id.indexOf('.')) : '';
    if (prefix != namespace.wire) {
      issues.add('id 前缀（$prefix）与命名空间（${namespace.wire}）不一致');
    }
    if (title.trim().isEmpty) {
      issues.add('title 不能为空');
    }
    if (summary.trim().isEmpty) {
      issues.add('summary 不能为空');
    } else if (summary.length > 160) {
      issues.add('summary 超过 160 字（${summary.length}）');
    }
    if (description.trim().isEmpty) {
      issues.add('description 不能为空');
    } else if (description.length > 1200) {
      issues.add('description 超过 1200 字（${description.length}）');
    }
    if (errors.isEmpty) {
      issues.add('errors 至少声明一个错误码');
    }
    if (exposures.isEmpty) {
      issues.add('exposures 不能为空');
    }
    if (write && approval == ApprovalPolicy.none) {
      issues.add('写操作必须声明审批方式');
    }
    if (toolName.trim().isEmpty) {
      issues.add('toolName 不能为空');
    }
    return issues;
  }

  /// 文档质量门禁：在 [validate] 基础上要求示例齐全。
  List<String> validateForDocs() {
    final issues = validate();
    final hasParameters = _hasParameters();
    if (hasParameters && examples.isEmpty) {
      issues.add('有参数的能力至少需要一个示例');
    }
    if (examples.isNotEmpty &&
        !examples.any((item) => item.cli != null || item.script != null)) {
      issues.add('至少一个示例需要 CLI 或 script 调用方式');
    }
    return issues;
  }

  bool _hasParameters() {
    final properties = parameters['properties'];
    if (properties is Map && properties.isNotEmpty) {
      return true;
    }
    final required = parameters['required'];
    return required is List && required.isNotEmpty;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'namespace': namespace.wire,
    'trust': trust.wire,
    'title': title,
    'summary': summary,
    'description': description,
    'parameters': parameters,
    if (resultSchema != null) 'resultSchema': resultSchema,
    'examples': <Map<String, dynamic>>[
      for (final example in examples) example.toJson(),
    ],
    'errors': errors,
    'platforms': platforms.toList(),
    if (hostRoles.isNotEmpty)
      'hostRoles': <String>[for (final role in hostRoles) role.wire],
    'permissions': permissions.toList(),
    'risk': risk.wire,
    'write': write,
    'requiresDesktopSession': requiresDesktopSession,
    'stateful': stateful,
    'exposures': <String>[for (final exposure in exposures) exposure.wire],
    'approval': approval.wire,
    if (scriptPath.isNotEmpty) 'scriptPath': scriptPath,
    'version': version,
    'aliases': aliases,
    'toolName': toolName,
  };

  /// 从 `capabilities.catalog` / 文档 JSON 还原（Flutter 导出、控制面消费共用）。
  ///
  /// 契约不完整的字段回退到默认值，保证旧 daemon 的输出也能渲染出来。
  factory CapabilitySpec.fromJson(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}';
    final namespace =
        CapabilityNamespace.tryParse('${json['namespace'] ?? ''}') ??
        CapabilityNamespace.fromId(id) ??
        CapabilityNamespace.builtin;
    final rawExamples = json['examples'];
    final rawPlatforms = json['platforms'];
    final rawHostRoles = json['hostRoles'];
    final rawPermissions = json['permissions'];
    final rawErrors = json['errors'];
    final rawExposures = json['exposures'];
    final rawScriptPath = json['scriptPath'];
    final rawAliases = json['aliases'];
    final rawParameters = json['parameters'];
    final rawResultSchema = json['resultSchema'];
    Set<CapabilityExposure> exposures = <CapabilityExposure>{
      for (final raw in rawExposures is List ? rawExposures : const <Object?>[])
        if (CapabilityExposure.tryParse('$raw') != null)
          CapabilityExposure.tryParse('$raw')!,
    };
    if (exposures.isEmpty) {
      exposures = <CapabilityExposure>{CapabilityExposure.cli};
    }
    return CapabilitySpec(
      id: id,
      namespace: namespace,
      trust:
          CapabilityTrust.tryParse('${json['trust'] ?? ''}') ??
          CapabilityTrust.firstParty,
      title: '${json['title'] ?? id}',
      summary: '${json['summary'] ?? ''}',
      description: '${json['description'] ?? ''}',
      parameters: rawParameters is Map
          ? <String, dynamic>{
              for (final entry in rawParameters.entries)
                '${entry.key}': entry.value,
            }
          : const <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{},
            },
      resultSchema: rawResultSchema is Map
          ? <String, dynamic>{
              for (final entry in rawResultSchema.entries)
                '${entry.key}': entry.value,
            }
          : null,
      examples: <CapabilityExample>[
        for (final raw in rawExamples is List ? rawExamples : const <Object?>[])
          if (raw is Map)
            CapabilityExample.fromJson(<String, dynamic>{
              for (final entry in raw.entries) '${entry.key}': entry.value,
            }),
      ],
      errors: <String>[
        for (final raw in rawErrors is List ? rawErrors : const <Object?>[])
          '$raw',
      ],
      platforms: <String>{
        for (final raw
            in rawPlatforms is List ? rawPlatforms : const <Object?>[])
          '$raw',
      },
      hostRoles: <CapabilityHostRole>{
        for (final raw
            in rawHostRoles is List ? rawHostRoles : const <Object?>[])
          if (CapabilityHostRole.tryParse('$raw') != null)
            CapabilityHostRole.tryParse('$raw')!,
      },
      permissions: <String>{
        for (final raw
            in rawPermissions is List ? rawPermissions : const <Object?>[])
          '$raw',
      },
      risk:
          CapabilityRisk.tryParse('${json['risk'] ?? ''}') ??
          CapabilityRisk.standard,
      write: json['write'] == true,
      requiresDesktopSession: json['requiresDesktopSession'] == true,
      stateful: json['stateful'] == true,
      exposures: exposures,
      approval:
          ApprovalPolicy.tryParse('${json['approval'] ?? ''}') ??
          ApprovalPolicy.none,
      scriptPath: <String>[
        for (final raw
            in rawScriptPath is List ? rawScriptPath : const <Object?>[])
          '$raw',
      ],
      version: '${json['version'] ?? '1.0.0'}',
      aliases: <String>[
        for (final raw in rawAliases is List ? rawAliases : const <Object?>[])
          '$raw',
      ],
      toolName: json['toolName'] is String && '${json['toolName']}'.isNotEmpty
          ? '${json['toolName']}'
          : null,
    );
  }
}
