import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { dbFileNameFromUri, dbMimeForName } from '../common/DbFormat';
import {
  HubFrame
} from './HubTypes';
import {
  base64Decode,
  base64Encode,
  randomHex,
  Sha256Stream
} from './HubCrypto';
import {
  HubBlobStagingCrypto,
  HubStagingError
} from './HubBlobStagingCrypto';
import {
  HubBlobStagingTicket,
  HubStagingHttp
} from './HubStagingClient';
import {
  HubCacheEntry,
  hubCacheEvictionPlan,
  hubCacheTouch
} from './HubCachePure';
import {
  HUB_ATTACHMENT_CACHE_MAX_BYTES,
  HUB_ATTACHMENT_CACHE_MAX_ENTRIES,
  HUB_ATTACHMENT_MAX_BYTES,
  HUB_BLOB_CHUNK_SIZE,
  HUB_BLOB_ERROR_BLOB_TOO_LARGE,
  HUB_FRAME_BLOB_ABORT,
  HUB_FRAME_BLOB_GET_ACK,
  HUB_FRAME_BLOB_GET_CHUNK,
  HUB_FRAME_BLOB_PUT_ACK,
  HUB_FRAME_BLOB_STAGE_ACK,
  HUB_FRAME_BLOB_STAGE_OFFER,
  HUB_BLOB_STAGING_MAX_BYTES,
  HUB_BLOB_STAGING_THRESHOLD_BYTES,
  HUB_STAGE_DIRECTION_DOWNLOAD,
  HUB_STAGE_DIRECTION_UPLOAD,
  HUB_STAGE_STATE_DISABLED,
  HUB_STAGE_STATE_FAILED,
  HUB_STAGE_STATE_OFFERED,
  HUB_STAGE_STATE_RECEIVED,
  HUB_STAGE_STATE_SKIPPED,
  HUB_STAGE_STATE_STORED,
  HUB_STAGE_STATE_TOO_LARGE,
  HUB_STAGE_STATE_UPLOADED,
  blobErrorText,
  buildBlobAbortFrame,
  buildBlobGetAckFrame,
  buildBlobGetBeginFrame,
  buildBlobPutBeginFrame,
  buildBlobPutChunkFrame,
  buildBlobPutEndFrame,
  buildBlobStageAckFrame,
  buildBlobStageRequestFrame,
  hubAttachmentUrl,
  hubBlobStageStateForError,
  isSha256Hex,
  isValidBlobChunkSize,
  resolveHubStagingUrl,
  safeAttachmentFileName
} from './HubBlobPure';

const HUB_STAGE_REQUEST_TIMEOUT_MS: number = 2500;
const HUB_STAGE_TRANSFER_TIMEOUT_MS: number = 300000;

export class HubUploadResult {
  ok: boolean = false;
  canceled: boolean = false;
  error: string = '';
  attachmentId: string = '';
  name: string = '';
  contentType: string = '';
  size: number = 0;
  url: string = '';
  localPath: string = '';
}

class HubPutAck {
  ok: boolean = false;
  attachmentId: string = '';
  name: string = '';
  mime: string = '';
  size: number = 0;
  error: string = '';
}

class HubPutPending {
  blobId: string;
  settled: boolean = false;
  resolve: (ack: HubPutAck) => void;
  reject: (error: Error) => void;

  constructor(blobId: string, resolve: (ack: HubPutAck) => void, reject: (error: Error) => void) {
    this.blobId = blobId;
    this.resolve = resolve;
    this.reject = reject;
  }
}

class HubDownloadJob {
  attachmentId: string;
  fileName: string;
  contentType: string;
  sizeHint: number;
  cacheDir: string;
  blobId: string = '';
  path: string = '';
  file: fileIo.File | null = null;
  received: number = 0;
  nextIndex: number = 0;
  settled: boolean = false;
  emptyTimer: number = -1;
  hasher: Sha256Stream = new Sha256Stream();
  resolve: (path: string) => void;
  reject: (error: Error) => void;

  constructor(
    attachmentId: string,
    fileName: string,
    contentType: string,
    sizeHint: number,
    cacheDir: string,
    resolve: (path: string) => void,
    reject: (error: Error) => void
  ) {
    this.attachmentId = attachmentId;
    this.fileName = fileName;
    this.contentType = contentType;
    this.sizeHint = sizeHint;
    this.cacheDir = cacheDir;
    this.resolve = resolve;
    this.reject = reject;
  }
}

class HubStageResult {
  ok: boolean = false;
  state: string = '';
  error: string = '';
  message: string = '';
  attachmentId: string = '';
  localPath: string = '';
  size: number = 0;
  name: string = '';
  mime: string = '';
}

class HubStagePending {
  reqId: string;
  direction: string;
  timer: number = -1;
  attachmentId: string = '';
  sha256: string = '';
  size: number = 0;
  name: string = '';
  mime: string = '';
  localPath: string = '';
  cacheDir: string = '';
  resolve: (result: HubStageResult) => void;

  constructor(
    reqId: string,
    direction: string,
    resolve: (result: HubStageResult) => void
  ) {
    this.reqId = reqId;
    this.direction = direction;
    this.resolve = resolve;
  }
}

/**
 * 手机端 Hub 附件传输：小文件/失败回退走 blob_put_* / blob_get_* 分块；
 * 跨网大文件（>=4 MiB）走 R2 端侧 AES-256-GCM 加密暂存（HUBBLOB1 容器），
 * 密钥只经 HubLink 会话帧传递，不进入云端 HTTP 请求。
 */
