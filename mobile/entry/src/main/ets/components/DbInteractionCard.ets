import { DbInteractionOption } from '../common/DbTypes';
import {
  DB_COLOR_CARD,
  DB_COLOR_DANGER,
  DB_COLOR_MUTED,
  DB_COLOR_ON_PRIMARY,
  DB_COLOR_OUTLINE,
  DB_COLOR_PRIMARY,
  DB_COLOR_SURFACE_CONTAINER,
  DB_COLOR_SURFACE_HIGH,
  DB_COLOR_TEXT,
  DB_COLOR_WARNING_TEXT,
  DB_RADIUS_CARD,
  DB_RADIUS_MD,
  DB_TEXT_BODY,
  DB_TEXT_CAPTION,
  DB_TEXT_SMALL,
  DB_TEXT_TITLE,
  DB_SPACE_MD,
  DB_SPACE_SM,
  DB_SPACE_XS
} from '../common/DbTheme';

@Component
export struct DbInteractionCard {
  @Prop kindLabel: string = '应用提问';
  @Prop prompt: string = '';
  @Prop statusLabel: string = '待回答';
  @Prop status: string = 'pending';
  @Prop answer: string = '';
  @Prop responder: string = '';
  @Prop expired: boolean = false;
  @Prop actionable: boolean = false;
  @Prop allowFreeText: boolean = false;
  @Prop multiSelect: boolean = false;
  @Prop submitting: boolean = false;
  @Prop errorText: string = '';
  @Prop retryAnswer: string = '';
  @Prop options: DbInteractionOption[] = [];
  @Prop tool: string = '';
  @Prop command: string = '';
  @Prop pathsText: string = '';
  @Prop diffSummary: string = '';
  onAnswer: (answer: string) => void = () => {
  };
  onRetry: () => void = () => {
  };

  @State draft: string = '';
  @State selectedIds: string[] = [];

  private isSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  private toggleSelected(id: string): void {
    const next: string[] = [];
    let removed = false;
    for (let i = 0; i < this.selectedIds.length; i++) {
      if (this.selectedIds[i] === id) {
        removed = true;
      } else {
        next.push(this.selectedIds[i]);
      }
    }
    if (!removed) {
      next.push(id);
    }
    this.selectedIds = next;
  }

  private pickOption(option: DbInteractionOption): void {
    if (!this.actionable || this.submitting) {
      return;
    }
    const id = (option.id ?? '').trim().length > 0
      ? (option.id ?? '').trim()
      : (option.label ?? '').trim();
    if (id.length === 0) {
      return;
    }
    if (this.multiSelect) {
      this.toggleSelected(id);
      return;
    }
    this.onAnswer(id);
  }

  private submitMultiSelect(): void {
    if (!this.actionable || this.submitting || this.selectedIds.length === 0) {
      return;
    }
    this.onAnswer(this.selectedIds.join(','));
  }

  private submitFreeText(): void {
    const text = this.draft.trim();
    if (!this.actionable || this.submitting || text.length === 0) {
      return;
    }
    this.onAnswer(text);
  }

  private headerColor(): string {
    if (this.status === 'rejected' || this.status === 'expired' || this.expired) {
      return DB_COLOR_DANGER;
    }
    if (this.status === 'answered') {
      return DB_COLOR_PRIMARY;
    }
    return DB_COLOR_WARNING_TEXT;
  }

