export interface DbLlmProvider {
  id: string;
  label: string;
  baseUrl: string;
  models: string[];
  custom: boolean;
}

export const DB_CUSTOM_LLM_PROVIDER: DbLlmProvider = {
  id: 'custom',
  label: '自定义 OpenAI 兼容',
  baseUrl: '',
  models: [],
  custom: true
};

export const DB_LLM_PROVIDERS: DbLlmProvider[] = [
  {
    id: 'opencode-go',
    label: 'OpenCode Go',
    baseUrl: 'https://opencode.ai/zen/go/v1',
    models: [
      'kimi-k3.1-pro',
      'kimi-k3',
      'kimi-k2.6',
      'glm-5.3',
      'glm-5.3-flash',
      'qwen3.8-max',
      'qwen3.8-flash',
      'minimax-m3',
      'deepseek-v4-pro',
      'deepseek-v4.1-flash-1214',
      'grok-4.7',
      'claude-haiku-5-5',
      'gpt-6-luna',
      'gemini-4-argon'
    ],
    custom: false
  },
  {
    id: 'antdigital',
    label: '蚂蚁数科 MaaS',
    baseUrl: 'https://maas-api.antdigital.com/v1',
    models: [
      'ling-3.2-flash',
      'ling-3.2-air',
      'ling-3.1-flash',
      'deepseek-v4.1-flash-1214',
      'deepseek-v4-pro',
      'qwen3.8-max',
      'qwen3.8-flash',
      'kimi-k3.1-pro',
      'kimi-k3',
      'minimax-m3',
      'glm-5.4',
      'glm-5.3',
      'step-3.7-flash',
      'mimo-v2.6-pro'
    ],
    custom: false
  },
  {
    id: 'flyrouter',
    label: 'FlyRouter',
    baseUrl: 'https://api.flyrouter.ai/v1',
    models: [],
    custom: false
  },
  {
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    models: ['gpt-4o-mini', 'gpt-4o', 'gpt-4.1-mini', 'gpt-4.1', 'o3-mini'],
    custom: false
  },
  {
    id: 'deepseek',
    label: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    models: ['deepseek-chat', 'deepseek-reasoner'],
    custom: false
  },
  {
    id: 'dashscope',
    label: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    models: ['qwen-plus', 'qwen-max', 'qwen-turbo', 'qwen-long'],
    custom: false
  },
  {
    id: 'moonshot',
    label: 'Kimi',
    baseUrl: 'https://api.moonshot.cn/v1',
    models: ['moonshot-v1-8k', 'moonshot-v1-32k', 'moonshot-v1-128k', 'kimi-k2-0711-preview'],
    custom: false
  },
  {
    id: 'zhipu',
    label: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    models: ['glm-4-plus', 'glm-4-air', 'glm-4-flash'],
    custom: false
  },
  {
    id: 'siliconflow',
    label: '硅基流动',
    baseUrl: 'https://api.siliconflow.cn/v1',
    models: ['deepseek-ai/DeepSeek-V3', 'deepseek-ai/DeepSeek-R1', 'Qwen/Qwen2.5-72B-Instruct'],
    custom: false
  },
  {
    id: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    models: ['openai/gpt-4o-mini', 'anthropic/claude-3.5-sonnet', 'google/gemini-2.0-flash-001'],
    custom: false
  },
  {
    id: 'volcengine',
    label: '火山方舟',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    models: ['doubao-1-5-pro-32k-250115', 'doubao-1-5-lite-32k-250115'],
    custom: false
  },
  DB_CUSTOM_LLM_PROVIDER
];

export function dbLlmProviderById(id: string): DbLlmProvider {
  const key = id.trim();
  for (let i = 0; i < DB_LLM_PROVIDERS.length; i++) {
    if (DB_LLM_PROVIDERS[i].id === key) {
      return DB_LLM_PROVIDERS[i];
    }
  }
  return DB_CUSTOM_LLM_PROVIDER;
}

function dbNormalizeBaseUrl(value: string): string {
  let text = value.trim();
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text.toLowerCase();
}

export function dbLlmProviderByBaseUrl(baseUrl: string): DbLlmProvider {
  const target = dbNormalizeBaseUrl(baseUrl);
  if (target.length === 0) {
    return DB_CUSTOM_LLM_PROVIDER;
  }
  for (let i = 0; i < DB_LLM_PROVIDERS.length; i++) {
    const provider = DB_LLM_PROVIDERS[i];
    if (!provider.custom && dbNormalizeBaseUrl(provider.baseUrl) === target) {
      return provider;
    }
  }
  return DB_CUSTOM_LLM_PROVIDER;
}
