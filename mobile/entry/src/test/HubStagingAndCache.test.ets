import { describe, it, expect } from '@ohos/hypium';
import { DbInteraction, DbMessage } from '../main/ets/common/DbTypes';
import {
  HUB_BLOB_STAGING_FRAME_HEADER_BYTES,
  HUB_BLOB_STAGING_KEY_BYTES,
  HUB_BLOB_STAGING_MAC_BYTES,
  HUB_BLOB_STAGING_MAGIC,
  HUB_BLOB_STAGING_NONCE_BYTES,
  buildBlobStageAckFrame,
  encodeHubBlobStagingFrame,
  hasHubBlobStagingMagic,
  hubBlobStageStateForError,
  hubBlobStagingAad,
  hubBlobStagingCipherSizeFor,
  parseHubBlobStagingContainer,
  resolveHubStagingUrl
} from '../main/ets/hub/HubBlobPure';
import {
  HubCacheEntry,
  hubCacheEvictionPlan,
  hubCacheTotalBytes,
  hubCacheTouch
} from '../main/ets/hub/HubCachePure';
import {
  hubInteractionAllowFreeText,
  hubInteractionIdOf,
  hubInteractionIsExpired,
  hubInteractionKindLabel,
  hubInteractionOptions,
  hubInteractionStatusLabel,
  hubInteractionTaskIdOf,
  hubNormalizeInteractionStatus
} from '../main/ets/hub/HubMessagePure';

function hubTestThrows(action: () => void): boolean {
  try {
    action();
    return false;
  } catch (err) {
    return true;
  }
}

