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

export interface HubInteractionResolution {
  interactionId: string;
  status: string;
  answer: string;
  answeredBy: string;
  answeredAt: number;
  interaction?: DbInteraction;
}

/**
 * 将 Hub 直接回包 interaction_resolved（或广播 message_update）投影到消息交互摘要。
 * 保留已有字段，只覆盖状态/答案/回答者/时间；不修改原对象。
 */
export function hubApplyInteractionResolution(
  message: DbMessage,
  resolution: HubInteractionResolution
): DbMessage {
  const updated: DbMessage = {
    'id': message.id,
    'room': message.room,
    'from': message.from,
    'kind': message.kind,
    'text': message.text,
    'createdAt': message.createdAt,
    'updatedAt': message.updatedAt ?? resolution.answeredAt,
    'seq': message.seq,
    'topicId': message.topicId,
    'recalled': message.recalled,
    'confirm': message.confirm,
    'file': message.file,
    'card': message.card,
    'progress': message.progress,
    'meta': message.meta,
    'attachments': message.attachments,
    'rev': message.rev
  };
  const base = message.interaction;
  const resolved = resolution.interaction;
  const resolvedId = (resolution.interactionId ?? '').trim().length > 0
    ? resolution.interactionId.trim()
    : (resolved !== undefined ? (resolved.interactionId ?? '').trim() : '');
  const status = hubNormalizeInteractionStatus(
    resolution.status.length > 0
      ? resolution.status
      : (resolved !== undefined ? (resolved.status ?? '') : (base !== undefined ? (base.status ?? '') : ''))
  );
  const answer = resolution.answer.length > 0
    ? resolution.answer
    : (resolved !== undefined && (resolved.answer ?? '').length > 0
      ? (resolved.answer ?? '')
      : (base !== undefined ? (base.answer ?? '') : ''));
  const answeredBy = resolution.answeredBy.trim().length > 0
    ? resolution.answeredBy.trim()
    : (resolved !== undefined && (resolved.answeredBy ?? '').trim().length > 0
      ? (resolved.answeredBy ?? '').trim()
      : (base !== undefined ? (base.answeredBy ?? '').trim() : ''));
  const answeredAt = resolution.answeredAt > 0
    ? resolution.answeredAt
    : (resolved !== undefined && (resolved.answeredAt ?? 0) > 0
      ? (resolved.answeredAt ?? 0)
      : (base !== undefined ? (base.answeredAt ?? 0) : 0));
  const nextInteraction: DbInteraction = {
    'interactionId': resolvedId.length > 0
      ? resolvedId
      : (base !== undefined ? (base.interactionId ?? '') : ''),
    'taskId': resolved !== undefined
      ? (resolved.taskId ?? '')
      : (base !== undefined ? (base.taskId ?? '') : ''),
    'kind': resolved !== undefined
      ? (resolved.kind ?? '')
      : (base !== undefined ? (base.kind ?? '') : ''),
    'prompt': resolved !== undefined
      ? (resolved.prompt ?? '')
      : (base !== undefined ? (base.prompt ?? '') : ''),
    'status': status,
    'answer': answer,
    'answeredBy': answeredBy,
    'answeredAt': answeredAt,
    'expiresAt': resolved !== undefined && (resolved.expiresAt ?? 0) > 0
      ? (resolved.expiresAt ?? 0)
      : (base !== undefined ? (base.expiresAt ?? 0) : 0),
    'multiSelect': resolved !== undefined && resolved.multiSelect === true
      ? true
      : (base !== undefined && base.multiSelect === true),
    'allowFreeText': resolved !== undefined && resolved.allowFreeText === true
      ? true
      : (base !== undefined && base.allowFreeText === true),
    'options': resolved !== undefined && resolved.options !== undefined
      ? resolved.options
      : (base !== undefined ? base.options : undefined),
    'details': resolved !== undefined && resolved.details !== undefined
      ? resolved.details
      : (base !== undefined ? base.details : undefined)
  };
  updated.interaction = nextInteraction;
  return updated;
}

/** hub_error code → 面向手机用户的错误提示；保留原始 message 便于诊断。 */
export function hubHubErrorText(code: string, rawMessage: string): string {
  const normalized = code.trim().toLowerCase();
  let label = '请求处理失败';
  if (normalized === 'not_found') {
    label = '目标不存在或已失效';
  } else if (normalized === 'invalid_args') {
    label = '请求参数无效';
  } else if (normalized === 'bad_frame') {
    label = '主终端无法处理该请求';
  } else if (normalized === 'auth_failed') {
    label = '认证失败';
  } else if (normalized === 'untrusted_peer') {
    label = '设备未受信任';
  } else if (normalized === 'protocol_version') {
    label = '协议版本不兼容';
  }
  const detail = rawMessage.trim();
  if (detail.length > 0) {
    return '主终端返回错误（' + label + '）：' + detail;
  }
  return '主终端返回错误（' + label + (normalized.length > 0 ? '：' + normalized : '') + '）';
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
