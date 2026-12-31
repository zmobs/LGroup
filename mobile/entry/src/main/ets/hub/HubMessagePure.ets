import {
  DbConfirm,
  DbInteraction,
  DbInteractionOption,
  DbMessage
} from '../common/DbTypes';

/**
 * Hub 消息卡片投影纯逻辑：兼容 HubMessage.toJson 的 confirm/meta/progress 形状
 * 与旧云端扁平字段，供 UI 层直接消费、本地测试直接引用。
 */

export function hubConfirmOf(message: DbMessage): DbConfirm | undefined {
  if (message.confirm !== undefined) {
    return message.confirm;
  }
  const meta = message.meta;
  if (meta !== undefined && meta.confirm !== undefined) {
    return meta.confirm;
  }
  return undefined;
}

export function hubNormalizeConfirmStatus(raw: string): string {
  const status = raw.trim().toLowerCase();
  if (status === 'approved') {
    return 'approved';
  }
  if (status === 'rejected' || status === 'denied') {
    return 'rejected';
  }
  if (status === 'expired') {
    return 'expired';
  }
  if (status === 'pending' || status.length === 0) {
    return 'pending';
  }
  return status;
}

export function hubConfirmIdOf(message: DbMessage): string {
  const meta = message.meta;
  if (meta !== undefined) {
    const id = (meta.confirmationId ?? '').trim();
    if (id.length > 0) {
      return id;
    }
  }
  const confirm = hubConfirmOf(message);
  const nestedId = (confirm !== undefined ? (confirm.confirmationId ?? '') : '').trim();
  if (nestedId.length > 0) {
    return nestedId;
  }
  return message.id ?? '';
}

export function hubConfirmBotIdOf(message: DbMessage): string {
  const meta = message.meta;
  if (meta === undefined) {
    return '';
  }
  return (meta.botId ?? '').trim();
}

export function hubConfirmTaskIdOf(message: DbMessage): string {
  const meta = message.meta;
  if (meta === undefined) {
    return '';
  }
  return (meta.taskId ?? '').trim();
}

export function hubProgressStatusLabel(status: string): string {
  const value = status.trim().toLowerCase();
  if (value === 'success') {
    return '执行完成';
  }
  if (value === 'failed') {
    return '执行失败';
  }
  if (value === 'timeout') {
    return '执行超时';
  }
  if (value === 'canceled') {
    return '已取消';
  }
  if (value === 'expired') {
    return '已过期';
  }
  if (value === 'rejected') {
    return '已拒绝';
  }
  if (value === 'pending_approval') {
    return '待审批';
  }
  if (value === 'dispatched') {
    return '已派发';
  }
  if (value === 'running') {
    return '执行中';
  }
  return value.length > 0 ? value : '执行中';
}

export function hubProgressStatusTone(status: string): string {
  const value = status.trim().toLowerCase();
  if (value === 'success') {
    return 'success';
  }
  if (value === 'failed' || value === 'timeout' || value === 'rejected') {
    return 'danger';
  }
  if (value === 'canceled' || value === 'expired' || value === 'pending_approval') {
    return 'warning';
  }
  return 'active';
}

export function hubProgressIsTerminal(status: string): boolean {
  const value = status.trim().toLowerCase();
  return value === 'success' || value === 'failed' || value === 'timeout' ||
    value === 'canceled' || value === 'expired' || value === 'rejected';
}

export function hubProgressPhaseLabel(phase: string): string {
  const value = phase.trim().toLowerCase();
  if (value === 'thinking') {
    return '思考中';
  }
  if (value === 'tool_call') {
    return '调用工具';
  }
  if (value === 'working') {
    return '执行中';
  }
  if (value === 'waiting_approval') {
    return '等待审批';
  }
  if (value === 'waiting_input') {
    return '等待输入';
  }
  if (value === 'completed') {
    return '已完成';
  }
  return phase.trim();
}

export function hubInteractionOf(message: DbMessage): DbInteraction | undefined {
  return message.interaction;
}

export function hubInteractionIdOf(interaction: DbInteraction | undefined): string {
  if (interaction === undefined) {
    return '';
  }
  return (interaction.interactionId ?? '').trim();
}

export function hubInteractionTaskIdOf(message: DbMessage): string {
  const interaction = message.interaction;
  if (interaction !== undefined) {
    const taskId = (interaction.taskId ?? '').trim();
    if (taskId.length > 0) {
      return taskId;
    }
  }
  const meta = message.meta;
  if (meta !== undefined) {
    return (meta.taskId ?? '').trim();
  }
  return '';
}

export function hubNormalizeInteractionStatus(raw: string): string {
  const status = raw.trim().toLowerCase();
  if (status === 'pending' || status.length === 0) {
    return 'pending';
  }
  if (status === 'answered' || status === 'rejected' || status === 'expired' ||
    status === 'canceled') {
    return status;
  }
  return status;
}

export function hubInteractionKindLabel(kind: string): string {
  return kind.trim().toLowerCase() === 'permission' ? '权限请求' : '应用提问';
}

export function hubInteractionStatusLabel(status: string, expired: boolean): string {
  const normalized = hubNormalizeInteractionStatus(status);
  if (normalized === 'pending' && expired) {
    return '已过期';
  }
  if (normalized === 'pending') {
    return '待回答';
  }
  if (normalized === 'answered') {
    return '已回答';
  }
  if (normalized === 'rejected') {
    return '已拒绝';
  }
  if (normalized === 'expired') {
    return '已过期';
  }
  if (normalized === 'canceled') {
    return '已取消';
  }
  return normalized;
}

export function hubInteractionIsExpired(interaction: DbInteraction, nowMs: number): boolean {
  const expiresAt = interaction.expiresAt ?? 0;
  return hubNormalizeInteractionStatus(interaction.status ?? '') === 'pending' &&
    expiresAt > 0 && expiresAt < nowMs;
}

export function hubInteractionOptions(interaction: DbInteraction): DbInteractionOption[] {
  const raw = interaction.options;
  const options: DbInteractionOption[] = [];
  if (raw === undefined) {
    return options;
  }
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i];
    if (typeof item === 'string') {
      const text = item.trim();
      if (text.length > 0) {
        options.push({ 'id': text, 'label': text });
      }
      continue;
    }
    const parsed = item as DbInteractionOption;
    const id = (parsed.id ?? '').trim();
    const label = (parsed.label ?? '').trim();
    if (id.length === 0 && label.length === 0) {
      continue;
    }
    options.push({
      'id': id.length > 0 ? id : label,
      'label': label.length > 0 ? label : id,
      'risk': (parsed.risk ?? '').trim()
    });
  }
  return options;
}

export function hubInteractionAllowFreeText(interaction: DbInteraction): boolean {
  if (interaction.allowFreeText === true) {
    return true;
  }
  const kind = (interaction.kind ?? 'question').trim().toLowerCase();
  return kind !== 'permission' && hubInteractionOptions(interaction).length === 0;
}

export function hubConfirmStatusLabel(status: string): string {
  const normalized = hubNormalizeConfirmStatus(status);
  if (normalized === 'approved') {
    return '已确认';
  }
  if (normalized === 'rejected') {
    return '已拒绝';
  }
  if (normalized === 'expired') {
    return '已过期';
  }
  if (normalized === 'submitting') {
    return '已提交，等待主终端确认';
  }
  return '待确认';
}
