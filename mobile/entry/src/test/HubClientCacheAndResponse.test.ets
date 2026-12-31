import { describe, it, expect } from '@ohos/hypium';
import { DbMessage } from '../main/ets/common/DbTypes';
import { DbTopic } from '../main/ets/hub/HubTypes';
import {
  HUB_CLIENT_CACHE_MAX_LOBBY_MESSAGES,
  HUB_CLIENT_CACHE_SCHEMA_VERSION,
  HubClientCacheSnapshot,
  HubClientCacheTopicScope,
  hubCacheBoundedSnapshot,
  hubCacheDecode,
  hubCacheIsExpired,
  hubCacheSafeUrl,
  hubCacheSanitizeMessage,
  hubCacheSerialize
} from '../main/ets/hub/HubClientCachePure';
import {
  HubInteractionResolution,
  hubApplyInteractionResolution,
  hubHubErrorText
} from '../main/ets/hub/HubMessagePure';

function hubCacheTestMessage(index: number, topicId: string): DbMessage {
  return {
    id: 'm_' + index.toString(),
    kind: 'text',
    text: 'hello ' + index.toString(),
    createdAt: 1000 + index,
    seq: index,
    topicId: topicId
  };
}

export default function hubClientCacheAndResponseTest() {
  describe('hubClientCacheAndResponsePure', () => {
    it('sanitizeStripsSecretsAndKeepsProjection', 0, () => {
      expect(hubCacheSafeUrl('https://cdn.example/a.png?token=secret#x'))
        .assertEqual('https://cdn.example/a.png');
      const raw: DbMessage = {
        id: 'msg_1',
        kind: 'interaction',
        text: 'need answer',
        createdAt: 100,
        seq: 3,
        topicId: 't1',
        file: {
          id: 'att_1',
          name: 'a.png',
          size: 12,
          contentType: 'image/png',
          url: 'hub://attachment/att_1'
        },
        card: { title: '结果', fields: [{ label: 'k', value: 'v' }] },
        interaction: {
          interactionId: 'int_1',
          taskId: 'tsk_1',
          kind: 'question',
          prompt: '选一个',
          status: 'pending',
          options: ['a', { id: 'b', label: 'B', risk: 'high' }],
          details: { tool: 'Bash', command: 'ls', paths: ['/a'] }
        },
        meta: { botId: 'bot_1', taskId: 'tsk_1', confirmationId: 'cf_1' }
      };
      const clean = hubCacheSanitizeMessage(raw);
      expect(clean.id).assertEqual('msg_1');
      expect(clean.file !== undefined).assertTrue();
      if (clean.file !== undefined) {
        expect(clean.file.url).assertEqual('hub://attachment/att_1');
        expect(clean.file.name).assertEqual('a.png');
      }
      expect(clean.card !== undefined).assertTrue();
      expect(clean.interaction !== undefined).assertTrue();
      if (clean.interaction !== undefined) {
        expect(clean.interaction.options !== undefined).assertTrue();
        expect(clean.interaction.details !== undefined).assertTrue();
      }
    });

    it('boundedSnapshotLimitsCountsAndScopes', 0, () => {
      const lobby: DbMessage[] = [];
      for (let i = 0; i < HUB_CLIENT_CACHE_MAX_LOBBY_MESSAGES + 5; i++) {
        lobby.push(hubCacheTestMessage(i, ''));
      }
      const scopes: HubClientCacheTopicScope[] = [];
      for (let s = 0; s < 25; s++) {
        const topicId = 't_' + s.toString();
        const messages: DbMessage[] = [];
        for (let i = 0; i < 105; i++) {
          const msg = hubCacheTestMessage(i, topicId);
          msg.createdAt = (s + 1) * 10000 + i;
          messages.push(msg);
        }
        scopes.push({ topicId: topicId, messages: messages });
      }
      const topics: DbTopic[] = [];
      for (let i = 0; i < 105; i++) {
        topics.push({ id: 'topic_' + i.toString(), name: 'T' + i.toString(), lastActiveAt: i });
      }
      const snapshot: HubClientCacheSnapshot = {
        hubId: 'hub_1',
        updatedAt: 123456,
        lobbyMessages: lobby,
        topicMessages: scopes,
        topics: topics
      };
      const payload = hubCacheBoundedSnapshot(snapshot);
      expect(payload.schema).assertEqual(HUB_CLIENT_CACHE_SCHEMA_VERSION);
      expect(payload.lobbyMessages.length).assertEqual(HUB_CLIENT_CACHE_MAX_LOBBY_MESSAGES);
      expect(payload.lobbyMessages[0].id).assertEqual('m_5');
      expect(payload.topics.length).assertEqual(100);
      expect(payload.topics[0].id).assertEqual('topic_104');
      expect(Object.keys(payload.topicMessages).length).assertEqual(20);

      const tiny = hubCacheBoundedSnapshot(snapshot, 600);
      const tinyText = JSON.stringify(tiny);
      expect(tinyText.length < JSON.stringify(payload).length).assertTrue();
      expect(tiny.lobbyMessages.length > 0).assertTrue();
    });

    it('serializeDecodeRoundTripAndRecovery', 0, () => {
      const snapshot: HubClientCacheSnapshot = {
        hubId: 'hub_round',
        updatedAt: 5000,
        lobbyMessages: [hubCacheTestMessage(1, '')],
        topicMessages: [
          { topicId: 'topic_a', messages: [hubCacheTestMessage(2, 'topic_a')] }
        ],
        topics: [{ id: 'topic_a', name: 'A', lastActiveAt: 4000 }]
      };
      const text = hubCacheSerialize(snapshot);
      const decoded = hubCacheDecode(text, 'hub_round');
      expect(decoded !== null).assertTrue();
      if (decoded !== null) {
        expect(decoded.hubId).assertEqual('hub_round');
        expect(decoded.lobbyMessages.length).assertEqual(1);
        expect(decoded.topicMessages.length).assertEqual(1);
        expect(decoded.topicMessages[0].topicId).assertEqual('topic_a');
        expect(decoded.topics.length).assertEqual(1);
      }
      expect(hubCacheDecode(text, 'other_hub') === null).assertTrue();
      expect(hubCacheDecode('{not json', 'hub_round') === null).assertTrue();
      expect(hubCacheDecode('{"schema":999,"hubId":"hub_round","updatedAt":1}', 'hub_round') === null)
        .assertTrue();
      const badTopic = '{"schema":1,"hubId":"hub_round","updatedAt":1,' +
        '"lobbyMessages":[],"topicMessages":{"t":"bad"},"topics":[]}';
      expect(hubCacheDecode(badTopic, 'hub_round') === null).assertTrue();
      expect(hubCacheIsExpired(1000, 1000 + 10, 20)).assertFalse();
      expect(hubCacheIsExpired(1000, 1000 + 30, 20)).assertTrue();
    });

    it('interactionResolutionAndHubError', 0, () => {
      const message: DbMessage = {
        id: 'int_msg',
        kind: 'interaction',
        interaction: {
          interactionId: 'int_1',
          taskId: 'tsk_1',
          status: 'pending',
          prompt: '继续？'
        }
      };
      const resolution: HubInteractionResolution = {
        interactionId: 'int_1',
        status: 'answered',
        answer: 'allow',
        answeredBy: 'phone_1',
        answeredAt: 9000
      };
      const updated = hubApplyInteractionResolution(message, resolution);
      expect(updated.interaction !== undefined).assertTrue();
      if (updated.interaction !== undefined) {
        expect(updated.interaction.status).assertEqual('answered');
        expect(updated.interaction.answer).assertEqual('allow');
        expect(updated.interaction.answeredBy).assertEqual('phone_1');
        expect(updated.interaction.answeredAt).assertEqual(9000);
      }
      expect(message.interaction !== undefined).assertTrue();
      if (message.interaction !== undefined) {
        expect(message.interaction.status).assertEqual('pending');
      }
      expect(hubHubErrorText('not_found', '交互不存在')).assertContain('不存在');
      expect(hubHubErrorText('invalid_args', '')).assertContain('参数');
      expect(hubHubErrorText('bad_frame', 'x')).assertContain('x');
      expect(hubHubErrorText('unknown_code', '')).assertContain('unknown_code');
    });
  });
}