  @Builder
  DetailsBlock(): void {
    Column({ space: DB_SPACE_XS }) {
      if (this.tool.length > 0) {
        Text('工具：' + this.tool)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
          .copyOption(CopyOptions.LocalDevice)
      }
      if (this.command.length > 0) {
        Text('命令：' + this.command)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
          .copyOption(CopyOptions.LocalDevice)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.pathsText.length > 0) {
        Text('路径：' + this.pathsText)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
          .copyOption(CopyOptions.LocalDevice)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.diffSummary.length > 0) {
        Text(this.diffSummary)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
          .copyOption(CopyOptions.LocalDevice)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  OptionsBlock(): void {
    Column({ space: DB_SPACE_SM }) {
      ForEach(this.options, (option: DbInteractionOption) => {
        Button(option.label ?? option.id ?? '')
          .height(36)
          .fontSize(DB_TEXT_BODY)
          .fontColor((option.risk ?? '') === 'high'
            ? DB_COLOR_DANGER
            : (this.isSelected(option.id ?? option.label ?? '') ? DB_COLOR_ON_PRIMARY : DB_COLOR_TEXT))
          .backgroundColor(this.isSelected(option.id ?? option.label ?? '')
            ? (this.multiSelect ? DB_COLOR_PRIMARY : DB_COLOR_SURFACE_HIGH)
            : DB_COLOR_SURFACE_HIGH)
          .borderRadius(DB_RADIUS_MD)
          .enabled(this.actionable && !this.submitting)
          .onClick(() => {
            this.pickOption(option);
          })
      }, (option: DbInteractionOption): string => (option.id ?? '') + ':' + (option.label ?? ''))
      if (this.multiSelect && this.actionable && !this.submitting) {
        Button('提交所选回答')
          .height(36)
          .fontSize(DB_TEXT_BODY)
          .backgroundColor(DB_COLOR_PRIMARY)
          .fontColor(DB_COLOR_ON_PRIMARY)
          .borderRadius(DB_RADIUS_MD)
          .enabled(this.selectedIds.length > 0)
          .onClick(() => {
            this.submitMultiSelect();
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  FreeTextBlock(): void {
    Row({ space: DB_SPACE_SM }) {
      TextInput({ text: this.draft, placeholder: '输入回答…' })
        .layoutWeight(1)
        .height(40)
        .fontSize(DB_TEXT_BODY)
        .backgroundColor(DB_COLOR_SURFACE_CONTAINER)
        .borderRadius(DB_RADIUS_MD)
        .enabled(this.actionable && !this.submitting)
        .onChange((value: string) => {
          this.draft = value;
        })
        .onSubmit(() => {
          this.submitFreeText();
        })
      Button('回答')
        .height(40)
        .fontSize(DB_TEXT_SMALL)
        .backgroundColor(DB_COLOR_PRIMARY)
        .fontColor(DB_COLOR_ON_PRIMARY)
        .borderRadius(DB_RADIUS_MD)
        .enabled(this.actionable && !this.submitting && this.draft.trim().length > 0)
        .onClick(() => {
          this.submitFreeText();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column({ space: DB_SPACE_SM }) {
      Row() {
        Text(this.kindLabel)
          .fontSize(DB_TEXT_SMALL)
          .fontWeight(FontWeight.Medium)
          .fontColor(DB_COLOR_TEXT)
          .layoutWeight(1)
        Text(this.statusLabel)
          .fontSize(DB_TEXT_SMALL)
          .fontColor(this.headerColor())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.prompt.length > 0) {
        Text(this.prompt)
          .fontSize(DB_TEXT_TITLE)
          .fontWeight(FontWeight.Medium)
          .fontColor(DB_COLOR_TEXT)
          .copyOption(CopyOptions.LocalDevice)
      }
      if (this.tool.length > 0 || this.command.length > 0 ||
        this.pathsText.length > 0 || this.diffSummary.length > 0) {
        this.DetailsBlock()
      }
      if (this.options.length > 0) {
        this.OptionsBlock()
      }
      if (this.allowFreeText && this.actionable && !this.submitting) {
        this.FreeTextBlock()
      }
      if (this.submitting && this.status === 'pending') {
        Text('已提交，等待主终端确认状态更新')
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
      }
      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_DANGER)
        if (this.actionable && this.retryAnswer.length > 0) {
          Button('重试提交')
            .height(34)
            .fontSize(DB_TEXT_SMALL)
            .backgroundColor(DB_COLOR_PRIMARY)
            .fontColor(DB_COLOR_ON_PRIMARY)
            .borderRadius(DB_RADIUS_MD)
            .enabled(!this.submitting)
            .onClick(() => {
              this.onRetry();
            })
        }
      }
      if (this.status === 'pending' && this.expired) {
        Text('已过期')
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
      }
      if (this.answer.length > 0) {
        Text('回答：' + this.answer)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
          .copyOption(CopyOptions.LocalDevice)
      }
      if (this.responder.length > 0) {
        Text('回答者：' + this.responder)
          .fontSize(DB_TEXT_CAPTION)
          .fontColor(DB_COLOR_MUTED)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding(DB_SPACE_MD)
    .backgroundColor(DB_COLOR_CARD)
    .borderRadius(DB_RADIUS_CARD)
    .border({ width: 1, color: DB_COLOR_OUTLINE })
    .constraintSize({ maxWidth: '92%' })
  }
}