export class HubBlobClient {
  onNotice: (message: string) => void = () => {};
  onError: (message: string) => void = () => {};
  onProgress: (text: string) => void = () => {};
  onCacheEvicted: (attachmentId: string, path: string) => void = () => {};

  private sender: (frame: Record<string, Object>) => boolean;
  private transportGetter: () => string;
  private hubIdGetter: () => string;
  private activeUpload: HubPutPending | null = null;
  private activeDownload: HubDownloadJob | null = null;
  private downloadQueue: HubDownloadJob[] = [];
  private stagePending: Map<string, HubStagePending> = new Map<string, HubStagePending>();
  private cachePaths: Map<string, string> = new Map<string, string>();
  private cacheEntries: Map<string, HubCacheEntry> = new Map<string, HubCacheEntry>();
  private cacheClock: number = 0;
  private cacheDir: string = '';

  constructor(
    sender: (frame: Record<string, Object>) => boolean,
    transportGetter: () => string,
    hubIdGetter: () => string
  ) {
    this.sender = sender;
    this.transportGetter = transportGetter;
    this.hubIdGetter = hubIdGetter;
  }

  setCacheDir(dir: string): void {
    this.cacheDir = dir.trim();
  }

  cachedPath(attachmentId: string): string {
    const path = this.cachePaths.get(attachmentId);
    if (path === undefined) {
      return '';
    }
    if (!this.fileExists(path)) {
      this.cachePaths.delete(attachmentId);
      this.cacheEntries.delete(attachmentId);
      return '';
    }
    this.touchCache(attachmentId);
    return path;
  }

  handleFrame(frame: HubFrame): boolean {
    const type = frame.type ?? '';
    if (type === HUB_FRAME_BLOB_PUT_ACK) {
      this.handlePutAck(frame);
      return true;
    }
    if (type === HUB_FRAME_BLOB_GET_CHUNK) {
      this.handleGetChunk(frame);
      return true;
    }
    if (type === HUB_FRAME_BLOB_GET_ACK) {
      return true;
    }
    if (type === HUB_FRAME_BLOB_ABORT) {
      this.handleAbort(frame);
      return true;
    }
    if (type === HUB_FRAME_BLOB_STAGE_OFFER) {
      this.handleStageOffer(frame);
      return true;
    }
    if (type === HUB_FRAME_BLOB_STAGE_ACK) {
      this.handleStageAck(frame);
      return true;
    }
    return false;
  }

  onDisconnected(reason: string): void {
    const text = reason.length > 0 ? reason : '链路已断开';
    const upload = this.activeUpload;
    this.activeUpload = null;
    if (upload !== null && !upload.settled) {
      upload.settled = true;
      upload.reject(new Error(text));
    }
    const download = this.activeDownload;
    if (download !== null) {
      this.failDownload(download, text, false);
    } else {
      this.activeDownload = null;
    }
    const queue = this.downloadQueue;
    this.downloadQueue = [];
    for (let i = 0; i < queue.length; i++) {
      const job = queue[i];
      if (!job.settled) {
        job.settled = true;
        job.reject(new Error(text));
      }
    }
    const pendingIds: string[] = [];
    this.stagePending.forEach((_value: HubStagePending, key: string) => {
      pendingIds.push(key);
    });
    for (let i = 0; i < pendingIds.length; i++) {
      const pending = this.stagePending.get(pendingIds[i]);
      if (pending !== undefined) {
        this.stagePending.delete(pendingIds[i]);
        if (pending.timer !== -1) {
          clearTimeout(pending.timer);
          pending.timer = -1;
        }
        const result = new HubStageResult();
        result.state = HUB_STAGE_STATE_FAILED;
        result.error = 'link_closed';
        result.message = text;
        pending.resolve(result);
      }
    }
  }

  async pickAndUpload(context: common.Context, fromGallery: boolean): Promise<HubUploadResult> {
    const result = new HubUploadResult();
    if (this.activeUpload !== null) {
      result.error = '已有附件正在上传，请稍后重试';
      return result;
    }
    let pickedUri = '';
    try {
      pickedUri = await this.pickUri(context, fromGallery);
    } catch (err) {
      result.error = '选择文件失败：' + ('' + err);
      return result;
    }
    if (pickedUri.length === 0) {
      result.canceled = true;
      return result;
    }
    const fileName = dbFileNameFromUri(pickedUri, 'file');
    const safeName = safeAttachmentFileName(fileName, 'file');
    const contentType = dbMimeForName(fileName);
    const targetPath = context.cacheDir + '/hub_up_' + randomHex(6) + '_' + safeName;
    result.name = fileName;
    result.contentType = contentType;
    let fileSize = 0;
    try {
      const source = fileIo.openSync(pickedUri, fileIo.OpenMode.READ_ONLY);
      try {
        const stat = fileIo.statSync(source.fd);
        fileSize = stat.size;
        if (fileSize > HUB_ATTACHMENT_MAX_BYTES) {
          result.error = '文件超过 90 MB 上限（Hub 附件上限）';
          return result;
        }
        const target = fileIo.openSync(
          targetPath,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
        );
        try {
          fileIo.copyFileSync(source.fd, target.fd);
        } finally {
          fileIo.closeSync(target);
        }
      } finally {
        fileIo.closeSync(source);
      }
    } catch (err) {
      result.error = '读取文件失败：' + ('' + err);
      return result;
    }
    result.size = fileSize;
    try {
      const digest = this.hashFile(targetPath, fileSize);
      if (digest.length !== 64) {
        result.error = '计算文件摘要失败';
        this.unlinkQuietly(targetPath);
        return result;
      }
      result.attachmentId = '';
      const ok = await this.uploadPath(
        targetPath,
        digest,
        fileName,
        contentType,
        fileSize,
        result
      );
      if (!ok) {
        this.unlinkQuietly(targetPath);
        return result;
      }
      result.ok = true;
      result.url = hubAttachmentUrl(result.attachmentId);
      result.localPath = targetPath;
      this.recordCache(result.attachmentId, targetPath, fileSize);
      return result;
    } catch (err) {
      result.error = '' + err;
      this.unlinkQuietly(targetPath);
      return result;
    }
  }

