/// 大模型供应商预设：地址与推荐模型随供应商级联。
///
/// 这里的 `kLlmProviders` 是离线/未配对时的内置兜底名单；主终端在线时由
/// `LlmProviderCatalog` 从服务端拉取管理台维护的目录（展示开关 / 顺序 / 定义）。
/// 鸿蒙端仍使用 `mobile/.../common/DbLlmProviders.ets` 的静态名单。
library;

/// 一个可选的模型：`id` 是接口里真正传的模型名，`label` 只用于界面展示。
class LlmProviderModel {
  const LlmProviderModel(this.id, {String? label}) : label = label ?? id;

  final String id;
  final String label;
}

class LlmProvider {
  const LlmProvider({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.models = const <LlmProviderModel>[],
    this.custom = false,
    this.enabled = true,
  });

  final String id;
  final String label;

  /// OpenAI 兼容接口根地址；自定义供应商为空，由用户填写。
  final String baseUrl;

  /// 推荐模型列表；自定义供应商为空。
  final List<LlmProviderModel> models;

  /// `true` 表示「自定义 OpenAI 兼容」，地址与模型都由用户手填。
  final bool custom;

  /// 管理端是否允许在供应商下拉里展示；隐藏的预设仍可解析历史配置。
  final bool enabled;
}

const LlmProvider kCustomLlmProvider = LlmProvider(
  id: 'custom',
  label: '自定义 OpenAI 兼容',
  baseUrl: '',
  custom: true,
);

const List<LlmProvider> kLlmProviders = <LlmProvider>[
  LlmProvider(
    id: 'opencode-go',
    label: 'OpenCode Go',
    baseUrl: 'https://opencode.ai/zen/go/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('kimi-k3.1-pro'),
      LlmProviderModel('kimi-k3'),
      LlmProviderModel('kimi-k2.6'),
      LlmProviderModel('glm-5.3'),
      LlmProviderModel('glm-5.3-flash'),
      LlmProviderModel('qwen3.8-max'),
      LlmProviderModel('qwen3.8-flash'),
      LlmProviderModel('minimax-m3'),
      LlmProviderModel('deepseek-v4-pro'),
      LlmProviderModel('deepseek-v4.1-flash-1214'),
      LlmProviderModel('grok-4.7'),
      LlmProviderModel('claude-haiku-5-5'),
      LlmProviderModel('gpt-6-luna'),
      LlmProviderModel('gemini-4-argon'),
    ],
  ),
  LlmProvider(
    id: 'antdigital',
    label: '蚂蚁数科 MaaS',
    baseUrl: 'https://maas-api.antdigital.com/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('ling-3.2-flash'),
      LlmProviderModel('ling-3.2-air'),
      LlmProviderModel('ling-3.1-flash'),
      LlmProviderModel('deepseek-v4.1-flash-1214'),
      LlmProviderModel('deepseek-v4-pro'),
      LlmProviderModel('qwen3.8-max'),
      LlmProviderModel('qwen3.8-flash'),
      LlmProviderModel('kimi-k3.1-pro'),
      LlmProviderModel('kimi-k3'),
      LlmProviderModel('minimax-m3'),
      LlmProviderModel('glm-5.4'),
      LlmProviderModel('glm-5.3'),
      LlmProviderModel('step-3.7-flash'),
      LlmProviderModel('mimo-v2.6-pro'),
    ],
  ),
  LlmProvider(
    id: 'flyrouter',
    label: 'FlyRouter',
    baseUrl: 'https://api.flyrouter.ai/v1',
    models: <LlmProviderModel>[],
  ),
  LlmProvider(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('gpt-4o-mini'),
      LlmProviderModel('gpt-4o'),
      LlmProviderModel('gpt-4.1-mini'),
      LlmProviderModel('gpt-4.1'),
      LlmProviderModel('o3-mini'),
    ],
  ),
  LlmProvider(
    id: 'deepseek',
    label: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('deepseek-chat'),
      LlmProviderModel('deepseek-reasoner'),
    ],
  ),
  LlmProvider(
    id: 'dashscope',
    label: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('qwen-plus'),
      LlmProviderModel('qwen-max'),
      LlmProviderModel('qwen-turbo'),
      LlmProviderModel('qwen-long'),
    ],
  ),
  LlmProvider(
    id: 'moonshot',
    label: 'Kimi',
    baseUrl: 'https://api.moonshot.cn/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('moonshot-v1-8k'),
      LlmProviderModel('moonshot-v1-32k'),
      LlmProviderModel('moonshot-v1-128k'),
      LlmProviderModel('kimi-k2-0711-preview'),
    ],
  ),
  LlmProvider(
    id: 'zhipu',
    label: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    models: <LlmProviderModel>[
      LlmProviderModel('glm-4-plus'),
      LlmProviderModel('glm-4-air'),
      LlmProviderModel('glm-4-flash'),
    ],
  ),
  LlmProvider(
    id: 'siliconflow',
    label: '硅基流动',
    baseUrl: 'https://api.siliconflow.cn/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('deepseek-ai/DeepSeek-V3'),
      LlmProviderModel('deepseek-ai/DeepSeek-R1'),
      LlmProviderModel('Qwen/Qwen2.5-72B-Instruct'),
    ],
  ),
  LlmProvider(
    id: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    models: <LlmProviderModel>[
      LlmProviderModel('openai/gpt-4o-mini'),
      LlmProviderModel('anthropic/claude-3.5-sonnet'),
      LlmProviderModel('google/gemini-2.0-flash-001'),
    ],
  ),
  LlmProvider(
    id: 'volcengine',
    label: '火山方舟',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    models: <LlmProviderModel>[
      LlmProviderModel('doubao-1-5-pro-32k-250115'),
      LlmProviderModel('doubao-1-5-lite-32k-250115'),
    ],
  ),
  kCustomLlmProvider,
];

LlmProvider? findLlmProviderIn(Iterable<LlmProvider> providers, String id) {
  final key = id.trim();
  if (key.isEmpty) {
    return null;
  }
  for (final provider in providers) {
    if (provider.id == key) {
      return provider;
    }
  }
  return null;
}

LlmProvider? findLlmProvider(String id) => findLlmProviderIn(kLlmProviders, id);

String _normalizeBaseUrl(String value) {
  var text = value.trim();
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text.toLowerCase();
}

/// 按已保存的供应商 id / 地址还原供应商；老配置只有地址时按地址匹配。
LlmProvider resolveLlmProviderIn(
  Iterable<LlmProvider> providers, {
  required String providerId,
  required String baseUrl,
}) {
  final byId = findLlmProviderIn(providers, providerId);
  if (byId != null) {
    return byId;
  }
  final target = _normalizeBaseUrl(baseUrl);
  if (target.isNotEmpty) {
    for (final provider in providers) {
      if (provider.custom) {
        continue;
      }
      if (_normalizeBaseUrl(provider.baseUrl) == target) {
        return provider;
      }
    }
  }
  return kCustomLlmProvider;
}

LlmProvider resolveLlmProvider({
  required String providerId,
  required String baseUrl,
}) {
  return resolveLlmProviderIn(
    kLlmProviders,
    providerId: providerId,
    baseUrl: baseUrl,
  );
}
