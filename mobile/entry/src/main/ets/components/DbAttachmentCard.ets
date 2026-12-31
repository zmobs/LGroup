import { image } from '@kit.ImageKit';
import {
  dbFileKindLabel,
  dbIsImageFile,
  dbIsMediaFile,
  dbIsVideoFile
} from '../common/DbFormat';
import {
  DB_COLOR_CARD,
  DB_COLOR_MUTED,
  DB_COLOR_ON_PRIMARY,
  DB_COLOR_OUTLINE,
  DB_COLOR_PRIMARY,
  DB_COLOR_PRIMARY_CONTAINER,
  DB_COLOR_SURFACE_CONTAINER,
  DB_COLOR_TEXT,
  DB_RADIUS_CARD,
  DB_RADIUS_MD,
  DB_RADIUS_PILL,
  DB_SPACE_MD,
  DB_SPACE_SM,
  DB_SPACE_XS,
  DB_TEXT_BODY,
  DB_TEXT_BODY_LARGE,
  DB_TEXT_CAPTION
} from '../common/DbTheme';
import { DbFileRef } from '../common/DbTypes';
import { DbFileService } from '../net/DbFiles';

const DB_ATTACHMENT_PREVIEW_WIDTH: number = 220;
const DB_ATTACHMENT_PREVIEW_HEIGHT: number = 150;

@Component
export struct DbAttachmentCard {
  @Prop fileName: string;
  @Prop fileSizeText: string;
  @Prop fileType: string;
  @Prop fileUrl: string;
  @Prop mine: boolean;
  @Prop @Watch('onLocalPathChanged') localPath: string = '';
  @Prop hubMode: boolean = false;
  @Prop stateText: string = '';
  serverUrl: string = '';
  terminalId: string = '';
  terminalToken: string = '';
  onOpen: () => void = () => {
  };
  onSaveFile: () => void = () => {
  };

  @State thumb: image.PixelMap | undefined = undefined;
  @State thumbFailed: boolean = false;

  aboutToAppear(): void {
    this.loadThumbnail();
  }

  onLocalPathChanged(_propName: string): void {
    this.thumb = undefined;
    this.thumbFailed = false;
    this.loadThumbnail();
  }

  private isMedia(): boolean {
    return dbIsMediaFile(this.fileType, this.fileName);
  }

  private isVideo(): boolean {
    return dbIsVideoFile(this.fileType, this.fileName);
  }

  private isImage(): boolean {
    return dbIsImageFile(this.fileType, this.fileName);
  }

  private loadThumbnail(): void {
    if (!this.isMedia()) {
      return;
    }
    if (this.hubMode) {
      if (this.localPath.length === 0) {
        return;
      }
      DbFileService.loadLocalImage(this.localPath, true).then((pixelMap: image.PixelMap | undefined) => {
        if (pixelMap === undefined) {
          this.thumbFailed = true;
        } else {
          this.thumb = pixelMap;
        }
      }).catch(() => {
        this.thumbFailed = true;
      });
      return;
    }
    if (this.fileUrl.length === 0) {
      return;
    }
    const context = this.getUIContext().getHostContext();
    if (context === undefined) {
      this.thumbFailed = true;
      return;
    }
    const file: DbFileRef = {
      name: this.fileName,
      url: this.fileUrl,
      contentType: this.fileType
    };
    DbFileService.loadThumbnail(
      context,
      this.serverUrl,
      this.terminalId,
      this.terminalToken,
      file
    ).then((pixelMap: image.PixelMap | undefined) => {
      if (pixelMap === undefined) {
        this.thumbFailed = true;
      } else {
        this.thumb = pixelMap;
      }
    }).catch(() => {
      this.thumbFailed = true;
    });
  }

  private thumbSource(): image.PixelMap | Resource {
    if (this.thumb !== undefined) {
      return this.thumb;
    }
    return $r('app.media.app_icon');
  }

  private primaryTextColor(): string {
    return this.mine ? DB_COLOR_ON_PRIMARY : DB_COLOR_TEXT;
  }

