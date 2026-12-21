import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  DbLoginOutcome,
  DbLoginResponse,
  DbOkResponse,
  DbTerminalOutcome,
  DbTerminalResponse
} from '../common/DbTypes';

class DbHttpRaw {
  status: number = 0;
  body: string = '';
  error: string = '';
}

async function dbPostJson(url: string, headers: Record<string, string>, body: string): Promise<DbHttpRaw> {
  const client = http.createHttp();
  const response = new DbHttpRaw();
  try {
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      header: headers,
      extraData: body,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 25000
    };
    const result = await client.request(url, options);
    response.status = result.responseCode as number;
    response.body = result.result as string;
  } catch (err) {
    const error = err as BusinessError;
    response.error = error.message;
  } finally {
    client.destroy();
  }
  return response;
}

function dbParseError(body: string): string {
  try {
    const response = JSON.parse(body) as DbOkResponse;
    return response.error ?? '';
  } catch (err) {
    return '';
  }
}

export class DbHttp {
  static async login(serverUrl: string, email: string, code: string, deviceLabel: string): Promise<DbLoginOutcome> {
    const outcome = new DbLoginOutcome();
    const device: Record<string, string> = {
      'id': 'harmony-' + email,
      'name': deviceLabel,
      'platform': 'harmonyos'
    };
    const body: Record<string, Object> = {
      'email': email,
      'code': code,
      'device': device
    };
    const headers: Record<string, string> = {
      'content-type': 'application/json'
    };
    const raw = await dbPostJson(serverUrl + '/api/auth/login', headers, JSON.stringify(body));
    if (raw.error.length > 0) {
      outcome.error = raw.error;
      return outcome;
    }
    if (raw.status !== 200) {
      const message = dbParseError(raw.body);
      outcome.error = message.length > 0 ? message : ('登录失败（HTTP ' + raw.status.toString() + '）');
      return outcome;
    }
    const response = JSON.parse(raw.body) as DbLoginResponse;
    const access = response.access ?? '';
    if (access.length === 0) {
      outcome.error = '登录返回缺少凭据';
      return outcome;
    }
    outcome.ok = true;
    outcome.access = access;
    outcome.refresh = response.refresh ?? '';
    outcome.email = response.user !== undefined && response.user.email !== undefined
      ? response.user.email : email;
    outcome.role = response.user !== undefined && response.user.role !== undefined
      ? response.user.role : '';
    outcome.accessExpiresAt = response.accessExpiresAt ?? 0;
    outcome.refreshExpiresAt = response.refreshExpiresAt ?? 0;
    return outcome;
  }

  static async provision(
    serverUrl: string,
    access: string,
    deviceId: string,
    deviceName: string
  ): Promise<DbTerminalOutcome> {
    const outcome = new DbTerminalOutcome();
    const body: Record<string, Object> = {
      'deviceId': deviceId,
      'name': deviceName,
      'platform': 'harmonyos',
      'artifact': 'primary',
      'label': deviceName,
      'displayName': deviceName,
      'avatar': ''
    };
    const headers: Record<string, string> = {
      'content-type': 'application/json',
      'authorization': 'Bearer ' + access
    };
    const raw = await dbPostJson(serverUrl + '/api/me/terminals', headers, JSON.stringify(body));
    if (raw.error.length > 0) {
      outcome.error = raw.error;
      return outcome;
    }
    if (raw.status === 401) {
      outcome.authFailed = true;
      outcome.error = '登录已失效，请重新登录';
      return outcome;
    }
    if (raw.status !== 200 && raw.status !== 201) {
      const message = dbParseError(raw.body);
      if (raw.status === 409) {
        outcome.error = message.length > 0
          ? message
          : '每个账号最多两台主终端，请先在设备列表撤销一台';
      } else {
        outcome.error = message.length > 0
          ? message
          : ('领取终端失败（HTTP ' + raw.status.toString() + '）');
      }
      return outcome;
    }
    const response = JSON.parse(raw.body) as DbTerminalResponse;
    const terminalId = response.terminalId ?? '';
    const token = response.token ?? '';
    if (terminalId.length === 0 || token.length === 0) {
      outcome.error = '领取终端返回的格式无法识别';
      return outcome;
    }
    outcome.ok = true;
    outcome.terminalId = terminalId;
    outcome.token = token;
    outcome.room = response.room !== undefined && response.room.length > 0 ? response.room : 'lobby';
    outcome.slotId = response.slotId ?? '';
    outcome.rotated = response.rotated === true;
    return outcome;
  }
}
