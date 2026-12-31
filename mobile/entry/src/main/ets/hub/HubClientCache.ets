import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { bytesToHex, sha256, utf8Bytes, utf8Text } from './HubCrypto';
import {
  HUB_CLIENT_CACHE_MAX_BYTES,
  HUB_CLIENT_CACHE_TTL_MS,
  HubClientCacheSnapshot,
  hubCacheDecode,
  hubCacheIsExpired,
  hubCacheSerialize
} from './HubClientCachePure';

const HUB_CACHE_TAG: string = 'HubClientCache';
const HUB_CACHE_ROOT_NAME: string = 'hub_client_cache';
const HUB_CACHE_SNAPSHOT_NAME: string = 'snapshot.json';
const HUB_CACHE_ACTIVE_NAME: string = 'active.json';

interface HubActivePointer {
  hubId?: string;
  updatedAt?: number;
}

/**
 * Hub 离线只读缓存的本地文件存储：`<filesDir>/hub_client_cache/`。
 *
 * - 按 hubId 的 SHA-256 命名空间隔离（`hubs/<hash24>/snapshot.json`）；
 * - `active.json` 记录最近活跃 Hub，损坏/缺失时扫描最新有效快照恢复；
 * - 写入前按数量/字节上限裁剪（见 HubClientCachePure），临时文件 + rename 原子替换；
 * - 快照带 schema 版本与 updatedAt，超过 TTL 视为过期并清理；
 * - 任何读写/解析异常只记日志并返回 null/空，不向上抛出打断客户端。
 */
export class HubClientCacheStore {
  private root: string = '';
  private maxBytes: number;
  private ttlMs: number;
  private tempCounter: number = 0;

  constructor(
    baseDir: string,
    maxBytes: number = HUB_CLIENT_CACHE_MAX_BYTES,
    ttlMs: number = HUB_CLIENT_CACHE_TTL_MS
  ) {
    const base = baseDir.trim();
    if (base.length > 0) {
      let trimmed = base;
      while (trimmed.endsWith('/') || trimmed.endsWith('\\')) {
        trimmed = trimmed.substring(0, trimmed.length - 1);
      }
      this.root = trimmed.length > 0 ? trimmed + '/' + HUB_CACHE_ROOT_NAME : '';
    }
    this.maxBytes = maxBytes;
    this.ttlMs = ttlMs;
  }

  isAvailable(): boolean {
    return this.root.length > 0;
  }

  private hubsDir(): string {
    return this.root + '/hubs';
  }

  private activeFile(): string {
    return this.root + '/' + HUB_CACHE_ACTIVE_NAME;
  }

  private namespaceDir(hubId: string): string {
    const key = bytesToHex(sha256(utf8Bytes(hubId.trim()))).substring(0, 24);
    return this.hubsDir() + '/' + key;
  }

  private snapshotFile(hubId: string): string {
    return this.namespaceDir(hubId) + '/' + HUB_CACHE_SNAPSHOT_NAME;
  }

