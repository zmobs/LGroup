class LlmConfig {
  const LlmConfig({
    this.providerId = '',
    this.baseUrl = '',
    this.apiKey = '',
    this.model = '',
    this.keyLocked = false,
  });

  /// 预设供应商 id（见 `llm_provider.dart`）；空串表示老配置或自定义。
  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String model;

  /// `true` 表示配置文件里的 Key 由保险箱主密码加密，当前保险箱未解锁。
  ///
  /// 此时 [apiKey] 为空、[isConfigured] 为 false，调用方应提示用户解锁保险箱，
  /// 而不是把它当成「尚未配置」。
  final bool keyLocked;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty && model.trim().isNotEmpty && !keyLocked;

  factory LlmConfig.fromJson(Map<dynamic, dynamic> json) {
    return LlmConfig(
      providerId: '${json['providerId'] ?? ''}'.trim(),
      baseUrl: '${json['baseUrl'] ?? ''}'.trim(),
      apiKey: '${json['apiKey'] ?? ''}'.trim(),
      model: '${json['model'] ?? ''}'.trim(),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'providerId': providerId.trim(),
      'baseUrl': baseUrl.trim(),
      'apiKey': apiKey.trim(),
      'model': model.trim(),
    };
  }
}
