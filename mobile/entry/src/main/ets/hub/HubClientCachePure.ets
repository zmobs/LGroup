import {
  DbCardField,
  DbConfirm,
  DbFileRef,
  DbInteraction,
  DbInteractionDetails,
  DbInteractionOption,
  DbMessage,
  DbMessageMeta,
  DbProgressEvent,
  DbProgressStep,
  DbTaskCard,
  DbTaskProgress
} from '../common/DbTypes';
import { DbTopic } from './HubTypes';

/**
 * 手机端 Primary Hub 离线只读缓存纯逻辑（不依赖 @kit，供 Hypium 纯逻辑测试引用）。
 *
 * 序列化格式对齐 core/app_kit/lib/services/hub/hub_client_cache.dart：
 * `{schema, hubId, updatedAt, lobbyMessages, topicMessages:{topicId:[...]}, topics}`。
 * 只保存消息/主题最小投影（附件元数据、卡片、交互摘要），不保存任何密钥、token、
 * 设备身份或 Hub 配置凭据。
 */
export const HUB_CLIENT_CACHE_SCHEMA_VERSION: number = 1;
export const HUB_CLIENT_CACHE_MAX_BYTES: number = 2 * 1024 * 1024;
export const HUB_CLIENT_CACHE_TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
export const HUB_CLIENT_CACHE_MAX_LOBBY_MESSAGES: number = 200;
export const HUB_CLIENT_CACHE_MAX_TOPIC_MESSAGES: number = 100;
export const HUB_CLIENT_CACHE_MAX_TOPIC_SCOPES: number = 20;
export const HUB_CLIENT_CACHE_MAX_TOPICS: number = 100;

export interface HubClientCacheTopicScope {
  topicId: string;
  messages: DbMessage[];
}

export interface HubClientCacheSnapshot {
  hubId: string;
  updatedAt: number;
  lobbyMessages: DbMessage[];
  topicMessages: HubClientCacheTopicScope[];
  topics: DbTopic[];
}

interface HubClientCacheRaw {
  schema?: number;
  hubId?: string;
  updatedAt?: number;
  lobbyMessages?: Object;
  topicMessages?: Object;
  topics?: Object;
}

export interface HubClientCachePayload {
  schema: number;
  hubId: string;
  updatedAt: number;
  lobbyMessages: DbMessage[];
  topicMessages: Record<string, DbMessage[]>;
  topics: DbTopic[];
}

