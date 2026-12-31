import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { utf8Text } from './HubCrypto';
import { HubStagingError } from './HubBlobStagingCrypto';
import { resolveHubStagingUrl } from './HubBlobPure';

function hubStageRecordText(raw: Record<string, Object>, key: string): string {
  const value = raw[key];
  if (typeof value === 'string') {
    return value.trim();
  }
  return '';
}

function hubStageRecordNumber(raw: Record<string, Object>, key: string): number {
  const value = raw[key];
  if (typeof value === 'number') {
    return value;
  }
  return 0;
}

export class HubBlobStagingTicket {
  ticket: string = '';
  hubId: string = '';
  attachmentId: string = '';
  sha256: string = '';
  size: number = 0;
  cipherSize: number = 0;
  direction: string = '';
  expiresAtMs: number = 0;
  url: string = '';

  static fromRecord(raw: Record<string, Object>): HubBlobStagingTicket {
    const out = new HubBlobStagingTicket();
    out.ticket = hubStageRecordText(raw, 'ticket');
    out.hubId = hubStageRecordText(raw, 'hubId');
    out.attachmentId = hubStageRecordText(raw, 'attachmentId');
    out.sha256 = hubStageRecordText(raw, 'sha256').toLowerCase();
    out.direction = hubStageRecordText(raw, 'direction');
    out.size = hubStageRecordNumber(raw, 'size');
    out.cipherSize = hubStageRecordNumber(raw, 'cipherSize');
    out.expiresAtMs = hubStageRecordNumber(raw, 'expiresAt');
    out.url = hubStageRecordText(raw, 'url');
    if (out.ticket.length === 0 || out.hubId.length === 0 ||
      out.attachmentId.length === 0 || out.sha256.length === 0 ||
      (out.direction !== 'put' && out.direction !== 'get') ||
      out.size < 0 || out.expiresAtMs <= 0) {
      throw new HubStagingError('bad_response', '云端返回的 ticket 字段不完整');
    }
    return out;
  }

  isExpired(nowMs: number): boolean {
    return nowMs >= this.expiresAtMs;
  }
}

export class HubStagingHttpResult {
  status: number = 0;
  bytes: Uint8Array = new Uint8Array(0);
  text: string = '';
  error: string = '';
}

export class HubStagingHttp {
  static async uploadCiphertext(
    stagingEndpoint: string,
    ticket: HubBlobStagingTicket,
    ciphertext: Uint8Array
  ): Promise<void> {
    if (ticket.isExpired(Date.now())) {
      throw new HubStagingError('expired', 'ticket 已过期');
    }
    if (ticket.cipherSize > 0 && ticket.cipherSize !== ciphertext.length) {
      throw new HubStagingError(
        'size_mismatch',
        '待上传密文大小 ' + ciphertext.length.toString() +
          ' 与 ticket 绑定 ' + ticket.cipherSize.toString() + ' 不一致'
      );
    }
    const url = resolveHubStagingUrl(stagingEndpoint, ticket.url, ticket.ticket);
    if (url.length === 0) {
      throw new HubStagingError('invalid_args', '缺少可用的云端暂存地址');
    }
    const headers = HubStagingHttp.bindingHeaders(ticket);
    headers['content-type'] = 'application/octet-stream';
    const result = await HubStagingHttp.send(
      http.RequestMethod.PUT,
      url,
      headers,
      ciphertext,
      false
    );
    HubStagingHttp.ensureOk(result);
  }

  static async downloadCiphertext(
    stagingEndpoint: string,
    ticket: HubBlobStagingTicket
  ): Promise<Uint8Array> {
    if (ticket.isExpired(Date.now())) {
      throw new HubStagingError('expired', 'ticket 已过期');
    }
    const url = resolveHubStagingUrl(stagingEndpoint, ticket.url, ticket.ticket);
    if (url.length === 0) {
      throw new HubStagingError('invalid_args', '缺少可用的云端暂存地址');
    }
    const headers = HubStagingHttp.bindingHeaders(ticket);
    const result = await HubStagingHttp.send(
      http.RequestMethod.GET,
      url,
      headers,
      undefined,
      true
    );
    HubStagingHttp.ensureOk(result);
    if (ticket.cipherSize > 0 && result.bytes.length !== ticket.cipherSize) {
      throw new HubStagingError(
        'size_mismatch',
        '下载密文大小 ' + result.bytes.length.toString() +
          ' 与 ticket 绑定 ' + ticket.cipherSize.toString() + ' 不一致'
      );
    }
    return result.bytes;
  }

  private static bindingHeaders(ticket: HubBlobStagingTicket): Record<string, string> {
    const headers: Record<string, string> = {
      'x-hub-id': ticket.hubId,
      'x-attachment-id': ticket.attachmentId,
      'x-blob-sha256': ticket.sha256,
      'x-blob-size': ticket.size.toString()
    };
    return headers;
  }

  private static async send(
    method: http.RequestMethod,
    url: string,
    headers: Record<string, string>,
    body: Uint8Array | undefined,
    expectBytes: boolean
  ): Promise<HubStagingHttpResult> {
    const result = new HubStagingHttpResult();
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 300000,
        expectDataType: expectBytes
          ? http.HttpDataType.ARRAY_BUFFER
          : http.HttpDataType.STRING
      };
      if (body !== undefined) {
        const buffer = new ArrayBuffer(body.length);
        new Uint8Array(buffer).set(body);
        options.extraData = buffer;
      }
      const response = await client.request(url, options);
      result.status = response.responseCode as number;
      if (response.result instanceof ArrayBuffer) {
        result.bytes = new Uint8Array(response.result as ArrayBuffer);
        result.text = expectBytes ? '' : utf8Text(result.bytes);
      } else if (typeof response.result === 'string') {
        result.text = response.result as string;
      }
    } catch (err) {
      const error = err as BusinessError;
      result.error = error.message;
    } finally {
      client.destroy();
    }
    return result;
  }

  private static ensureOk(result: HubStagingHttpResult): void {
    if (result.error.length > 0) {
      throw new HubStagingError('network_error', result.error);
    }
    if (result.status >= 200 && result.status < 300) {
      return;
    }
    let code = 'http_' + result.status.toString();
    let message = '云端临时投递请求失败（HTTP ' + result.status.toString() + '）';
    if (result.text.length === 0 && result.bytes.length > 0) {
      result.text = utf8Text(result.bytes);
    }
    if (result.text.length > 0) {
      try {
        const decoded = JSON.parse(result.text) as Record<string, Object>;
        const serverCode = hubStageRecordText(decoded, 'code');
        const serverMessage = hubStageRecordText(decoded, 'error');
        if (serverCode.length > 0) {
          code = serverCode;
        }
        if (serverMessage.length > 0) {
          message = serverMessage;
        }
      } catch (err) {
        // 保留默认文案。
      }
    }
    throw new HubStagingError(code, message);
  }
}
