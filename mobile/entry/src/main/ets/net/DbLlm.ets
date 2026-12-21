import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  DbChatChoice,
  DbChatResponse,
  DbErrorFrame,
  DbLlmConfig,
  DbLlmResult,
  DbTextPart
} from '../common/DbTypes';

function dbLlmEndpoint(baseUrl: string): string {
  let value = baseUrl.trim();
  if (!value.startsWith('http://') && !value.startsWith('https://')) {
    value = 'https://' + value;
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  if (!value.endsWith('/chat/completions')) {
    value = value + '/chat/completions';
  }
  return value;
}

function dbLlmContent(choice: DbChatChoice): string {
  const message = choice.message;
  if (message === undefined) {
    return '';
  }
  const content = message.content;
  if (typeof content === 'string') {
    return content;
  }
  if (Array.isArray(content)) {
    let out = '';
    for (let i = 0; i < content.length; i++) {
      const part = content[i] as DbTextPart;
      const text = part.text ?? '';
      out = out + text;
    }
    return out;
  }
  return '';
}

export class DbLlm {
  static async parse(config: DbLlmConfig, systemPrompt: string, userPrompt: string): Promise<DbLlmResult> {
    const result = new DbLlmResult();
    if (!config.isConfigured()) {
      result.error = '尚未配置大模型地址或模型名称';
      return result;
    }
    const client = http.createHttp();
    try {
      const messages: Record<string, string>[] = [
        {
          'role': 'system',
          'content': systemPrompt
        },
        {
          'role': 'user',
          'content': userPrompt
        }
      ];
      const body: Record<string, Object> = {
        'model': config.model.trim(),
        'messages': messages,
        'temperature': 0.1,
        'max_tokens': 900,
        'stream': false
      };
      const headers: Record<string, string> = {
        'content-type': 'application/json',
        'accept': 'application/json'
      };
      if (config.apiKey.trim().length > 0) {
        headers['authorization'] = 'Bearer ' + config.apiKey.trim();
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 60000
      };
      const response = await client.request(dbLlmEndpoint(config.baseUrl), options);
      const status = response.responseCode as number;
      const rawBody = response.result as string;
      if (status < 200 || status >= 300) {
        result.error = '大模型接口返回 ' + status.toString() + dbLlmDetail(rawBody);
        return result;
      }
      const parsed = JSON.parse(rawBody) as DbChatResponse;
      const choices = parsed.choices ?? [];
      if (choices.length === 0) {
        result.error = '大模型没有返回有效内容';
        return result;
      }
      const text = dbLlmContent(choices[0]).trim();
      if (text.length === 0) {
        result.error = '大模型没有返回有效内容';
        return result;
      }
      result.ok = true;
      result.text = text;
      return result;
    } catch (err) {
      const error = err as BusinessError;
      result.error = '请求大模型失败：' + error.message;
      return result;
    } finally {
      client.destroy();
    }
  }
}

function dbLlmDetail(body: string): string {
  try {
    const parsed = JSON.parse(body) as DbChatResponse;
    const error = parsed.error;
    if (error !== undefined) {
      return '：' + (error.message ?? '');
    }
  } catch (err) {
    return '';
  }
  return '';
}