function hubCacheUtf8Length(text: string): number {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x80) {
      bytes += 1;
    } else if (code < 0x800) {
      bytes += 2;
    } else if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length) {
      const next = text.charCodeAt(i + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        bytes += 4;
        i += 1;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

export function hubCacheSafeUrl(raw: string): string {
  let value = raw.trim();
  if (value.length === 0) {
    return '';
  }
  const query = value.indexOf('?');
  if (query >= 0) {
    value = value.substring(0, query);
  }
  const hash = value.indexOf('#');
  if (hash >= 0) {
    value = value.substring(0, hash);
  }
  return value;
}

function hubCacheSanitizeFileRef(file: DbFileRef): DbFileRef {
  const clean: DbFileRef = {
    'id': (file.id ?? '').trim(),
    'name': (file.name ?? '').trim(),
    'size': file.size ?? 0,
    'contentType': (file.contentType ?? '').trim(),
    'url': hubCacheSafeUrl(file.url ?? '')
  };
  const sha = (file.sha256 ?? '').trim();
  if (sha.length > 0) {
    clean.sha256 = sha;
  }
  return clean;
}

function hubCacheSanitizeConfirm(confirm: DbConfirm): DbConfirm {
  const clean: DbConfirm = {
    'status': (confirm.status ?? '').trim(),
    'actionLabel': (confirm.actionLabel ?? '').trim(),
    'target': (confirm.target ?? '').trim(),
    'requesterName': (confirm.requesterName ?? '').trim(),
    'botId': (confirm.botId ?? '').trim(),
    'taskId': (confirm.taskId ?? '').trim(),
    'expiresAt': confirm.expiresAt ?? 0,
    'approval': confirm.approval === true,
    'responderName': (confirm.responderName ?? '').trim(),
    'confirmationId': (confirm.confirmationId ?? '').trim(),
    'isApproval': confirm.isApproval === true
  };
  return clean;
}

function hubCacheSanitizeOption(option: DbInteractionOption): DbInteractionOption {
  return {
    'id': (option.id ?? '').trim(),
    'label': (option.label ?? '').trim(),
    'risk': (option.risk ?? '').trim()
  };
}

function hubCacheSanitizeInteraction(interaction: DbInteraction): DbInteraction {
  const clean: DbInteraction = {
    'interactionId': (interaction.interactionId ?? '').trim(),
    'taskId': (interaction.taskId ?? '').trim(),
    'kind': (interaction.kind ?? '').trim(),
    'prompt': interaction.prompt ?? '',
    'status': (interaction.status ?? '').trim(),
    'answer': interaction.answer ?? '',
    'answeredBy': (interaction.answeredBy ?? '').trim(),
    'answeredAt': interaction.answeredAt ?? 0,
    'expiresAt': interaction.expiresAt ?? 0,
    'multiSelect': interaction.multiSelect === true,
    'allowFreeText': interaction.allowFreeText === true
  };
  const rawOptions = interaction.options;
  if (rawOptions !== undefined) {
    const options: Array<string | DbInteractionOption> = [];
    for (let i = 0; i < rawOptions.length; i++) {
      const item = rawOptions[i];
      if (typeof item === 'string') {
        options.push(item);
      } else {
        options.push(hubCacheSanitizeOption(item));
      }
    }
    clean.options = options;
  }
  const rawDetails = interaction.details;
  if (rawDetails !== undefined) {
    const details: DbInteractionDetails = {
      'tool': (rawDetails.tool ?? '').trim(),
      'command': rawDetails.command ?? '',
      'diffSummary': rawDetails.diffSummary ?? ''
    };
    const rawPaths = rawDetails.paths;
    if (rawPaths !== undefined) {
      const paths: string[] = [];
      for (let i = 0; i < rawPaths.length; i++) {
        paths.push(rawPaths[i]);
      }
      details.paths = paths;
    }
    clean.details = details;
  }
  return clean;
}

function hubCacheSanitizeStep(step: DbProgressStep): DbProgressStep {
  return {
    'seq': step.seq ?? 0,
    'taskId': (step.taskId ?? '').trim(),
    'actionId': (step.actionId ?? '').trim(),
    'status': (step.status ?? '').trim(),
    'summary': step.summary ?? '',
    'error': step.error ?? ''
  };
}

function hubCacheSanitizeEvent(event: DbProgressEvent): DbProgressEvent {
  return {
    'seq': event.seq ?? 0,
    'type': (event.type ?? '').trim(),
    'kind': (event.kind ?? '').trim(),
    'text': event.text ?? '',
    'summary': event.summary ?? '',
    'note': event.note ?? '',
    'status': (event.status ?? '').trim(),
    'at': event.at ?? 0
  };
}

function hubCacheSanitizeProgress(progress: DbTaskProgress): DbTaskProgress {
  const clean: DbTaskProgress = {
    'runId': (progress.runId ?? '').trim(),
    'taskId': (progress.taskId ?? '').trim(),
    'actionId': (progress.actionId ?? '').trim(),
    'app': (progress.app ?? '').trim(),
    'label': progress.label ?? '',
    'status': (progress.status ?? '').trim(),
    'runStatus': (progress.runStatus ?? '').trim(),
    'note': progress.note ?? '',
    'phase': (progress.phase ?? '').trim(),
    'at': progress.at ?? 0,
    'text': progress.text ?? ''
  };
  const rawSteps = progress.steps;
  if (rawSteps !== undefined) {
    const steps: DbProgressStep[] = [];
    for (let i = 0; i < rawSteps.length; i++) {
      steps.push(hubCacheSanitizeStep(rawSteps[i]));
    }
    clean.steps = steps;
  }
  const rawEvents = progress.events;
  if (rawEvents !== undefined) {
    const events: DbProgressEvent[] = [];
    for (let i = 0; i < rawEvents.length; i++) {
      events.push(hubCacheSanitizeEvent(rawEvents[i]));
    }
    clean.events = events;
  }
  const rawArtifacts = progress.artifacts;
  if (rawArtifacts !== undefined) {
    const artifacts: DbFileRef[] = [];
    for (let i = 0; i < rawArtifacts.length; i++) {
      artifacts.push(hubCacheSanitizeFileRef(rawArtifacts[i]));
    }
    clean.artifacts = artifacts;
  }
  return clean;
}

function hubCacheSanitizeCard(card: DbTaskCard): DbTaskCard {
  const clean: DbTaskCard = {
    'type': (card.type ?? '').trim(),
    'title': card.title ?? '',
    'subtitle': card.subtitle ?? '',
    'tone': (card.tone ?? '').trim()
  };
  const rawFields = card.fields;
  if (rawFields !== undefined) {
    const fields: DbCardField[] = [];
    for (let i = 0; i < rawFields.length; i++) {
      const field = rawFields[i];
      fields.push({
        'label': field.label ?? '',
        'value': field.value ?? '',
        'mono': field.mono === true
      });
    }
    clean.fields = fields;
  }
  return clean;
}

function hubCacheSanitizeMeta(meta: DbMessageMeta): DbMessageMeta {
  const clean: DbMessageMeta = {
    'isBot': meta.isBot === true,
    'botId': (meta.botId ?? '').trim(),
    'botName': (meta.botName ?? '').trim(),
    'taskId': (meta.taskId ?? '').trim(),
    'runId': (meta.runId ?? '').trim(),
    'confirmationId': (meta.confirmationId ?? '').trim(),
    'card': (meta.card ?? '').trim()
  };
  const confirm = meta.confirm;
  if (confirm !== undefined) {
    clean.confirm = hubCacheSanitizeConfirm(confirm);
  }
  return clean;
}

/** 仅保留消息投影白名单字段，剥离任何未知字段/凭据。 */
export function hubCacheSanitizeMessage(message: DbMessage): DbMessage {
  const clean: DbMessage = {
    'id': (message.id ?? '').trim(),
    'room': (message.room ?? '').trim(),
    'kind': (message.kind ?? 'text').trim(),
    'text': message.text ?? '',
    'createdAt': message.createdAt ?? 0,
    'updatedAt': message.updatedAt ?? 0,
    'seq': message.seq ?? 0,
    'topicId': (message.topicId ?? '').trim(),
    'recalled': message.recalled === true,
    'rev': message.rev ?? 0
  };
  const from = message.from;
  if (from !== undefined) {
    clean.from = {
      'id': (from.id ?? '').trim(),
      'name': (from.name ?? '').trim(),
      'avatar': hubCacheSafeUrl(from.avatar ?? ''),
      'isBot': from.isBot === true
    };
  }
  const file = message.file;
  if (file !== undefined) {
    clean.file = hubCacheSanitizeFileRef(file);
  }
  const confirm = message.confirm;
  if (confirm !== undefined) {
    clean.confirm = hubCacheSanitizeConfirm(confirm);
  }
  const card = message.card;
  if (card !== undefined) {
    clean.card = hubCacheSanitizeCard(card);
  }
  const progress = message.progress;
  if (progress !== undefined) {
    clean.progress = hubCacheSanitizeProgress(progress);
  }
  const meta = message.meta;
  if (meta !== undefined) {
    clean.meta = hubCacheSanitizeMeta(meta);
  }
  const interaction = message.interaction;
  if (interaction !== undefined) {
    clean.interaction = hubCacheSanitizeInteraction(interaction);
  }
  const attachments = message.attachments;
  if (attachments !== undefined) {
    const list: DbFileRef[] = [];
    for (let i = 0; i < attachments.length; i++) {
      list.push(hubCacheSanitizeFileRef(attachments[i]));
    }
    clean.attachments = list;
  }
  return clean;
}

function hubCacheSanitizeTopic(topic: DbTopic): DbTopic {
  const clean: DbTopic = {
    'id': (topic.id ?? '').trim(),
    'room': (topic.room ?? '').trim(),
    'name': topic.name ?? '',
    'nameSource': (topic.nameSource ?? '').trim(),
    'origin': (topic.origin ?? '').trim(),
    'kind': (topic.kind ?? '').trim(),
    'dialogMode': (topic.dialogMode ?? '').trim(),
    'instanceId': (topic.instanceId ?? '').trim(),
    'appId': (topic.appId ?? '').trim(),
    'actionId': (topic.actionId ?? '').trim(),
    'projectId': (topic.projectId ?? '').trim(),
    'scopeType': (topic.scopeType ?? '').trim(),
    'scopeId': (topic.scopeId ?? '').trim(),
    'status': (topic.status ?? '').trim(),
    'createdBy': (topic.createdBy ?? '').trim(),
    'createdAt': topic.createdAt ?? 0,
    'lastActiveAt': topic.lastActiveAt ?? 0,
    'seedSeq': topic.seedSeq ?? 0,
    'archivedAt': topic.archivedAt ?? 0
  };
  const participants = topic.participants;
  if (participants !== undefined) {
    const list: string[] = [];
    for (let i = 0; i < participants.length; i++) {
      list.push(participants[i]);
    }
    clean.participants = list;
  }
  return clean;
}

function hubCacheMessageTime(message: DbMessage): number {
  const created = message.createdAt ?? 0;
  return created > 0 ? created : (message.updatedAt ?? 0);
}

function hubCacheMessageSeq(message: DbMessage): number {
  return message.seq ?? 0;
}

function hubCacheRecentMessages(messages: DbMessage[], limit: number): DbMessage[] {
  const sorted: DbMessage[] = [];
  for (let i = 0; i < messages.length; i++) {
    sorted.push(hubCacheSanitizeMessage(messages[i]));
  }
  sorted.sort((a: DbMessage, b: DbMessage): number => {
    const cmp = hubCacheMessageTime(a) - hubCacheMessageTime(b);
    if (cmp !== 0) {
      return cmp;
    }
    const seqCmp = hubCacheMessageSeq(a) - hubCacheMessageSeq(b);
    if (seqCmp !== 0) {
      return seqCmp;
    }
    const aid = a.id ?? '';
    const bid = b.id ?? '';
    if (aid < bid) {
      return -1;
    }
    return aid > bid ? 1 : 0;
  });
  if (limit <= 0) {
    return [];
  }
  if (sorted.length <= limit) {
    return sorted;
  }
  return sorted.slice(sorted.length - limit);
}

function hubCacheLastMessageTime(messages: DbMessage[]): number {
  let max = 0;
  for (let i = 0; i < messages.length; i++) {
    const value = hubCacheMessageTime(messages[i]);
    if (value > max) {
      max = value;
    }
  }
  return max;
}

function hubCacheRecentTopics(topics: DbTopic[], limit: number): DbTopic[] {
  const sorted: DbTopic[] = [];
  for (let i = 0; i < topics.length; i++) {
    sorted.push(hubCacheSanitizeTopic(topics[i]));
  }
  sorted.sort((a: DbTopic, b: DbTopic): number => {
    const al = a.lastActiveAt ?? 0;
    const bl = b.lastActiveAt ?? 0;
    return bl - al;
  });
  if (limit <= 0) {
    return [];
  }
  if (sorted.length <= limit) {
    return sorted;
  }
  return sorted.slice(0, limit);
}

function hubCacheBuildPayload(
  hubId: string,
  updatedAt: number,
  lobby: DbMessage[],
  scopes: HubClientCacheTopicScope[],
  topics: DbTopic[]
): HubClientCachePayload {
  const topicMessages: Record<string, DbMessage[]> = {};
  for (let i = 0; i < scopes.length; i++) {
    const scope = scopes[i];
    if (scope.topicId.length === 0 || scope.messages.length === 0) {
      continue;
    }
    const messages: DbMessage[] = [];
    for (let j = 0; j < scope.messages.length; j++) {
      messages.push(hubCacheSanitizeMessage(scope.messages[j]));
    }
    topicMessages[scope.topicId] = messages;
  }
  return {
    'schema': HUB_CLIENT_CACHE_SCHEMA_VERSION,
    'hubId': hubId,
    'updatedAt': updatedAt,
    'lobbyMessages': lobby,
    'topicMessages': topicMessages,
    'topics': topics
  };
}

/** 按数量与字节上限裁剪快照（保留最新消息/最近活跃主题）。 */
export function hubCacheBoundedSnapshot(
  snapshot: HubClientCacheSnapshot,
  maxBytes: number = HUB_CLIENT_CACHE_MAX_BYTES
): HubClientCachePayload {
  const lobby = hubCacheRecentMessages(
    snapshot.lobbyMessages,
    HUB_CLIENT_CACHE_MAX_LOBBY_MESSAGES
  );
  let scopes: HubClientCacheTopicScope[] = [];
  for (let i = 0; i < snapshot.topicMessages.length; i++) {
    const rawScope = snapshot.topicMessages[i];
    const topicId = rawScope.topicId.trim();
    if (topicId.length === 0) {
      continue;
    }
    const messages = hubCacheRecentMessages(
      rawScope.messages,
      HUB_CLIENT_CACHE_MAX_TOPIC_MESSAGES
    );
    if (messages.length > 0) {
      scopes.push({ 'topicId': topicId, 'messages': messages });
    }
  }
  scopes.sort((a: HubClientCacheTopicScope, b: HubClientCacheTopicScope): number => {
    return hubCacheLastMessageTime(b.messages) - hubCacheLastMessageTime(a.messages);
  });
  if (scopes.length > HUB_CLIENT_CACHE_MAX_TOPIC_SCOPES) {
    scopes = scopes.slice(0, HUB_CLIENT_CACHE_MAX_TOPIC_SCOPES);
  }
  let topics = hubCacheRecentTopics(snapshot.topics, HUB_CLIENT_CACHE_MAX_TOPICS);
  let payload = hubCacheBuildPayload(
    snapshot.hubId,
    snapshot.updatedAt,
    lobby,
    scopes,
    topics
  );
  const budget = maxBytes > 0 ? maxBytes : HUB_CLIENT_CACHE_MAX_BYTES;
  while (hubCacheUtf8Length(JSON.stringify(payload)) > budget) {
    if (lobby.length > 0) {
      lobby.splice(0, 1);
    } else if (scopes.length > 0) {
      let largestIndex = 0;
      let largestLen = scopes[0].messages.length;
      for (let i = 1; i < scopes.length; i++) {
        if (scopes[i].messages.length > largestLen) {
          largestIndex = i;
          largestLen = scopes[i].messages.length;
        }
      }
      const target = scopes[largestIndex];
      if (target.messages.length > 1) {
        target.messages.splice(0, 1);
      } else {
        scopes.splice(largestIndex, 1);
      }
    } else if (topics.length > 0) {
      topics.pop();
    } else {
      break;
    }
    payload = hubCacheBuildPayload(
      snapshot.hubId,
      snapshot.updatedAt,
      lobby,
      scopes,
      topics
    );
  }
  return payload;
}

export function hubCacheSerialize(
  snapshot: HubClientCacheSnapshot,
  maxBytes: number = HUB_CLIENT_CACHE_MAX_BYTES
): string {
  return JSON.stringify(hubCacheBoundedSnapshot(snapshot, maxBytes));
}

function hubCacheDecodeMessages(raw: Object | undefined, strict: boolean): DbMessage[] | null {
  if (raw === undefined) {
    return [];
  }
  if (!Array.isArray(raw)) {
    return strict ? null : [];
  }
  const list = raw as Object[];
  const result: DbMessage[] = [];
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    if (item === null || typeof item !== 'object' || Array.isArray(item)) {
      if (strict) {
        return null;
      }
      continue;
    }
    result.push(hubCacheSanitizeMessage(item as DbMessage));
  }
  return result;
}

function hubCacheDecodeTopics(raw: Object | undefined): DbTopic[] | null {
  if (raw === undefined) {
    return [];
  }
  if (!Array.isArray(raw)) {
    return null;
  }
  const list = raw as Object[];
  const result: DbTopic[] = [];
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    if (item === null || typeof item !== 'object' || Array.isArray(item)) {
      return null;
    }
    result.push(hubCacheSanitizeTopic(item as DbTopic));
  }
  return result;
}