  private secondaryTextColor(): string {
    return this.mine ? DB_COLOR_PRIMARY_CONTAINER : DB_COLOR_MUTED;
  }

  private openHint(): string {
    if (this.hubMode && this.localPath.length === 0) {
      return this.stateText.length > 0 ? this.stateText : '点击下载';
    }
    if (this.isImage()) {
      return '点击查看大图';
    }
    if (this.isVideo()) {
      return '点击播放';
    }
    return '点击打开';
  }

  @Builder
  MediaPlaceholder(): void {
    Column({ space: DB_SPACE_XS }) {
      Row({ space: DB_SPACE_SM }) {
        Text(this.isVideo() ? '▶' : '▣')
          .fontSize(DB_TEXT_BODY_LARGE)
          .fontColor(this.secondaryTextColor())
        Text(dbFileKindLabel(this.fileType, this.fileName))
          .fontSize(DB_TEXT_BODY)
          .fontColor(this.secondaryTextColor())
      }
      .alignItems(VerticalAlign.Center)
        Text(this.thumbFailed ? '缩略图不可用，点击打开原文件' :
          (this.stateText.length > 0 ? this.stateText : '正在生成缩略图…'))
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(this.secondaryTextColor())
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(DB_COLOR_SURFACE_CONTAINER)
  }

  @Builder
  MediaPreview(): void {
    Stack({ alignContent: Alignment.Center }) {
      if (this.thumb !== undefined) {
        Image(this.thumbSource())
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
      } else {
        this.MediaPlaceholder()
      }
      if (this.isVideo()) {
        Row() {
          Text('▶')
            .fontSize(DB_TEXT_BODY_LARGE)
            .fontColor(DB_COLOR_ON_PRIMARY)
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#66000000')
        .borderRadius(DB_RADIUS_PILL)
      }
    }
    .width(DB_ATTACHMENT_PREVIEW_WIDTH)
    .height(DB_ATTACHMENT_PREVIEW_HEIGHT)
    .borderRadius(DB_RADIUS_MD)
    .clip(true)
  }

  @Builder
  CardMenu(): void {
    Menu() {
      MenuItem({ content: '打开' })
        .onClick(() => {
          this.onOpen();
        })
      MenuItem({ content: '保存到本地' })
        .onClick(() => {
          this.onSaveFile();
        })
    }
  }

  build() {
    Column({ space: DB_SPACE_XS }) {
      if (this.isMedia()) {
        this.MediaPreview()
      } else {
        Row({ space: DB_SPACE_SM }) {
          Text('▤')
            .fontSize(DB_TEXT_BODY_LARGE)
            .fontColor(this.secondaryTextColor())
          Text(dbFileKindLabel(this.fileType, this.fileName))
            .fontSize(DB_TEXT_CAPTION)
            .fontColor(this.secondaryTextColor())
          Text(this.fileSizeText)
            .fontSize(DB_TEXT_CAPTION)
            .fontColor(this.secondaryTextColor())
        }
        .alignItems(VerticalAlign.Center)
      }
      Text(this.fileName.length > 0 ? this.fileName : '未命名文件')
        .fontSize(DB_TEXT_BODY_LARGE)
        .fontColor(this.primaryTextColor())
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: DB_SPACE_SM }) {
        Text(this.fileSizeText)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(this.secondaryTextColor())
        Text(this.openHint())
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(this.secondaryTextColor())
        Text('长按保存')
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(this.secondaryTextColor())
      }
      .alignItems(VerticalAlign.Center)
    }
    .alignItems(HorizontalAlign.Start)
    .padding(DB_SPACE_MD)
    .backgroundColor(this.mine ? DB_COLOR_PRIMARY : DB_COLOR_CARD)
    .borderRadius(DB_RADIUS_CARD)
    .border({ width: 1, color: this.mine ? DB_COLOR_PRIMARY : DB_COLOR_OUTLINE })
    .constraintSize({ maxWidth: '76%' })
    .onClick(() => {
      this.onOpen();
    })
    .bindContextMenu(this.CardMenu(), ResponseType.LongPress)
  }
}