  downloadAttachment(
    cacheDir: string,
    attachmentId: string,
    fileName: string,
    contentType: string,
    sizeHint: number
  ): Promise<string> {
    const id = attachmentId.trim();
    if (id.length === 0) {
      return Promise.reject(new Error('附件 ID 为空'));
    }
    const cached = this.cachedPath(id);
    if (cached.length > 0) {
      return Promise.resolve(cached);
    }
    if (sizeHint > HUB_ATTACHMENT_MAX_BYTES) {
      return Promise.reject(new Error('附件超过 90 MB 上限（Hub 附件上限）'));
    }
    return new Promise<string>((resolve: (value: string) => void, reject: (error: Error) => void) => {
      const job = new HubDownloadJob(id, fileName, contentType, sizeHint, cacheDir, resolve, reject);
      this.downloadQueue.push(job);
      if (this.activeDownload === null) {
        this.startNextDownload();
      }
    });
  }

  private async pickUri(context: common.Context, fromGallery: boolean): Promise<string> {
    if (fromGallery) {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
      options.maxSelectNumber = 1;
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const picked = await photoPicker.select(options);
      return picked.photoUris.length > 0 ? picked.photoUris[0] : '';
    }
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    const documentPicker = new picker.DocumentViewPicker(context);
    const uris = await documentPicker.select(options);
    return uris.length > 0 ? uris[0] : '';
  }