/** 解码并校验缓存快照；schema/hubId 不匹配或字段损坏返回 null。 */
export function hubCacheDecode(
  text: string,
  expectedHubId: string = ''
): HubClientCacheSnapshot | null {
  let raw: HubClientCacheRaw;
  try {
    raw = JSON.parse(text) as HubClientCacheRaw;
  } catch (err) {
    return null;
  }
  if (raw === null || typeof raw !== 'object') {
    return null;
  }
  if (raw.schema !== HUB_CLIENT_CACHE_SCHEMA_VERSION) {
    return null;
  }
  const hubId = typeof raw.hubId === 'string' ? raw.hubId.trim() : '';
  const updatedAt = typeof raw.updatedAt === 'number' ? raw.updatedAt : -1;
  if (hubId.length === 0 || updatedAt < 0) {
    return null;
  }
  if (expectedHubId.length > 0 && hubId !== expectedHubId) {
    return null;
  }
  const lobby = hubCacheDecodeMessages(raw.lobbyMessages, true);
  const topics = hubCacheDecodeTopics(raw.topics);
  if (lobby === null || topics === null) {
    return null;
  }
  const scopes: HubClientCacheTopicScope[] = [];
  const rawTopicMessages = raw.topicMessages;
  if (rawTopicMessages !== undefined) {
    if (rawTopicMessages === null || typeof rawTopicMessages !== 'object' ||
      Array.isArray(rawTopicMessages)) {
      return null;
    }
    const map = rawTopicMessages as Record<string, Object>;
    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      const key = keys[i].trim();
      if (key.length === 0) {
        continue;
      }
      const messages = hubCacheDecodeMessages(map[keys[i]], true);
      if (messages === null) {
        return null;
      }
      if (messages.length > 0) {
        scopes.push({ 'topicId': key, 'messages': messages });
      }
    }
  }
  return {
    'hubId': hubId,
    'updatedAt': updatedAt,
    'lobbyMessages': lobby,
    'topicMessages': scopes,
    'topics': topics
  };
}

export function hubCacheIsExpired(
  updatedAt: number,
  nowMs: number,
  ttlMs: number = HUB_CLIENT_CACHE_TTL_MS
): boolean {
  if (ttlMs < 0) {
    return false;
  }
  return nowMs - updatedAt > ttlMs;
}