  loadActive(): HubClientCacheSnapshot | null {
    if (this.root.length === 0) {
      return null;
    }
    try {
      const activeHubId = this.readActiveHubId();
      if (activeHubId.length > 0) {
        const snapshot = this.loadHub(activeHubId);
        if (snapshot !== null) {
          return snapshot;
        }
      }
      return this.loadNewestValidSnapshot();
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '读取离线缓存失败：%{public}s', '' + err);
      return null;
    }
  }

  loadHub(hubId: string): HubClientCacheSnapshot | null {
    const id = hubId.trim();
    if (this.root.length === 0 || id.length === 0) {
      return null;
    }
    const file = this.snapshotFile(id);
    try {
      if (!this.pathExists(file)) {
        return null;
      }
      const text = this.readTextFile(file);
      const snapshot = hubCacheDecode(text, id);
      if (snapshot === null) {
        hilog.warn(0x0000, HUB_CACHE_TAG, '缓存快照损坏或版本不匹配，已忽略并清理');
        this.unlinkQuietly(file);
        return null;
      }
      if (hubCacheIsExpired(snapshot.updatedAt, Date.now(), this.ttlMs)) {
        hilog.info(0x0000, HUB_CACHE_TAG, '离线缓存已过期，清理：%{public}s', id);
        this.unlinkQuietly(file);
        return null;
      }
      return snapshot;
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '读取缓存快照失败：%{public}s', '' + err);
      return null;
    }
  }

  save(snapshot: HubClientCacheSnapshot): void {
    const id = snapshot.hubId.trim();
    if (this.root.length === 0 || id.length === 0) {
      return;
    }
    try {
      const text = hubCacheSerialize(snapshot, this.maxBytes);
      const dir = this.namespaceDir(id);
      this.ensureDir(dir);
      this.writeTextAtomically(this.snapshotFile(id), text);
      const active: HubActivePointer = {
        'hubId': id,
        'updatedAt': snapshot.updatedAt
      };
      this.ensureDir(this.root);
      this.writeTextAtomically(this.activeFile(), JSON.stringify(active));
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '写入离线缓存失败：%{public}s', '' + err);
    }
  }

  clearHub(hubId: string): void {
    const id = hubId.trim();
    if (this.root.length === 0 || id.length === 0) {
      return;
    }
    try {
      this.deleteFlatDir(this.namespaceDir(id));
      const active = this.readActiveHubId();
      if (active === id) {
        this.unlinkQuietly(this.activeFile());
      }
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '清理单个 Hub 缓存失败：%{public}s', '' + err);
    }
  }

  clearAll(): void {
    if (this.root.length === 0) {
      return;
    }
    try {
      this.unlinkQuietly(this.activeFile());
      const hubs = this.hubsDir();
      if (!this.pathExists(hubs)) {
        return;
      }
      const names = this.listDir(hubs);
      for (let i = 0; i < names.length; i++) {
        const dir = hubs + '/' + names[i];
        if (this.isDirectory(dir)) {
          this.deleteFlatDir(dir);
        } else {
          this.unlinkQuietly(dir);
        }
      }
      this.removeDirQuietly(hubs);
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '清理全部离线缓存失败：%{public}s', '' + err);
    }
  }

  cleanupExpired(): void {
    if (this.root.length === 0) {
      return;
    }
    try {
      const hubs = this.hubsDir();
      if (!this.pathExists(hubs)) {
        return;
      }
      const names = this.listDir(hubs);
      for (let i = 0; i < names.length; i++) {
        const dir = hubs + '/' + names[i];
        const file = dir + '/' + HUB_CACHE_SNAPSHOT_NAME;
        if (!this.pathExists(file)) {
          this.deleteFlatDir(dir);
          continue;
        }
        try {
          const snapshot = hubCacheDecode(this.readTextFile(file), '');
          if (snapshot === null) {
            continue;
          }
          if (hubCacheIsExpired(snapshot.updatedAt, Date.now(), this.ttlMs)) {
            this.deleteFlatDir(dir);
            if (this.readActiveHubId() === snapshot.hubId) {
              this.unlinkQuietly(this.activeFile());
            }
          }
        } catch (err) {
          // 单个损坏命名空间不影响其它清理。
        }
      }
    } catch (err) {
      hilog.warn(0x0000, HUB_CACHE_TAG, '清理过期离线缓存失败：%{public}s', '' + err);
    }
  }

  private loadNewestValidSnapshot(): HubClientCacheSnapshot | null {
    const hubs = this.hubsDir();
    if (!this.pathExists(hubs)) {
      return null;
    }
    const names = this.listDir(hubs);
    let newest: HubClientCacheSnapshot | null = null;
    for (let i = 0; i < names.length; i++) {
      const file = hubs + '/' + names[i] + '/' + HUB_CACHE_SNAPSHOT_NAME;
      if (!this.pathExists(file)) {
        continue;
      }
      try {
        const snapshot = hubCacheDecode(this.readTextFile(file), '');
        if (snapshot === null) {
          continue;
        }
        if (hubCacheIsExpired(snapshot.updatedAt, Date.now(), this.ttlMs)) {
          continue;
        }
        if (newest === null || snapshot.updatedAt > newest.updatedAt) {
          newest = snapshot;
        }
      } catch (err) {
        // 跳过损坏命名空间。
      }
    }
    return newest;
  }

  private readActiveHubId(): string {
    try {
      const file = this.activeFile();
      if (!this.pathExists(file)) {
        return '';
      }
      const text = this.readTextFile(file);
      const pointer = JSON.parse(text) as HubActivePointer;
      if (pointer === null || typeof pointer !== 'object') {
        return '';
      }
      const hubId = typeof pointer.hubId === 'string' ? pointer.hubId.trim() : '';
      return hubId;
    } catch (err) {
      return '';
    }
  }

  private pathExists(path: string): boolean {
    try {
      fileIo.accessSync(path);
      return true;
    } catch (err) {
      return false;
    }
  }

  private isDirectory(path: string): boolean {
    try {
      return fileIo.statSync(path).isDirectory();
    } catch (err) {
      return false;
    }
  }

  private ensureDir(path: string): void {
    if (path.length === 0 || this.pathExists(path)) {
      return;
    }
    fileIo.mkdirSync(path, true);
  }

  private listDir(path: string): string[] {
    try {
      return fileIo.listFileSync(path);
    } catch (err) {
      return [];
    }
  }

  private readTextFile(path: string): string {
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size = fileIo.statSync(file.fd).size;
      if (size <= 0) {
        return '';
      }
      const out = new Uint8Array(size);
      let total = 0;
      while (total < size) {
        const toRead = Math.min(64 * 1024, size - total);
        const buffer = new ArrayBuffer(toRead);
        const read = fileIo.readSync(file.fd, buffer, { length: toRead });
        if (read <= 0) {
          break;
        }
        out.set(new Uint8Array(buffer, 0, read), total);
        total += read;
      }
      return utf8Text(total === size ? out : out.slice(0, total));
    } finally {
      fileIo.closeSync(file);
    }
  }

  private writeTextAtomically(path: string, content: string): void {
    this.tempCounter += 1;
    const temp = path + '.' + Date.now().toString() + '-' + this.tempCounter.toString() + '.tmp';
    try {
      this.writeTextFile(temp, content);
      try {
        fileIo.renameSync(temp, path);
        return;
      } catch (firstErr) {
        // 目标已存在且平台不允许覆盖时，删除后重试 rename。
      }
      try {
        if (this.pathExists(path)) {
          fileIo.unlinkSync(path);
        }
      } catch (err) {
        // 交给下面兜底。
      }
      try {
        fileIo.renameSync(temp, path);
        return;
      } catch (secondErr) {
        // rename 不可用时退化为直接覆盖写。
      }
      this.writeTextFile(path, content);
      this.unlinkQuietly(temp);
    } catch (err) {
      this.unlinkQuietly(temp);
      throw new Error('写入离线缓存失败：' + err);
    }
  }

  private writeTextFile(path: string, content: string): void {
    const bytes = utf8Bytes(content);
    const file = fileIo.openSync(
      path,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
    );
    try {
      if (bytes.length > 0) {
        const buffer = new ArrayBuffer(bytes.length);
        new Uint8Array(buffer).set(bytes);
        fileIo.writeSync(file.fd, buffer);
      }
    } finally {
      fileIo.closeSync(file);
    }
  }

  private unlinkQuietly(path: string): void {
    try {
      if (this.pathExists(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (err) {
      // 清理失败不影响读写路径。
    }
  }

  private removeDirQuietly(path: string): void {
    try {
      if (this.pathExists(path)) {
        fileIo.rmdirSync(path);
      }
    } catch (err) {
      // 清理失败不影响读写路径。
    }
  }

  private deleteFlatDir(path: string): void {
    if (!this.pathExists(path)) {
      return;
    }
    const names = this.listDir(path);
    for (let i = 0; i < names.length; i++) {
      const entry = path + '/' + names[i];
      if (this.isDirectory(entry)) {
        this.deleteFlatDir(entry);
      } else {
        this.unlinkQuietly(entry);
      }
    }
    this.removeDirQuietly(path);
  }
}
