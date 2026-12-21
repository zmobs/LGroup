import 'llm_config.dart';

/// 智能代理的「代理源」：一份可复用的大模型接入配置（地址 + 模型 + Key）。
///
/// 槽位（聊天理解 / 命令审核）各自绑定一个源；同一份源可以被多个槽位共用，
/// 也可以随建随删。Key 与内置 agent 一样由保险箱加密（`vault:v1:` + 每源独立
/// `keySalt`），锁箱时只能看状态，修改前要先解锁。存储在 `llm.sources.<id>`，
/// 槽位绑定存 `llm.slots.<agentKey>`，两处都以 [id] 为准。
class LlmSource {
  const LlmSource({
    required this.id,
    this.name = '',
    this.providerId = '',
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
    this.keySalt = '',
    this.keyLocked = false,
  });

  /// 稳定标识（uuid）；槽位绑定与存储都以它为键，改名不影响绑定。
  final String id;

  /// 界面名；空时由界面按序号展示「源 N」。
  final String name;

  /// 预设供应商 id（见 `llm_provider.dart`）；空串表示自定义。
  final String providerId;
  final String baseUrl;

  /// 解密后的 Key；[keyLocked] 为 true 时为空串（密文留在配置里）。
  final String apiKey;

  /// Key 密文对应的 salt；与密文一起存取，迁移/改名都不动它。
  final String keySalt;
  final String model;

  /// `true` 表示存储里的 Key 是保险箱密文且当前未解锁。
  final bool keyLocked;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && !keyLocked;

  bool get hasKey => apiKey.trim().isNotEmpty;

  /// 解析成请求层用的配置（与内置 agent 同形，消费方无感）。
  LlmConfig toLlmConfig() {
    return LlmConfig(
      providerId: providerId,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      keyLocked: keyLocked,
    );
  }

  factory LlmSource.fromJson(String id, Map<dynamic, dynamic> json) {
    return LlmSource(
      id: id,
      name: '${json['name'] ?? ''}'.trim(),
      providerId: '${json['providerId'] ?? ''}'.trim(),
      baseUrl: '${json['baseUrl'] ?? ''}'.trim(),
      apiKey: '${json['apiKey'] ?? ''}'.trim(),
      model: '${json['model'] ?? ''}'.trim(),
      keySalt: '${json['keySalt'] ?? ''}'.trim(),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'name': name.trim(),
      'providerId': providerId.trim(),
      'baseUrl': baseUrl.trim(),
      'apiKey': apiKey.trim(),
      'keySalt': keySalt.trim(),
      'model': model.trim(),
    };
  }
}