export default function hubStagingAndCacheTest() {
  describe('hubStagingAndCachePure', () => {
    it('stagingCryptoConstantsAndCipherSize', 0, () => {
      expect(HUB_BLOB_STAGING_MAGIC.length).assertEqual(8);
      expect(HUB_BLOB_STAGING_MAGIC[0]).assertEqual(72);
      expect(HUB_BLOB_STAGING_MAGIC[7]).assertEqual(49);
      expect(HUB_BLOB_STAGING_KEY_BYTES).assertEqual(32);
      expect(HUB_BLOB_STAGING_NONCE_BYTES).assertEqual(12);
      expect(HUB_BLOB_STAGING_MAC_BYTES).assertEqual(16);
      expect(HUB_BLOB_STAGING_FRAME_HEADER_BYTES).assertEqual(32);
      expect(hubBlobStagingAad(0)).assertEqual('hub-blob-staging-v1|0');
      expect(hubBlobStagingAad(12)).assertEqual('hub-blob-staging-v1|12');
      expect(hubBlobStagingCipherSizeFor(0)).assertEqual(8 + 32);
      expect(hubBlobStagingCipherSizeFor(10, 4)).assertEqual(8 + 10 + 3 * 32);
      expect(hubBlobStagingCipherSizeFor(8, 4)).assertEqual(8 + 8 + 2 * 32);
      expect(hubTestThrows(() => {
        hubBlobStagingCipherSizeFor(-1);
      })).assertTrue();
      expect(hubTestThrows(() => {
        hubBlobStagingCipherSizeFor(10, 0);
      })).assertTrue();
      expect(hubTestThrows(() => {
        hubBlobStagingCipherSizeFor(10, 256 * 1024 + 1);
      })).assertTrue();
    });

    it('stagingContainerFrameRoundTrip', 0, () => {
      const nonce = new Uint8Array(12);
      for (let i = 0; i < 12; i++) {
        nonce[i] = i + 1;
      }
      const cipher = new Uint8Array([9, 8, 7]);
      const mac = new Uint8Array(16);
      for (let i = 0; i < 16; i++) {
        mac[i] = 0xaa;
      }
      const frame = encodeHubBlobStagingFrame(nonce, cipher, mac);
      expect(frame.length).assertEqual(4 + 12 + 3 + 16);
      expect(frame[3]).assertEqual(31);
      const container = new Uint8Array(8 + frame.length);
      container.set(new Uint8Array(HUB_BLOB_STAGING_MAGIC), 0);
      container.set(frame, 8);
      expect(hasHubBlobStagingMagic(container)).assertTrue();
      const frames = parseHubBlobStagingContainer(container);
      expect(frames.length).assertEqual(1);
      expect(frames[0].index).assertEqual(0);
      expect(frames[0].nonce.length).assertEqual(12);
      expect(frames[0].nonce[0]).assertEqual(1);
      expect(frames[0].cipherText.length).assertEqual(3);
      expect(frames[0].cipherText[0]).assertEqual(9);
      expect(frames[0].mac.length).assertEqual(16);
      expect(frames[0].mac[15]).assertEqual(0xaa);
      expect(hubTestThrows(() => {
        encodeHubBlobStagingFrame(new Uint8Array(4), cipher, mac);
      })).assertTrue();
    });

    it('stagingContainerMultiFrameAndErrors', 0, () => {
      const f1 = encodeHubBlobStagingFrame(new Uint8Array(12), new Uint8Array([1]), new Uint8Array(16));
      const f2 = encodeHubBlobStagingFrame(new Uint8Array(12), new Uint8Array([2, 3]), new Uint8Array(16));
      const container = new Uint8Array(8 + f1.length + f2.length);
      container.set(new Uint8Array(HUB_BLOB_STAGING_MAGIC), 0);
      container.set(f1, 8);
      container.set(f2, 8 + f1.length);
      const frames = parseHubBlobStagingContainer(container);
      expect(frames.length).assertEqual(2);
      expect(frames[1].index).assertEqual(1);
      expect(frames[1].cipherText.length).assertEqual(2);
      expect(frames[1].cipherText[1]).assertEqual(3);

      const badMagic = container.slice();
      badMagic[0] = 0;
      expect(hasHubBlobStagingMagic(badMagic)).assertFalse();
      expect(hubTestThrows(() => {
        parseHubBlobStagingContainer(badMagic);
      })).assertTrue();
      expect(hubTestThrows(() => {
        parseHubBlobStagingContainer(container.slice(0, container.length - 1));
      })).assertTrue();
      expect(hubTestThrows(() => {
        parseHubBlobStagingContainer(new Uint8Array(HUB_BLOB_STAGING_MAGIC));
      })).assertTrue();
      expect(hubTestThrows(() => {
        parseHubBlobStagingContainer(new Uint8Array(10));
      })).assertTrue();
    });

    it('stagingUrlAndErrorState', 0, () => {
      expect(resolveHubStagingUrl('https://example.com/', '/api/hub/blobs/stage/hbt_1', 'hbt_1'))
        .assertEqual('https://example.com/api/hub/blobs/stage/hbt_1');
      expect(resolveHubStagingUrl('https://example.com/prefix/', '', 'hbt_2'))
        .assertEqual('https://example.com/prefix/api/hub/blobs/stage/hbt_2');
      expect(resolveHubStagingUrl('https://example.com', 'https://cdn.example.com/stage/hbt_3', 'hbt_3'))
        .assertEqual('https://cdn.example.com/stage/hbt_3');
      expect(resolveHubStagingUrl('', '/api/hub/blobs/stage/hbt_1', 'hbt_1')).assertEqual('');
      expect(resolveHubStagingUrl('ftp://example.com', '', 'hbt_1')).assertEqual('');
      expect(hubBlobStageStateForError('expired')).assertEqual('expired');
      expect(hubBlobStageStateForError('consumed')).assertEqual('expired');
      expect(hubBlobStageStateForError('blob_too_large')).assertEqual('too_large');
      expect(hubBlobStageStateForError('size_mismatch')).assertEqual('too_large');
      expect(hubBlobStageStateForError('staging_disabled')).assertEqual('disabled');
      expect(hubBlobStageStateForError('anything')).assertEqual('failed');
    });

    it('stageAckCarriesAttachment', 0, () => {
      const attachment: Record<string, Object> = {
        'id': 'att_1',
        'sha256': 'a'.repeat(64),
        'size': 12
      };
      const ack = buildBlobStageAckFrame('stg_1', 'get', true, 'stored', 'att_1', '', '', attachment);
      expect(ack['state']).assertEqual('stored');
      expect(ack['ok']).assertTrue();
      expect(ack['attachment'] !== undefined).assertTrue();
    });

    it('cacheLruEviction', 0, () => {
      const entries: HubCacheEntry[] = [
        { id: 'a', path: '/a', size: 40, lastUsed: 10 },
        { id: 'b', path: '/b', size: 40, lastUsed: 30 },
        { id: 'c', path: '/c', size: 40, lastUsed: 20 }
      ];
      expect(hubCacheTotalBytes(entries)).assertEqual(120);
      const plan = hubCacheEvictionPlan(entries, 30, 150, 10, 'new');
      expect(plan.length).assertEqual(1);
      expect(plan[0].id).assertEqual('a');
      const plan2 = hubCacheEvictionPlan(entries, 30, 110, 10, 'new');
      expect(plan2.length).assertEqual(2);
      expect(plan2[0].id).assertEqual('a');
      expect(plan2[1].id).assertEqual('c');
      const plan3 = hubCacheEvictionPlan(entries, 10, 1000, 3, 'new');
      expect(plan3.length).assertEqual(1);
      expect(plan3[0].id).assertEqual('a');
      const touched = hubCacheTouch(entries, 'a', 100);
      expect(touched[0].id).assertEqual('a');
      expect(touched[0].lastUsed).assertEqual(100);
      expect(touched[1].lastUsed).assertEqual(30);
      expect(entries[0].lastUsed).assertEqual(10);
    });

    it('interactionProjection', 0, () => {
      const message: DbMessage = {
        id: 'msg_int',
        kind: 'interaction',
        interaction: {
          interactionId: 'int_1',
          taskId: 'tsk_1',
          kind: 'question',
          prompt: '选择要处理的分支',
          status: 'pending',
          multiSelect: true,
          options: ['main', { id: 'dev', label: 'develop', risk: 'high' }],
          details: {
            tool: 'Bash',
            command: 'git branch',
            paths: ['/a', '/b'],
            diffSummary: '2 files'
          },
          expiresAt: 100
        }
      };
      expect(hubInteractionIdOf(message.interaction)).assertEqual('int_1');
      expect(hubInteractionTaskIdOf(message)).assertEqual('tsk_1');
      expect(hubInteractionKindLabel('permission')).assertEqual('权限请求');
      expect(hubInteractionKindLabel('question')).assertEqual('应用提问');
      expect(hubNormalizeInteractionStatus('answered')).assertEqual('answered');
      expect(hubInteractionStatusLabel('pending', false)).assertEqual('待回答');
      expect(hubInteractionStatusLabel('pending', true)).assertEqual('已过期');
      expect(hubInteractionStatusLabel('answered', false)).assertEqual('已回答');
      expect(hubInteractionStatusLabel('canceled', false)).assertEqual('已取消');
      const interaction = message.interaction as DbInteraction;
      const options = hubInteractionOptions(interaction);
      expect(options.length).assertEqual(2);
      expect(options[0].id).assertEqual('main');
      expect(options[0].label).assertEqual('main');
      expect(options[1].id).assertEqual('dev');
      expect(options[1].label).assertEqual('develop');
      expect(options[1].risk).assertEqual('high');
      expect(hubInteractionAllowFreeText(interaction)).assertTrue();
      expect(hubInteractionIsExpired(interaction, 200)).assertTrue();
      expect(hubInteractionIsExpired(interaction, 50)).assertFalse();

      const permission: DbMessage = {
        id: 'msg_perm',
        interaction: {
          interactionId: 'int_2',
          taskId: 'tsk_2',
          kind: 'permission',
          prompt: '允许执行？',
          options: [{ id: 'allow', label: '允许' }, { id: 'deny', label: '拒绝', risk: 'high' }]
        }
      };
      const permissionInteraction = permission.interaction as DbInteraction;
      expect(hubInteractionAllowFreeText(permissionInteraction)).assertFalse();
      expect(hubInteractionKindLabel(permissionInteraction.kind ?? '')).assertEqual('权限请求');
      expect(hubInteractionTaskIdOf(permission)).assertEqual('tsk_2');
    });
  });
}