  private hashFile(path: string, size: number): string {
    const hasher = new Sha256Stream();
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      let remaining = size;
      while (remaining > 0) {
        const toRead = Math.min(HUB_BLOB_CHUNK_SIZE, remaining);
        const chunk = this.readChunk(file, toRead);
        if (chunk.length === 0) {
          break;
        }
        hasher.update(chunk);
        remaining -= chunk.length;
      }
    } finally {
      fileIo.closeSync(file);
    }
    return hasher.digestHex();
  }

  private readChunk(file: fileIo.File, length: number): Uint8Array {
    const buffer = new ArrayBuffer(length);
    const read = fileIo.readSync(file.fd, buffer, { length: length });
    if (read <= 0) {
      return new Uint8Array(0);
    }
    return new Uint8Array(buffer, 0, read);
  }

  private async uploadPath(
    path: string,
    blobId: string,
    fileName: string,
    contentType: string,
    size: number,
    result: HubUploadResult
  ): Promise<boolean> {
    const stage = await this.negotiateStaging(
      HUB_STAGE_DIRECTION_UPLOAD,
      '',
      blobId,
      size,
      fileName,
      contentType,
      path,
      ''
    );
    if (stage.state === HUB_STAGE_STATE_TOO_LARGE) {
      const text = stage.message.length > 0 ? stage.message : '附件超过 Hub 暂存上限';
      this.onError(text);
      result.error = text;
      return false;
    }
    if (stage.ok && stage.state === HUB_STAGE_STATE_RECEIVED) {
      if (stage.attachmentId.length === 0) {
        result.error = 'Hub 未返回附件 ID';
        return false;
      }
      result.attachmentId = stage.attachmentId;
      if (stage.size > 0) {
        result.size = stage.size;
      }
      this.onNotice('已通过 R2 端侧加密暂存上传（密钥仅经 HubLink 会话传递）');
      return true;
    }
    if (stage.state.length > 0) {
      this.emitStageNotice(stage);
    }
    if (!this.isReady()) {
      result.error = '链路尚未就绪';
      return false;
    }
    const ackPromise = new Promise<HubPutAck>(
      (resolve: (value: HubPutAck) => void, reject: (error: Error) => void) => {
        this.activeUpload = new HubPutPending(blobId, resolve, reject);
      }
    );
    const pending = this.activeUpload;
    if (pending === null) {
      result.error = '上传状态异常';
      return false;
    }
    const chunkSize = isValidBlobChunkSize(HUB_BLOB_CHUNK_SIZE)
      ? HUB_BLOB_CHUNK_SIZE
      : HUB_BLOB_CHUNK_SIZE;
    const begin = buildBlobPutBeginFrame(blobId, size, chunkSize);
    if (!this.sender(begin)) {
      this.failActiveUpload(new Error('链路尚未就绪'), pending);
      try {
        await ackPromise;
      } catch (err) {
        result.error = '链路尚未就绪';
      }
      return false;
    }
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      let sentBytes = 0;
      let index = 0;
      while (sentBytes < size) {
        if (pending.settled) {
          break;
        }
        const toRead = Math.min(chunkSize, size - sentBytes);
        const chunk = this.readChunk(file, toRead);
        if (chunk.length === 0) {
          break;
        }
        const data = base64Encode(chunk);
        if (!this.sender(buildBlobPutChunkFrame(blobId, index, data))) {
          this.failActiveUpload(new Error('链路已断开'), pending);
          break;
        }
        sentBytes += chunk.length;
        index += 1;
        const percent = size > 0 ? Math.floor((sentBytes * 100) / size) : 100;
        this.onProgress('正在上传 ' + fileName + '… ' + percent.toString() + '%');
        await this.yieldTurn();
      }
    } finally {
      fileIo.closeSync(file);
    }
    if (!pending.settled) {
      if (!this.sender(buildBlobPutEndFrame(blobId))) {
        this.failActiveUpload(new Error('链路已断开'), pending);
      }
    }
    try {
      const ack = await ackPromise;
      if (!ack.ok) {
        result.error = blobErrorText(ack.error, '上传失败');
        return false;
      }
      if (ack.attachmentId.length === 0) {
        result.error = 'Hub 未返回附件 ID';
        return false;
      }
      result.attachmentId = ack.attachmentId;
      if (result.name.length === 0 && ack.name.length > 0) {
        result.name = ack.name;
      }
      if (result.contentType.length === 0 && ack.mime.length > 0) {
        result.contentType = ack.mime;
      }
      if (ack.size > 0) {
        result.size = ack.size;
      }
      return true;
    } catch (err) {
      result.error = '' + err;
      return false;
    }
  }

  private startNextDownload(): void {
    if (this.activeDownload !== null) {
      return;
    }
    if (this.downloadQueue.length === 0) {
      return;
    }
    const job = this.downloadQueue.shift();
    if (job === undefined) {
      return;
    }
    this.activeDownload = job;
    this.beginDownload(job).catch((err: Error) => {
      if (!job.settled) {
        this.failDownload(job, err.message, true);
      }
    });
  }

  private async beginDownload(job: HubDownloadJob): Promise<void> {
    if (job.sizeHint >= HUB_BLOB_STAGING_THRESHOLD_BYTES &&
      job.sizeHint <= HUB_BLOB_STAGING_MAX_BYTES) {
      const stage = await this.negotiateStaging(
        HUB_STAGE_DIRECTION_DOWNLOAD,
        job.attachmentId,
        '',
        job.sizeHint,
        job.fileName,
        job.contentType,
        '',
        job.cacheDir
      );
      if (job.settled) {
        return;
      }
      if (stage.state === HUB_STAGE_STATE_TOO_LARGE) {
        this.failDownload(job, stage.message.length > 0 ? stage.message : '附件超过 Hub 暂存上限', false);
        return;
      }
      if (stage.ok && stage.state === HUB_STAGE_STATE_STORED &&
        stage.localPath.length > 0) {
        this.onNotice('已通过 R2 端侧加密暂存下载（密钥仅经 HubLink 会话传递）');
        this.finishDownload(job, stage.localPath);
        return;
      }
      if (stage.state.length > 0) {
        this.emitStageNotice(stage);
      }
    }
    if (job.settled) {
      return;
    }
    if (!this.isReady()) {
      this.failDownload(job, '链路尚未就绪', false);
      return;
    }
    const safeName = safeAttachmentFileName(job.fileName, 'attachment');
    const path = job.cacheDir + '/hub_dl_' + job.attachmentId + '_' + safeName;
    job.path = path;
    try {
      job.file = fileIo.openSync(
        path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC
      );
    } catch (err) {
      this.failDownload(job, '写入沙箱文件失败：' + ('' + err), false);
      return;
    }
    this.onProgress('正在下载 ' + job.fileName + '… 0%');
    const frame = buildBlobGetBeginFrame('', job.attachmentId);
    if (!this.sender(frame)) {
      this.failDownload(job, '链路尚未就绪', false);
      return;
    }
    if (job.sizeHint === 0) {
      job.emptyTimer = setTimeout(() => {
        job.emptyTimer = -1;
        if (job.settled || job.received > 0 || job.nextIndex > 0) {
          return;
        }
        const file = job.file;
        job.file = null;
        if (file !== null) {
          try {
            fileIo.closeSync(file);
          } catch (err) {
            // 关闭失败不覆盖结果。
          }
        }
        this.recordCache(job.attachmentId, job.path, 0);
        this.finishDownload(job, job.path);
      }, 2000);
    }
  }

  private handleGetChunk(frame: HubFrame): void {
    const job = this.activeDownload;
    if (job === null || job.settled) {
      return;
    }
    if (job.emptyTimer !== -1) {
      clearTimeout(job.emptyTimer);
      job.emptyTimer = -1;
    }
    const blobId = (frame.blobId ?? '').trim();
    if (job.blobId.length === 0 && blobId.length > 0) {
      job.blobId = blobId;
    }
    if (blobId.length > 0 && job.blobId !== blobId) {
      return;
    }
    const index = frame.index ?? -1;
    if (index !== job.nextIndex) {
      this.failDownload(job, '附件分块乱序（期望 ' + job.nextIndex.toString() +
        '，收到 ' + index.toString() + '）', true);
      return;
    }
    const data = frame.data ?? '';
    let bytes: Uint8Array;
    try {
      bytes = data.length > 0 ? base64Decode(data) : new Uint8Array(0);
    } catch (err) {
      this.failDownload(job, '附件分块 base64 解码失败', true);
      return;
    }
    if (job.received + bytes.length > HUB_ATTACHMENT_MAX_BYTES) {
      this.failDownload(job, '附件超过 90 MB 上限（Hub 附件上限）', true);
      return;
    }
    if (bytes.length > 0) {
      const file = job.file;
      if (file === null) {
        this.failDownload(job, '下载目标文件未打开', true);
        return;
      }
      try {
        const copy = new Uint8Array(bytes.length);
        copy.set(bytes, 0);
        fileIo.writeSync(file.fd, copy.buffer);
      } catch (err) {
        this.failDownload(job, '写入沙箱文件失败：' + ('' + err), true);
        return;
      }
      job.hasher.update(bytes);
      job.received += bytes.length;
    }
    job.nextIndex += 1;
    const percent = job.sizeHint > 0
      ? Math.min(100, Math.floor((job.received * 100) / job.sizeHint))
      : 0;
    this.onProgress('正在下载 ' + job.fileName + '… ' + percent.toString() + '%');
    if (frame.last === true) {
      const digest = this.calculateDownloadDigest(job);
      if (digest.length === 0) {
        this.failDownload(job, '附件大小或摘要校验失败', true);
        return;
      }
      if (job.blobId.length === 0) {
        job.blobId = digest;
      }
      const file = job.file;
      job.file = null;
      if (file !== null) {
        fileIo.closeSync(file);
      }
      if (isSha256Hex(job.blobId)) {
        this.sender(buildBlobGetAckFrame(job.blobId, job.received, true));
      }
      this.recordCache(job.attachmentId, job.path, job.received);
      this.finishDownload(job, job.path);
    }
  }

  private calculateDownloadDigest(job: HubDownloadJob): string {
    const expected = job.blobId.trim().toLowerCase();
    if (job.sizeHint > 0 && job.received !== job.sizeHint) {
      return '';
    }
    const actual = job.hasher.digestHex();
    if (isSha256Hex(expected) && expected !== actual) {
      return '';
    }
    return actual;
  }

  private finishDownload(job: HubDownloadJob, path: string): void {
    if (job.settled) {
      return;
    }
    this.clearJobTimer(job);
    job.settled = true;
    job.resolve(path);
    if (this.activeDownload === job) {
      this.activeDownload = null;
    }
    this.startNextDownload();
  }

  private failDownload(job: HubDownloadJob, message: string, notifyAck: boolean): void {
    if (job.settled) {
      return;
    }
    this.clearJobTimer(job);
    job.settled = true;
    const file = job.file;
    job.file = null;
    if (file !== null) {
      try {
        fileIo.closeSync(file);
      } catch (err) {
        // 关闭失败不覆盖原始错误。
      }
    }
    if (job.path.length > 0) {
      this.unlinkQuietly(job.path);
    }
    if (notifyAck && isSha256Hex(job.blobId)) {
      this.sender(buildBlobGetAckFrame(job.blobId, job.received, false));
    }
    job.reject(new Error(message));
    if (this.activeDownload === job) {
      this.activeDownload = null;
    }
    this.startNextDownload();
  }

  private handlePutAck(frame: HubFrame): void {
    const pending = this.activeUpload;
    if (pending === null || pending.settled) {
      return;
    }
    const blobId = (frame.blobId ?? '').trim();
    if (blobId.length > 0 && blobId !== pending.blobId) {
      return;
    }
    const ack = new HubPutAck();
    ack.ok = frame.ok === true;
    ack.attachmentId = (frame.attachmentId ?? '').trim();
    ack.name = (frame.name ?? '').trim();
    ack.mime = (frame.mime ?? '').trim();
    ack.size = frame.size ?? 0;
    ack.error = (frame.error ?? '').trim();
    pending.settled = true;
    this.activeUpload = null;
    pending.resolve(ack);
  }

  private handleAbort(frame: HubFrame): void {
    const blobId = (frame.blobId ?? '').trim();
    const reason = (frame.reason ?? '').trim();
    const message = blobErrorText(reason, '附件传输被中止');
    const upload = this.activeUpload;
    if (upload !== null && !upload.settled &&
      (blobId.length === 0 || blobId === upload.blobId)) {
      this.failActiveUpload(new Error(message), upload);
    }
    const download = this.activeDownload;
    if (download !== null && !download.settled &&
      (blobId.length === 0 || download.blobId.length === 0 || blobId === download.blobId)) {
      this.failDownload(download, message, false);
    }
  }

  private failActiveUpload(error: Error, pending: HubPutPending): void {
    if (pending.settled) {
      return;
    }
    pending.settled = true;
    if (this.activeUpload === pending) {
      this.activeUpload = null;
    }
    pending.reject(error);
  }

  private negotiateStaging(
    direction: string,
    attachmentId: string,
    sha256Hex: string,
    size: number,
    name: string,
    mime: string,
    localPath: string,
    cacheDir: string
  ): Promise<HubStageResult> {
    const result = new HubStageResult();
    if (size < HUB_BLOB_STAGING_THRESHOLD_BYTES) {
      return Promise.resolve(result);
    }
    if (size > HUB_BLOB_STAGING_MAX_BYTES) {
      result.state = HUB_STAGE_STATE_TOO_LARGE;
      result.error = HUB_BLOB_ERROR_BLOB_TOO_LARGE;
      result.message = '附件超过 Hub 暂存上限 90 MB';
      return Promise.resolve(result);
    }
    if (this.transportGetter() !== 'relay') {
      return Promise.resolve(result);
    }
    const hubId = this.hubIdGetter();
    if (hubId.length === 0) {
      result.state = HUB_STAGE_STATE_DISABLED;
      result.error = 'missing_hub_id';
      result.message = '缺少 Hub ID';
      return Promise.resolve(result);
    }
    const reqId = 'stg_' + Date.now().toString() + '_' + randomHex(4);
    const frame = buildBlobStageRequestFrame(
      reqId,
      hubId,
      direction,
      attachmentId,
      sha256Hex,
      size,
      name,
      mime
    );
    return new Promise<HubStageResult>((resolve: (value: HubStageResult) => void) => {
      const pending = new HubStagePending(reqId, direction, resolve);
      pending.attachmentId = attachmentId;
      pending.sha256 = sha256Hex.trim().toLowerCase();
      pending.size = size;
      pending.name = name;
      pending.mime = mime;
      pending.localPath = localPath;
      pending.cacheDir = cacheDir;
      this.stagePending.set(reqId, pending);
      this.armStageTimer(reqId, HUB_STAGE_REQUEST_TIMEOUT_MS,
        'Hub 暂存协商超时，回退 HubLink 分块传输');
      if (!this.sender(frame)) {
        this.stagePending.delete(reqId);
        this.clearStageTimer(pending);
        const failed = new HubStageResult();
        failed.state = HUB_STAGE_STATE_FAILED;
        failed.error = 'link_unavailable';
        failed.message = '暂存请求发送失败，回退 HubLink 分块传输';
        resolve(failed);
      }
    });
  }

  private armStageTimer(reqId: string, timeoutMs: number, timeoutMessage: string): void {
    const pending = this.stagePending.get(reqId);
    if (pending === undefined) {
      return;
    }
    this.clearStageTimer(pending);
    pending.timer = setTimeout(() => {
      const current = this.stagePending.get(reqId);
      if (current === undefined) {
        return;
      }
      this.stagePending.delete(reqId);
      current.timer = -1;
      const timeoutResult = new HubStageResult();
      timeoutResult.state = HUB_STAGE_STATE_FAILED;
      timeoutResult.error = 'timeout';
      timeoutResult.message = timeoutMessage;
      current.resolve(timeoutResult);
    }, timeoutMs);
  }

  private clearStageTimer(pending: HubStagePending): void {
    if (pending.timer !== -1) {
      clearTimeout(pending.timer);
      pending.timer = -1;
    }
  }

  private handleStageAck(frame: HubFrame): void {
    const reqId = (frame.reqId ?? '').trim();
    if (reqId.length === 0) {
      return;
    }
    const pending = this.stagePending.get(reqId);
    if (pending === undefined) {
      return;
    }
    this.stagePending.delete(reqId);
    this.clearStageTimer(pending);
    const result = new HubStageResult();
    result.ok = frame.ok === true;
    result.state = (frame.state ?? '').trim();
    result.error = (frame.error ?? '').trim();
    result.message = this.frameText(frame.message);
    let attachmentId = (frame.attachmentId ?? '').trim();
    const attachment = frame.attachment;
    if (attachment !== undefined) {
      attachmentId = attachmentId.length > 0 ? attachmentId : this.recordText(attachment, 'id');
      const sizeRaw = attachment['size'];
      if (typeof sizeRaw === 'number') {
        result.size = sizeRaw;
      }
      result.name = this.recordText(attachment, 'name');
      result.mime = this.recordText(attachment, 'mime');
    }
    result.attachmentId = attachmentId;
    pending.resolve(result);
  }

  private handleStageOffer(frame: HubFrame): void {
    const reqId = (frame.reqId ?? '').trim();
    const direction = (frame.direction ?? 'get').trim();
    const attachmentId = (frame.attachmentId ?? '').trim();
    this.runStageOffer(frame).catch((err: Error) => {
      const message = err.message.length > 0 ? err.message : '暂存通知处理失败';
      this.failStageOffer(reqId, direction, attachmentId, 'failed', message);
    });
  }

  private async runStageOffer(frame: HubFrame): Promise<void> {
    const reqId = (frame.reqId ?? '').trim();
    const direction = (frame.direction ?? 'get').trim();
    const attachmentId = (frame.attachmentId ?? '').trim();
    const declaredSha = (frame.sha256 ?? '').trim().toLowerCase();
    const declaredSize = frame.size ?? 0;
    const name = (frame.name ?? '').trim();
    const mime = (frame.mime ?? '').trim();
    const stagingEndpoint = (frame.stagingEndpoint ?? '').trim();
    try {
      if (reqId.length === 0) {
        throw new HubStagingError('invalid_args', 'offer 缺少 reqId');
      }
      const key = HubBlobStagingCrypto.decodeKey(frame.key ?? '');
      const rawTicket = frame.ticket;
      if (rawTicket === undefined) {
        throw new HubStagingError('invalid_args', 'offer 缺少 ticket');
      }
      const ticket = HubBlobStagingTicket.fromRecord(rawTicket);
      if (ticket.direction !== direction) {
        throw new HubStagingError('binding_mismatch', 'offer 方向与 ticket 不一致');
      }
      const url = resolveHubStagingUrl(stagingEndpoint, ticket.url, ticket.ticket);
      if (url.length === 0) {
        throw new HubStagingError('invalid_args', 'offer 缺少可用的云端暂存地址');
      }
      const pending = this.stagePending.get(reqId);
      if (pending !== undefined) {
        this.armStageTimer(reqId, HUB_STAGE_TRANSFER_TIMEOUT_MS, '等待 Hub 暂存结果超时');
      }
      if (direction === 'get') {
        await this.handleOfferGet(
          reqId,
          direction,
          attachmentId,
          declaredSha,
          declaredSize,
          name,
          mime,
          stagingEndpoint,
          ticket,
          key
        );
        return;
      }
      if (direction === 'put') {
        await this.handleOfferPut(reqId, direction, attachmentId, stagingEndpoint, ticket, key);
        return;
      }
      throw new HubStagingError('invalid_args', '未知 ticket 方向：' + direction);
    } catch (err) {
      const code = err instanceof HubStagingError ? (err as HubStagingError).code : 'failed';
      const message = err instanceof Error && err.message.length > 0 ? err.message : '暂存处理失败';
      this.failStageOffer(reqId, direction, attachmentId, code, message);
    }
  }

  private async handleOfferGet(
    reqId: string,
    direction: string,
    attachmentId: string,
    declaredSha: string,
    declaredSize: number,
    name: string,
    mime: string,
    stagingEndpoint: string,
    ticket: HubBlobStagingTicket,
    key: Uint8Array
  ): Promise<void> {
    if (ticket.size > HUB_ATTACHMENT_MAX_BYTES || ticket.size > HUB_BLOB_STAGING_MAX_BYTES) {
      throw new HubStagingError('blob_too_large', '暂存附件超过本地上限');
    }
    if (declaredSize > 0 && declaredSize !== ticket.size) {
      throw new HubStagingError('size_mismatch', 'offer 声明大小与 ticket 不一致');
    }
    if (declaredSha.length > 0 && declaredSha !== ticket.sha256) {
      throw new HubStagingError('binding_mismatch', 'offer 声明摘要与 ticket 不一致');
    }
    const ciphertext = await HubStagingHttp.downloadCiphertext(stagingEndpoint, ticket);
    const plaintext = HubBlobStagingCrypto.decrypt(ciphertext, key);
    HubBlobStagingCrypto.verifyPlaintext(plaintext, ticket.sha256, ticket.size);
    const pending = this.stagePending.get(reqId);
    let cacheDir = pending !== undefined ? pending.cacheDir : '';
    if (cacheDir.length === 0) {
      cacheDir = this.cacheDir;
    }
    if (cacheDir.length === 0) {
      throw new HubStagingError('invalid_args', '缺少本地缓存目录');
    }
    const effectiveId = attachmentId.length > 0 ? attachmentId : ticket.attachmentId;
    const effectiveName = name.length > 0
      ? name
      : (pending !== undefined && pending.name.length > 0 ? pending.name : effectiveId);
    const effectiveMime = mime.length > 0 ? mime : (pending !== undefined ? pending.mime : '');
    const safeName = safeAttachmentFileName(effectiveName, 'attachment');
    const path = cacheDir + '/hub_dl_' + effectiveId + '_' + safeName;
    this.writeBytesFile(path, plaintext);
    this.recordCache(effectiveId, path, plaintext.length);
    const attachment: Record<string, Object> = {
      'id': effectiveId,
      'sha256': ticket.sha256,
      'size': plaintext.length,
      'name': effectiveName,
      'mime': effectiveMime,
      'localPath': path,
      'source': 'staging:r2:mobile'
    };
    this.sender(buildBlobStageAckFrame(
      reqId,
      direction,
      true,
      HUB_STAGE_STATE_STORED,
      effectiveId,
      '',
      '',
      attachment
    ));
    if (pending !== undefined) {
      this.stagePending.delete(reqId);
      this.clearStageTimer(pending);
      const result = new HubStageResult();
      result.ok = true;
      result.state = HUB_STAGE_STATE_STORED;
      result.attachmentId = effectiveId;
      result.localPath = path;
      result.size = plaintext.length;
      result.name = effectiveName;
      result.mime = effectiveMime;
      pending.resolve(result);
    }
  }

  private async handleOfferPut(
    reqId: string,
    direction: string,
    attachmentId: string,
    stagingEndpoint: string,
    ticket: HubBlobStagingTicket,
    key: Uint8Array
  ): Promise<void> {
    const pending = this.stagePending.get(reqId);
    if (pending === undefined || pending.direction !== HUB_STAGE_DIRECTION_UPLOAD ||
      pending.localPath.length === 0) {
      throw new HubStagingError('not_found', '没有待上传的本地内容（reqId=' + reqId + '）');
    }
    if (pending.size > HUB_BLOB_STAGING_MAX_BYTES) {
      throw new HubStagingError('blob_too_large', '待上传附件超过大小上限');
    }
    if (pending.sha256 !== ticket.sha256 || pending.size !== ticket.size) {
      throw new HubStagingError('binding_mismatch', '待上传内容与 put ticket 不一致');
    }
    const plaintext = this.readWholeFile(pending.localPath, pending.size);
    if (plaintext.length !== pending.size) {
      throw new HubStagingError('size_mismatch', '读取的待上传文件大小与登记不一致');
    }
    const ciphertext = HubBlobStagingCrypto.encrypt(plaintext, key, HUB_BLOB_CHUNK_SIZE);
    await HubStagingHttp.uploadCiphertext(stagingEndpoint, ticket, ciphertext);
    const attachment: Record<string, Object> = {
      'sha256': pending.sha256,
      'size': pending.size,
      'name': pending.name,
      'mime': pending.mime
    };
    const effectiveId = attachmentId.length > 0 ? attachmentId : ticket.attachmentId;
    this.sender(buildBlobStageAckFrame(
      reqId,
      direction,
      true,
      HUB_STAGE_STATE_UPLOADED,
      effectiveId,
      '',
      '',
      attachment
    ));
    this.onProgress('已上传暂存密文，等待主终端取回并落盘…');
  }

  private failStageOffer(
    reqId: string,
    direction: string,
    attachmentId: string,
    code: string,
    message: string
  ): void {
    const state = hubBlobStageStateForError(code);
    this.sender(buildBlobStageAckFrame(
      reqId,
      direction,
      false,
      state,
      attachmentId,
      code,
      message
    ));
    if (reqId.length === 0) {
      return;
    }
    const pending = this.stagePending.get(reqId);
    if (pending === undefined) {
      return;
    }
    this.stagePending.delete(reqId);
    this.clearStageTimer(pending);
    const result = new HubStageResult();
    result.ok = false;
    result.state = state;
    result.error = code;
    result.message = message;
    result.attachmentId = attachmentId;
    pending.resolve(result);
  }

  private writeBytesFile(path: string, bytes: Uint8Array): void {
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
    } catch (err) {
      fileIo.closeSync(file);
      this.unlinkQuietly(path);
      throw new HubStagingError('storage_error', '写入沙箱文件失败');
    }
    fileIo.closeSync(file);
  }

  private readWholeFile(path: string, size: number): Uint8Array {
    if (size <= 0) {
      return new Uint8Array(0);
    }
    const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    try {
      const out = new Uint8Array(size);
      let total = 0;
      while (total < size) {
        const toRead = Math.min(HUB_BLOB_CHUNK_SIZE, size - total);
        const buffer = new ArrayBuffer(toRead);
        const read = fileIo.readSync(file.fd, buffer, { length: toRead });
        if (read <= 0) {
          break;
        }
        out.set(new Uint8Array(buffer, 0, read), total);
        total += read;
      }
      if (total === size) {
        return out;
      }
      return out.slice(0, total);
    } finally {
      fileIo.closeSync(file);
    }
  }

  private recordCache(attachmentId: string, path: string, size: number): void {
    const id = attachmentId.trim();
    if (id.length === 0 || path.length === 0) {
      return;
    }
    let actualSize = size;
    if (actualSize <= 0) {
      try {
        actualSize = fileIo.statSync(path).size;
      } catch (err) {
        actualSize = 0;
      }
    }
    const existing: HubCacheEntry[] = [];
    this.cacheEntries.forEach((entry: HubCacheEntry, key: string) => {
      if (key !== id) {
        existing.push(entry);
      }
    });
    const plan = hubCacheEvictionPlan(
      existing,
      actualSize,
      HUB_ATTACHMENT_CACHE_MAX_BYTES,
      HUB_ATTACHMENT_CACHE_MAX_ENTRIES,
      id
    );
    for (let i = 0; i < plan.length; i++) {
      const victim = plan[i];
      this.cacheEntries.delete(victim.id);
      const current = this.cachePaths.get(victim.id);
      if (current !== undefined && current === victim.path) {
        this.cachePaths.delete(victim.id);
      }
      this.unlinkQuietly(victim.path);
      try {
        this.onCacheEvicted(victim.id, victim.path);
      } catch (err) {
        // 回调异常不影响主流程。
      }
    }
    this.cacheClock += 1;
    const entry: HubCacheEntry = {
      id: id,
      path: path,
      size: actualSize,
      lastUsed: Date.now() + this.cacheClock
    };
    this.cacheEntries.set(id, entry);
    this.cachePaths.set(id, path);
  }

  private touchCache(id: string): void {
    const entry = this.cacheEntries.get(id);
    if (entry === undefined) {
      return;
    }
    this.cacheClock += 1;
    const updated: HubCacheEntry[] = hubCacheTouch([entry], id, Date.now() + this.cacheClock);
    if (updated.length > 0) {
      this.cacheEntries.set(id, updated[0]);
    }
  }

  private emitStageNotice(stage: HubStageResult): void {
    if (stage.state === HUB_STAGE_STATE_OFFERED) {
      return;
    }
    if (stage.state === HUB_STAGE_STATE_SKIPPED ||
      stage.state === HUB_STAGE_STATE_DISABLED ||
      stage.state === HUB_STAGE_STATE_FAILED ||
      stage.error === 'timeout') {
      let text = stage.message.length > 0 ? stage.message : 'Hub R2 暂存不可用';
      if (stage.error.length > 0 && stage.error !== 'timeout' &&
        text.indexOf(stage.error) < 0) {
        text = text + '（' + stage.error + '）';
      }
      if (text.indexOf('回退') < 0) {
        text = text + '；已回退 HubLink 分块传输';
      }
      this.onNotice(text);
    }
  }

  private clearJobTimer(job: HubDownloadJob): void {
    if (job.emptyTimer !== -1) {
      clearTimeout(job.emptyTimer);
      job.emptyTimer = -1;
    }
  }

  private frameText(value: Object | undefined): string {
    if (typeof value === 'string') {
      return value.trim();
    }
    return '';
  }

  private recordText(raw: Record<string, Object>, key: string): string {
    const value = raw[key];
    if (typeof value === 'string') {
      return value.trim();
    }
    return '';
  }

  private isReady(): boolean {
    return this.transportGetter().length > 0;
  }

  private yieldTurn(): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, 0);
    });
  }

  private fileExists(path: string): boolean {
    try {
      fileIo.statSync(path);
      return true;
    } catch (err) {
      return false;
    }
  }

  private unlinkQuietly(path: string): void {
    try {
      fileIo.unlinkSync(path);
    } catch (err) {
      // 清理失败不影响主流程。
    }
  }
}
