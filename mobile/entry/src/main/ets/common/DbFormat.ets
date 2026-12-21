import { deviceInfo } from '@kit.BasicServicesKit';
import { DB_DEFAULT_SERVER, DbLeaseLike } from './DbTypes';

export function dbNormalizeServer(raw: string): string {
  let value = raw.trim();
  if (value.length === 0) {
    return DB_DEFAULT_SERVER;
  }
  if (!value.startsWith('http://') && !value.startsWith('https://')) {
    value = 'https://' + value;
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

export function dbNormalizeCode(raw: string): string {
  let out = '';
  for (let i = 0; i < raw.length; i++) {
    const code = raw.charCodeAt(i);
    if (code >= 48 && code <= 57) {
      out = out + raw.charAt(i);
    } else if (code >= 65296 && code <= 65305) {
      out = out + String.fromCharCode(code - 65296 + 48);
    }
  }
  return out;
}

export function dbWsUrl(serverUrl: string, room: string): string {
  let base = serverUrl;
  let scheme = 'wss';
  if (base.startsWith('http://')) {
    scheme = 'ws';
    base = base.substring(7);
  } else if (base.startsWith('https://')) {
    base = base.substring(8);
  }
  return scheme + '://' + base + '/ws?room=' + encodeURIComponent(room);
}

export function dbFormatTime(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const date = new Date(ms);
  const hour = date.getHours();
  const minute = date.getMinutes();
  const hh = hour < 10 ? '0' + hour.toString() : hour.toString();
  const mm = minute < 10 ? '0' + minute.toString() : minute.toString();
  return hh + ':' + mm;
}

export function dbNewId(): string {
  const first = Math.floor(Math.random() * 0xffffffff).toString(16);
  const second = Math.floor(Math.random() * 0xffffffff).toString(16);
  const third = Math.floor(Math.random() * 0xffffffff).toString(16);
  return 'm_' + first + second + third;
}

export function dbDeviceLabel(): string {
  const market = deviceInfo.marketName;
  if (market !== undefined && market.length > 0) {
    return '鸿蒙 · ' + market;
  }
  const product = deviceInfo.productModel;
  if (product !== undefined && product.length > 0) {
    return '鸿蒙 · ' + product;
  }
  return '鸿蒙主终端';
}

export function dbShortName(email: string): string {
  const at = email.indexOf('@');
  if (at > 0) {
    return email.substring(0, at);
  }
  return email.length > 0 ? email : '我';
}

export function dbClip(value: string, max: number): string {
  const text = value.trim();
  return text.length <= max ? text : text.substring(0, max);
}

export function dbControlLabel(lease: DbLeaseLike, selfId: string): string {
  const holderTerminalId = lease.holderTerminalId ?? '';
  const deviceLabel = lease.deviceLabel ?? '';
  if (holderTerminalId.length === 0) {
    return '暂无主终端激活';
  }
  if (selfId.length > 0 && holderTerminalId === selfId) {
    return '本机正在激活';
  }
  const online = lease.holderOnline === true ? '' : '（离线）';
  return '激活主终端在「' + (deviceLabel.length > 0 ? deviceLabel : '另一台主终端') + '」' + online;
}

export function dbExtractJson(raw: string): string {
  let text = raw.trim();
  const fence = text.indexOf('```');
  if (fence >= 0) {
    let body = text.substring(fence + 3);
    const end = body.indexOf('```');
    if (end >= 0) {
      body = body.substring(0, end);
    }
    if (body.startsWith('json')) {
      body = body.substring(4);
    }
    text = body.trim();
  }
  const start = text.indexOf('{');
  const finish = text.lastIndexOf('}');
  if (start >= 0 && finish > start) {
    return text.substring(start, finish + 1);
  }
  return text;
}

export function dbDeviceKindLabel(kind: string): string {
  if (kind === 'primary') {
    return '主终端';
  }
  if (kind === 'satellite') {
    return '分身';
  }
  return '设备';
}

export function dbPrimaryKindLabel(kind: string): string {
  if (kind === 'desktop') {
    return '桌面主终端';
  }
  if (kind === 'mobile') {
    return '移动主终端';
  }
  return '主终端';
}

export function dbFormatSize(bytes: number): string {
  if (bytes >= 1024 * 1024 * 1024) {
    return (bytes / (1024 * 1024 * 1024)).toFixed(1) + ' GB';
  }
  if (bytes >= 1024 * 1024) {
    return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
  }
  if (bytes >= 1024) {
    return (bytes / 1024).toFixed(1) + ' KB';
  }
  return bytes.toString() + ' B';
}

export function dbMimeForName(name: string): string {
  const dot = name.lastIndexOf('.');
  const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
  if (ext === 'png') {
    return 'image/png';
  }
  if (ext === 'jpg' || ext === 'jpeg') {
    return 'image/jpeg';
  }
  if (ext === 'gif') {
    return 'image/gif';
  }
  if (ext === 'webp') {
    return 'image/webp';
  }
  if (ext === 'pdf') {
    return 'application/pdf';
  }
  if (ext === 'txt' || ext === 'log' || ext === 'md') {
    return 'text/plain';
  }
  if (ext === 'json') {
    return 'application/json';
  }
  if (ext === 'zip') {
    return 'application/zip';
  }
  if (ext === 'mp4' || ext === 'm4v') {
    return 'video/mp4';
  }
  if (ext === 'mov') {
    return 'video/quicktime';
  }
  if (ext === 'webm') {
    return 'video/webm';
  }
  if (ext === '3gp') {
    return 'video/3gpp';
  }
  if (ext === 'mkv') {
    return 'video/x-matroska';
  }
  if (ext === 'avi') {
    return 'video/x-msvideo';
  }
  if (ext === 'heic') {
    return 'image/heic';
  }
  if (ext === 'heif') {
    return 'image/heif';
  }
  if (ext === 'bmp') {
    return 'image/bmp';
  }
  if (ext === 'mp3') {
    return 'audio/mpeg';
  }
  return 'application/octet-stream';
}

export function dbFileExtension(name: string): string {
  const dot = name.lastIndexOf('.');
  if (dot < 0 || dot === name.length - 1) {
    return '';
  }
  return name.substring(dot + 1).toLowerCase();
}

function dbMediaMimeMatches(contentType: string, prefix: string): boolean {
  return contentType.length > 0 && contentType.toLowerCase().startsWith(prefix);
}

export function dbIsImageFile(contentType: string, name: string): boolean {
  if (dbMediaMimeMatches(contentType, 'image/')) {
    return true;
  }
  if (contentType.length > 0 && !dbMediaMimeMatches(contentType, 'application/octet-stream')) {
    return false;
  }
  const ext = dbFileExtension(name);
  return ext === 'png' || ext === 'jpg' || ext === 'jpeg' || ext === 'gif' ||
    ext === 'webp' || ext === 'bmp' || ext === 'heif' || ext === 'heic';
}

export function dbIsVideoFile(contentType: string, name: string): boolean {
  if (dbMediaMimeMatches(contentType, 'video/')) {
    return true;
  }
  if (contentType.length > 0 && !dbMediaMimeMatches(contentType, 'application/octet-stream')) {
    return false;
  }
  const ext = dbFileExtension(name);
  return ext === 'mp4' || ext === 'mov' || ext === 'm4v' || ext === 'webm' ||
    ext === 'mkv' || ext === 'avi' || ext === '3gp';
}

export function dbIsMediaFile(contentType: string, name: string): boolean {
  return dbIsImageFile(contentType, name) || dbIsVideoFile(contentType, name);
}

export function dbFileKindLabel(contentType: string, name: string): string {
  if (dbIsImageFile(contentType, name)) {
    return '图片';
  }
  if (dbIsVideoFile(contentType, name)) {
    return '视频';
  }
  return '文件';
}

export function dbFileNameFromUri(uri: string, fallback: string): string {
  const slash = uri.lastIndexOf('/');
  let name = slash >= 0 ? uri.substring(slash + 1) : '';
  const query = name.indexOf('?');
  if (query >= 0) {
    name = name.substring(0, query);
  }
  try {
    name = decodeURIComponent(name);
  } catch (err) {
    // 保留原始串：部分 provider 返回的 URI 不是合法编码。
  }
  return name.length > 0 ? name : fallback;
}
