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
  HUB_STAGE_STATE_SKIPPED,
  HUB_STAGE_STATE_TOO_LARGE,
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
  isSha256Hex,
  isValidBlobChunkSize,
  safeAttachmentFileName
} from './HubBlobPure';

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
  state: string = '';
  error: string = '';
  message: string = '';
}

class HubStagePending {
  reqId: string;
  timer: number = -1;
  resolve: (result: HubStageResult) => void;

  constructor(reqId: string, resolve: (result: HubStageResult) => void) {
    this.reqId = reqId;
    this.resolve = resolve;
  }
}

/**
 * 手机端 Hub 附件传输：blob_put_* 分块上传、blob_get_* 分块下载、blob_abort，
 * 以及 R2 暂存帧的显式降级处理（不伪实现端侧加密）。
 */
export class HubBlobClient {
  onNotice: (message: string) => void = () => {};
  onError: (message: string) => void = () => {};
  onProgress: (text: string) => void = () => {};

  private sender: (frame: Record<string, Object>) => boolean;
  private transportGetter: () => string;
  private hubIdGetter: () => string;
  private activeUpload: HubPutPending | null = null;
  private activeDownload: HubDownloadJob | null = null;
  private downloadQueue: HubDownloadJob[] = [];
  private stagePending: Map<string, HubStagePending> = new Map<string, HubStagePending>();
  private cachePaths: Map<string, string> = new Map<string, string>();

  constructor(
    sender: (frame: Record<string, Object>) => boolean,
    transportGetter: () => string,
    hubIdGetter: () => string
  ) {
    this.sender = sender;
    this.transportGetter = transportGetter;
    this.hubIdGetter = hubIdGetter;
  }

  cachedPath(attachmentId: string): string {
    const path = this.cachePaths.get(attachmentId);
    if (path === undefined) {
      return '';
    }
    return this.fileExists(path) ? path : '';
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
      this.cachePaths.set(result.attachmentId, targetPath);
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
    const cached = this.cachePaths.get(id);
    if (cached !== undefined && this.fileExists(cached)) {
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
      contentType
    );
    if (stage.state === HUB_STAGE_STATE_TOO_LARGE) {
      this.onError(stage.message.length > 0 ? stage.message : '附件超过 Hub 暂存上限');
      result.error = stage.message.length > 0 ? stage.message : '附件超过 Hub 暂存上限';
      return false;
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
        job.contentType
      );
      if (job.settled) {
        return;
      }
      if (stage.state === HUB_STAGE_STATE_TOO_LARGE) {
        this.failDownload(job, stage.message.length > 0 ? stage.message : '附件超过 Hub 暂存上限', false);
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
        this.cachePaths.set(job.attachmentId, job.path);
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
      this.cachePaths.set(job.attachmentId, job.path);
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
    sha256: string,
    size: number,
    name: string,
    mime: string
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
      sha256,
      size,
      name,
      mime
    );
    return new Promise<HubStageResult>((resolve: (value: HubStageResult) => void) => {
      const pending = new HubStagePending(reqId, resolve);
      this.stagePending.set(reqId, pending);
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
        timeoutResult.message = 'Hub 暂存协商超时，回退 HubLink 分块传输';
        current.resolve(timeoutResult);
      }, 2500);
      if (!this.sender(frame)) {
        this.stagePending.delete(reqId);
        if (pending.timer !== -1) {
          clearTimeout(pending.timer);
          pending.timer = -1;
        }
        const failed = new HubStageResult();
        failed.state = HUB_STAGE_STATE_FAILED;
        failed.error = 'link_unavailable';
        failed.message = '暂存请求发送失败，回退 HubLink 分块传输';
        pending.resolve(failed);
      }
    });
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
    if (pending.timer !== -1) {
      clearTimeout(pending.timer);
      pending.timer = -1;
    }
    const result = new HubStageResult();
    result.state = (frame.state ?? '').trim();
    result.error = (frame.error ?? '').trim();
    result.message = this.frameText(frame.message);
    pending.resolve(result);
  }

  private handleStageOffer(frame: HubFrame): void {
    const reqId = (frame.reqId ?? '').trim();
    const direction = (frame.direction ?? 'get').trim();
    const attachmentId = (frame.attachmentId ?? '').trim();
    const message = 'Hub 端 R2 端侧加密暂存尚未在手机端接入';
    const ack = buildBlobStageAckFrame(
      reqId,
      direction,
      false,
      HUB_STAGE_STATE_DISABLED,
      attachmentId,
      'staging_unsupported',
      message
    );
    this.sender(ack);
    const pending = reqId.length > 0 ? this.stagePending.get(reqId) : undefined;
    if (pending !== undefined) {
      this.stagePending.delete(reqId);
      if (pending.timer !== -1) {
        clearTimeout(pending.timer);
        pending.timer = -1;
      }
      const result = new HubStageResult();
      result.state = HUB_STAGE_STATE_OFFERED;
      result.error = 'staging_unsupported';
      result.message = message;
      pending.resolve(result);
      return;
    }
    this.onNotice(message + '，已拒绝暂存通知；可继续使用 HubLink 分块传输');
  }

  private emitStageNotice(stage: HubStageResult): void {
    if (stage.state === HUB_STAGE_STATE_OFFERED) {
      this.onNotice('Hub 提供 R2 加密暂存，手机端暂未接入端侧加密，已回退 HubLink 分块传输');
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
