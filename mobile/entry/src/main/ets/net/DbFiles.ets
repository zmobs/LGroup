import { common } from '@kit.AbilityKit';
import { BusinessError, request } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { media } from '@kit.MediaKit';
import { http } from '@kit.NetworkKit';
import { filePreview } from '@kit.PreviewKit';
import {
  dbFileNameFromUri,
  dbIsImageFile,
  dbIsVideoFile,
  dbMimeForName,
  dbNewId
} from '../common/DbFormat';
import { DbFileRef } from '../common/DbTypes';

const DB_MAX_UPLOAD_BYTES: number = 90 * 1024 * 1024;
const DB_MAX_THUMB_SOURCE_BYTES: number = 32 * 1024 * 1024;
const DB_THUMB_MAX_WIDTH: number = 640;
const DB_THUMB_MAX_HEIGHT: number = 640;
const DB_THUMB_CACHE_LIMIT: number = 24;
const DB_FULL_IMAGE_MAX_BYTES: number = 96 * 1024 * 1024;
const DB_FULL_IMAGE_MAX_EDGE: number = 2560;

export class DbUploadOutcome {
  ok: boolean = false;
  canceled: boolean = false;
  error: string = '';
  fileName: string = '';
  fileSize: number = 0;
}

function dbSafeFileName(name: string, fallback: string): string {
  const cleaned = name.replace(/[\\/:*?"<>|]+/g, '_').replace(/[\r\n]+/g, ' ').trim();
  if (cleaned.length === 0) {
    return fallback;
  }
  return cleaned.length <= 80 ? cleaned : cleaned.substring(0, 80);
}

function dbAuthHeaders(terminalId: string, token: string): Record<string, string> {
  const headers: Record<string, string> = {
    'x-terminal-id': terminalId,
    'x-terminal-token': token
  };
  return headers;
}

function dbImageExtension(name: string): string {
  const dot = name.lastIndexOf('.');
  if (dot >= 0 && dot < name.length - 1) {
    const ext = name.substring(dot + 1).toLowerCase();
    if (ext === 'jpg' || ext === 'jpeg' || ext === 'png' || ext === 'gif' ||
      ext === 'webp' || ext === 'bmp' || ext === 'heic' || ext === 'heif') {
      return ext;
    }
  }
  return 'jpg';
}

export class DbFileService {
  private static thumbCache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();

  private static putThumb(key: string, pixelMap: image.PixelMap): void {
    const existing = DbFileService.thumbCache.get(key);
    if (existing !== undefined && existing !== pixelMap) {
      existing.release();
    }
    DbFileService.thumbCache.set(key, pixelMap);
    if (DbFileService.thumbCache.size <= DB_THUMB_CACHE_LIMIT) {
      return;
    }
    const keys: string[] = [];
    DbFileService.thumbCache.forEach((_value: image.PixelMap, mapKey: string) => {
      keys.push(mapKey);
    });
    let removeCount = DbFileService.thumbCache.size - DB_THUMB_CACHE_LIMIT;
    for (let i = 0; i < keys.length && removeCount > 0; i++) {
      const old = DbFileService.thumbCache.get(keys[i]);
      DbFileService.thumbCache.delete(keys[i]);
      if (old !== undefined) {
        old.release();
      }
      removeCount -= 1;
    }
  }

  private static async fetchBytes(
    serverUrl: string,
    terminalId: string,
    token: string,
    url: string,
    maxBytes: number
  ): Promise<ArrayBuffer | undefined> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: dbAuthHeaders(terminalId, token),
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 60000
      };
      const response = await client.request(serverUrl + url, options);
      const status = Number(response.responseCode);
      if (status !== 200) {
        return undefined;
      }
      const data = response.result;
      if (!(data instanceof ArrayBuffer)) {
        return undefined;
      }
      if (data.byteLength <= 0 || data.byteLength > maxBytes) {
        return undefined;
      }
      return data;
    } catch (err) {
      return undefined;
    } finally {
      client.destroy();
    }
  }

  /// 流式下载到缓存（用系统下载任务写文件，避免把整个附件读进内存）。
  private static async downloadToCache(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef,
    prefix: string
  ): Promise<string> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return '';
    }
    const fileName = dbSafeFileName(file.name ?? 'file', 'file');
    const targetPath = context.cacheDir + '/' + prefix + dbNewId() + '_' + fileName;
    const config: request.DownloadConfig = {
      url: serverUrl + url,
      header: dbAuthHeaders(terminalId, token),
      filePath: targetPath,
      enableMetered: true,
      enableRoaming: true,
      description: prefix
    };
    try {
      const task = await request.downloadFile(context, config);
      await new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
        task.on('complete', () => {
          resolve();
        });
        task.on('fail', (err: number) => {
          reject(new Error('下载失败（' + err.toString() + '）'));
        });
      });
      return targetPath;
    } catch (err) {
      try {
        fileIo.unlinkSync(targetPath);
      } catch (cleanupErr) {
        // 清理失败不影响下载结果。
      }
      return '';
    }
  }

  /// 生成聊天文件缩略图：图片直接解码，视频取首帧。
  ///
  /// 服务端只提供带终端凭据的原文件下载，缩略图在本机生成并缓存到内存。
  static async loadThumbnail(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<image.PixelMap | undefined> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return undefined;
    }
    const cached = DbFileService.thumbCache.get(url);
    if (cached !== undefined) {
      return cached;
    }
    const fileName = file.name ?? 'file';
    const contentType = file.contentType ?? '';
    if (dbIsImageFile(contentType, fileName)) {
      const bytes = await DbFileService.fetchBytes(
        serverUrl,
        terminalId,
        token,
        url,
        DB_MAX_THUMB_SOURCE_BYTES
      );
      if (bytes === undefined) {
        return undefined;
      }
      return await DbFileService.decodeImageThumb(url, bytes);
    }
    if (dbIsVideoFile(contentType, fileName)) {
      return await DbFileService.decodeVideoThumb(context, serverUrl, terminalId, token, file, url);
    }
    return undefined;
  }

  /// 加载聊天图片的大图：按原图比例解码，最长边限制在 2560 以内，避免大图撑爆内存。
  static async loadFullImage(
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<image.PixelMap | undefined> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return undefined;
    }
    const bytes = await DbFileService.fetchBytes(
      serverUrl,
      terminalId,
      token,
      url,
      DB_FULL_IMAGE_MAX_BYTES
    );
    if (bytes === undefined) {
      return undefined;
    }
    return await DbFileService.decodeFullImage(bytes);
  }

  private static async decodeFullImage(bytes: ArrayBuffer): Promise<image.PixelMap | undefined> {
    const source = image.createImageSource(bytes);
    try {
      const info = await source.getImageInfo();
      let width = info.size.width;
      let height = info.size.height;
      if (width <= 0 || height <= 0) {
        return undefined;
      }
      if (width > DB_FULL_IMAGE_MAX_EDGE) {
        height = Math.round((height * DB_FULL_IMAGE_MAX_EDGE) / width);
        width = DB_FULL_IMAGE_MAX_EDGE;
      }
      if (height > DB_FULL_IMAGE_MAX_EDGE) {
        width = Math.round((width * DB_FULL_IMAGE_MAX_EDGE) / height);
        height = DB_FULL_IMAGE_MAX_EDGE;
      }
      const options: image.DecodingOptions = {
        desiredSize: { width: width, height: height },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      };
      return await source.createPixelMap(options);
    } catch (err) {
      return undefined;
    } finally {
      await source.release();
    }
  }

  private static async decodeImageThumb(url: string, bytes: ArrayBuffer): Promise<image.PixelMap | undefined> {
    const source = image.createImageSource(bytes);
    try {
      const info = await source.getImageInfo();
      let width = info.size.width;
      let height = info.size.height;
      if (width <= 0 || height <= 0) {
        return undefined;
      }
      if (width > DB_THUMB_MAX_WIDTH) {
        height = Math.round((height * DB_THUMB_MAX_WIDTH) / width);
        width = DB_THUMB_MAX_WIDTH;
      }
      if (height > DB_THUMB_MAX_HEIGHT) {
        width = Math.round((width * DB_THUMB_MAX_HEIGHT) / height);
        height = DB_THUMB_MAX_HEIGHT;
      }
      const options: image.DecodingOptions = {
        desiredSize: { width: width, height: height },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      };
      const pixelMap = await source.createPixelMap(options);
      DbFileService.putThumb(url, pixelMap);
      return pixelMap;
    } catch (err) {
      return undefined;
    } finally {
      await source.release();
    }
  }

  private static async decodeVideoThumb(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef,
    url: string
  ): Promise<image.PixelMap | undefined> {
    const localPath = await DbFileService.downloadToCache(
      context,
      serverUrl,
      terminalId,
      token,
      file,
      'chat_thumb_'
    );
    if (localPath.length === 0) {
      return undefined;
    }
    let generator: media.AVImageGenerator | undefined = undefined;
    let handle: fileIo.File | undefined = undefined;
    try {
      handle = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
      const stat = fileIo.statSync(handle.fd);
      generator = await media.createAVImageGenerator();
      generator.fdSrc = { fd: handle.fd, offset: 0, length: stat.size };
      const param: media.PixelMapParams = { width: DB_THUMB_MAX_WIDTH };
      const pixelMap = await generator.fetchFrameByTime(
        0,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_NEXT_SYNC,
        param
      );
      DbFileService.putThumb(url, pixelMap);
      return pixelMap;
    } catch (err) {
      return undefined;
    } finally {
      if (generator !== undefined) {
        try {
          await generator.release();
        } catch (err) {
          // 释放失败不影响缩略图展示。
        }
      }
      if (handle !== undefined) {
        fileIo.closeSync(handle);
      }
      try {
        fileIo.unlinkSync(localPath);
      } catch (err) {
        // 缓存清理失败不影响缩略图结果。
      }
    }
  }

  /// 选择文件、拷贝到缓存并上传到聊天室。
  ///
  /// 上传成功与否以服务端广播的文件消息为准；这里只负责把 multipart 请求送出去。
  static async pickAndUpload(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    room: string,
    onProgress: (sent: number, total: number) => void
  ): Promise<DbUploadOutcome> {
    let pickedUri = '';
    try {
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.select(options);
      if (uris.length === 0) {
        return DbFileService.canceledOutcome();
      }
      pickedUri = uris[0];
    } catch (err) {
      return DbFileService.errorOutcome(err);
    }
    return await DbFileService.uploadUri(context, serverUrl, terminalId, token, room, pickedUri, onProgress);
  }

  /// 从系统图库选择一张图片或一段视频并上传。
  static async pickMediaAndUpload(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    room: string,
    onProgress: (sent: number, total: number) => void
  ): Promise<DbUploadOutcome> {
    let pickedUri = '';
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
      options.maxSelectNumber = 1;
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const result = await photoPicker.select(options);
      if (result.photoUris.length === 0) {
        return DbFileService.canceledOutcome();
      }
      pickedUri = result.photoUris[0];
    } catch (err) {
      return DbFileService.errorOutcome(err);
    }
    return await DbFileService.uploadUri(context, serverUrl, terminalId, token, room, pickedUri, onProgress);
  }

  private static canceledOutcome(): DbUploadOutcome {
    const outcome = new DbUploadOutcome();
    outcome.canceled = true;
    return outcome;
  }

  private static errorOutcome(err: Object): DbUploadOutcome {
    const outcome = new DbUploadOutcome();
    const error = err as BusinessError;
    outcome.error = error.message;
    return outcome;
  }

  private static async uploadUri(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    room: string,
    pickedUri: string,
    onProgress: (sent: number, total: number) => void
  ): Promise<DbUploadOutcome> {
    const outcome = new DbUploadOutcome();
    const fileName = dbFileNameFromUri(pickedUri, 'file');
    const cacheName = 'chat_' + dbNewId() + '_' + dbSafeFileName(fileName, 'file');
    const targetPath = context.cacheDir + '/' + cacheName;
    outcome.fileName = fileName;

    try {
      const source = fileIo.openSync(pickedUri, fileIo.OpenMode.READ_ONLY);
      try {
        const stat = fileIo.statSync(source.fd);
        if (stat.size > DB_MAX_UPLOAD_BYTES) {
          outcome.error = '文件超过 90 MB 上限';
          return outcome;
        }
        outcome.fileSize = stat.size;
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
      const error = err as BusinessError;
      outcome.error = '读取文件失败：' + error.message;
      return outcome;
    }

    try {
      const config: request.UploadConfig = {
        url: serverUrl + '/files',
        header: dbAuthHeaders(terminalId, token),
        method: 'POST',
        files: [
          {
            filename: fileName,
            name: 'file',
            uri: 'internal://cache/' + cacheName,
            type: dbMimeForName(fileName)
          }
        ],
        data: [
          {
            name: 'room',
            value: room
          }
        ]
      };
      const task = await request.uploadFile(context, config);
      const statusCode = await new Promise<number>((resolve: (code: number) => void,
        reject: (error: Error) => void) => {
        task.on('progress', (uploadedSize: number, totalSize: number) => {
          onProgress(uploadedSize, totalSize);
        });
        task.on('complete', (states: Array<request.TaskState>) => {
          let code = 200;
          if (states.length > 0) {
            code = states[0].responseCode;
          }
          resolve(code);
        });
        task.on('fail', (states: Array<request.TaskState>) => {
          let message = '上传失败';
          if (states.length > 0 && states[0].message.length > 0) {
            message = states[0].message;
          }
          reject(new Error(message));
        });
      });
      if (statusCode >= 200 && statusCode < 300) {
        outcome.ok = true;
      } else {
        outcome.error = '上传失败（HTTP ' + statusCode.toString() + '）';
      }
    } catch (err) {
      const error = err as BusinessError;
      outcome.error = error.message;
    } finally {
      try {
        fileIo.unlinkSync(targetPath);
      } catch (err) {
        // 缓存清理失败不影响上传结果。
      }
    }
    return outcome;
  }

  /// 保存聊天图片到系统相册。
  ///
  /// 必须在安全控件 SaveButton 的点击回调中调用：先借临时授权创建媒体资源并拿到文件句柄，
  /// 再下载原图写入，避免长时间下载导致授权过期。
  static async saveImageToGallery(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<string> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return '文件地址缺失';
    }
    const extension = dbImageExtension(file.name ?? 'image');
    let target: fileIo.File | undefined = undefined;
    try {
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      const assetUri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, extension);
      target = fileIo.openSync(assetUri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
    } catch (err) {
      const error = err as BusinessError;
      return '无法写入相册：' + error.message;
    }
    try {
      const localPath = await DbFileService.downloadToCache(
        context,
        serverUrl,
        terminalId,
        token,
        file,
        'chat_save_'
      );
      if (localPath.length === 0) {
        return '下载失败';
      }
      let source: fileIo.File | undefined = undefined;
      try {
        source = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
        fileIo.copyFileSync(source.fd, target.fd);
      } catch (err) {
        const error = err as BusinessError;
        return '写入相册失败：' + error.message;
      } finally {
        if (source !== undefined) {
          fileIo.closeSync(source);
        }
        try {
          fileIo.unlinkSync(localPath);
        } catch (err) {
          // 缓存清理失败不影响保存结果。
        }
      }
      return '';
    } finally {
      if (target !== undefined) {
        fileIo.closeSync(target);
      }
    }
  }

  /// 下载聊天文件，并弹出系统保存框让用户选择保存位置。
  static async saveToUserPick(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<string> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return '文件地址缺失';
    }
    const fileName = dbSafeFileName(file.name ?? 'file', 'file');
    const localPath = await DbFileService.downloadToCache(
      context,
      serverUrl,
      terminalId,
      token,
      file,
      'chat_save_'
    );
    if (localPath.length === 0) {
      return '下载失败';
    }
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.save(options);
      if (uris.length === 0) {
        return '';
      }
      let source: fileIo.File | undefined = undefined;
      let target: fileIo.File | undefined = undefined;
      try {
        source = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
        target = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE);
        fileIo.copyFileSync(source.fd, target.fd);
      } catch (err) {
        const error = err as BusinessError;
        return '保存失败：' + error.message;
      } finally {
        if (source !== undefined) {
          fileIo.closeSync(source);
        }
        if (target !== undefined) {
          fileIo.closeSync(target);
        }
      }
      return '';
    } catch (err) {
      const error = err as BusinessError;
      return '保存失败：' + error.message;
    } finally {
      try {
        fileIo.unlinkSync(localPath);
      } catch (err) {
        // 缓存清理失败不影响保存结果。
      }
    }
  }

  /// 下载视频到缓存并返回可直接给 Video 组件播放的 URI。
  static async preparePlayback(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<string> {
    const localPath = await DbFileService.downloadToCache(
      context,
      serverUrl,
      terminalId,
      token,
      file,
      'chat_play_'
    );
    if (localPath.length === 0) {
      return '';
    }
    return fileUri.getUriFromPath(localPath);
  }

  /// 下载聊天文件到缓存并用系统预览打开。
  static async downloadAndPreview(
    context: common.Context,
    serverUrl: string,
    terminalId: string,
    token: string,
    file: DbFileRef
  ): Promise<string> {
    const url = file.url ?? '';
    if (url.length === 0) {
      return '文件地址缺失';
    }
    const fileName = dbSafeFileName(file.name ?? 'file', 'file');
    const targetPath = await DbFileService.downloadToCache(
      context,
      serverUrl,
      terminalId,
      token,
      file,
      'chat_dl_'
    );
    if (targetPath.length === 0) {
      return '下载失败';
    }

    try {
      const info: filePreview.PreviewInfo = {
        title: fileName,
        uri: fileUri.getUriFromPath(targetPath),
        mimeType: (file.contentType ?? '').length > 0 ? (file.contentType ?? '') : dbMimeForName(fileName)
      };
      await filePreview.openPreview(context, info);
      return '';
    } catch (err) {
      const error = err as BusinessError;
      return '无法打开文件：' + error.message;
    }
  }

  private static async decodeLocalPixelMap(
    path: string,
    maxEdge: number
  ): Promise<image.PixelMap | undefined> {
    let file: fileIo.File | undefined = undefined;
    try {
      file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      const source = image.createImageSource(file.fd);
      try {
        const info = await source.getImageInfo();
        let width = info.size.width;
        let height = info.size.height;
        if (width <= 0 || height <= 0) {
          return undefined;
        }
        if (width > maxEdge) {
          height = Math.round((height * maxEdge) / width);
          width = maxEdge;
        }
        if (height > maxEdge) {
          width = Math.round((width * maxEdge) / height);
          height = maxEdge;
        }
        const options: image.DecodingOptions = {
          desiredSize: { width: width, height: height },
          desiredPixelFormat: image.PixelMapFormat.RGBA_8888
        };
        return await source.createPixelMap(options);
      } finally {
        await source.release();
      }
    } catch (err) {
      return undefined;
    } finally {
      if (file !== undefined) {
        fileIo.closeSync(file);
      }
    }
  }

  /// 从应用沙箱本地路径加载图片：thumb=true 生成缩略图并缓存，false 按大图上限解码。
  static async loadLocalImage(path: string, thumb: boolean): Promise<image.PixelMap | undefined> {
    if (path.length === 0) {
      return undefined;
    }
    const cacheKey = 'local:' + path;
    if (thumb) {
      const cached = DbFileService.thumbCache.get(cacheKey);
      if (cached !== undefined) {
        return cached;
      }
    }
    const pixelMap = await DbFileService.decodeLocalPixelMap(
      path,
      thumb ? DB_THUMB_MAX_WIDTH : DB_FULL_IMAGE_MAX_EDGE
    );
    if (pixelMap === undefined) {
      return undefined;
    }
    if (thumb) {
      DbFileService.putThumb(cacheKey, pixelMap);
    }
    return pixelMap;
  }

  /// 把沙箱本地文件保存到用户选择的位置。
  static async saveLocalFileToUserPick(
    context: common.Context,
    localPath: string,
    fileName: string
  ): Promise<string> {
    const safeName = dbSafeFileName(fileName, 'file');
    try {
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [safeName];
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.save(options);
      if (uris.length === 0) {
        return '';
      }
      let source: fileIo.File | undefined = undefined;
      let target: fileIo.File | undefined = undefined;
      try {
        source = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
        target = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE);
        fileIo.copyFileSync(source.fd, target.fd);
      } catch (err) {
        return '保存失败：' + ('' + err);
      } finally {
        if (source !== undefined) {
          fileIo.closeSync(source);
        }
        if (target !== undefined) {
          fileIo.closeSync(target);
        }
      }
      return '';
    } catch (err) {
      return '保存失败：' + ('' + err);
    }
  }

  /// 把沙箱本地图片写入系统相册。
  static async saveLocalImageToGallery(
    context: common.Context,
    localPath: string,
    fileName: string
  ): Promise<string> {
    const extension = dbImageExtension(fileName);
    let target: fileIo.File | undefined = undefined;
    try {
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      const assetUri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, extension);
      target = fileIo.openSync(assetUri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
    } catch (err) {
      return '无法写入相册：' + ('' + err);
    }
    try {
      let source: fileIo.File | undefined = undefined;
      try {
        source = fileIo.openSync(localPath, fileIo.OpenMode.READ_ONLY);
        fileIo.copyFileSync(source.fd, target.fd);
      } catch (err) {
        return '写入相册失败：' + ('' + err);
      } finally {
        if (source !== undefined) {
          fileIo.closeSync(source);
        }
      }
      return '';
    } finally {
      if (target !== undefined) {
        fileIo.closeSync(target);
      }
    }
  }

  /// 用系统预览打开沙箱本地文件。
  static async openLocalFilePreview(
    context: common.Context,
    localPath: string,
    fileName: string,
    contentType: string
  ): Promise<string> {
    try {
      const info: filePreview.PreviewInfo = {
        title: fileName.length > 0 ? fileName : 'file',
        uri: fileUri.getUriFromPath(localPath),
        mimeType: contentType.length > 0 ? contentType : dbMimeForName(fileName)
      };
      await filePreview.openPreview(context, info);
      return '';
    } catch (err) {
      return '无法打开文件：' + ('' + err);
    }
  }

  static localPlaybackUri(localPath: string): string {
    return fileUri.getUriFromPath(localPath);
  }
}
