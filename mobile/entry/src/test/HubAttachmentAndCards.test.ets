import { describe, it, expect } from '@ohos/hypium';
import { DbMessage } from '../main/ets/common/DbTypes';
import {
  HUB_ATTACHMENT_MAX_BYTES,
  HUB_BLOB_CHUNK_SIZE,
  HUB_BLOB_MAX_CHUNK_BYTES,
  HUB_BLOB_STAGING_MAX_BYTES,
  HUB_BLOB_STAGING_THRESHOLD_BYTES,
  blobErrorText,
  buildBlobGetAckFrame,
  buildBlobGetBeginFrame,
  buildBlobPutBeginFrame,
  buildBlobPutChunkFrame,
  buildBlobPutEndFrame,
  buildBlobStageAckFrame,
  buildBlobStageRequestFrame,
  hubAttachmentIdFromUrl,
  hubAttachmentUrl,
  isHubAttachmentUrl,
  isSha256Hex,
  isValidBlobChunkSize,
  safeAttachmentFileName,
  sliceBytes
} from '../main/ets/hub/HubBlobPure';
import {
  hubConfirmBotIdOf,
  hubConfirmIdOf,
  hubConfirmOf,
  hubConfirmStatusLabel,
  hubNormalizeConfirmStatus,
  hubProgressIsTerminal,
  hubProgressPhaseLabel,
  hubProgressStatusLabel,
  hubProgressStatusTone
} from '../main/ets/hub/HubMessagePure';

export default function hubAttachmentAndCardsTest() {
  describe('hubAttachmentAndCardsPure', () => {
    it('blobConstantsAligned', 0, () => {
      expect(HUB_BLOB_CHUNK_SIZE).assertEqual(256 * 1024);
      expect(HUB_BLOB_MAX_CHUNK_BYTES).assertEqual(256 * 1024);
      expect(HUB_BLOB_STAGING_THRESHOLD_BYTES).assertEqual(4 * 1024 * 1024);
      expect(HUB_BLOB_STAGING_MAX_BYTES).assertEqual(90 * 1024 * 1024);
      expect(HUB_ATTACHMENT_MAX_BYTES).assertEqual(90 * 1024 * 1024);
      expect(isValidBlobChunkSize(1)).assertTrue();
      expect(isValidBlobChunkSize(HUB_BLOB_MAX_CHUNK_BYTES)).assertTrue();
      expect(isValidBlobChunkSize(0)).assertFalse();
      expect(isValidBlobChunkSize(HUB_BLOB_MAX_CHUNK_BYTES + 1)).assertFalse();
    });

    it('attachmentUrlParse', 0, () => {
      expect(hubAttachmentUrl('att_123')).assertEqual('hub://attachment/att_123');
      expect(hubAttachmentIdFromUrl('hub://attachment/att_123')).assertEqual('att_123');
      expect(isHubAttachmentUrl('hub://attachment/att_123')).assertTrue();
      expect(isHubAttachmentUrl('https://example.com/file')).assertFalse();
      expect(hubAttachmentIdFromUrl('/files/1')).assertEqual('');
      expect(safeAttachmentFileName('a/b:c.txt', 'file')).assertEqual('a_b_c.txt');
      expect(safeAttachmentFileName('..', 'file')).assertEqual('file');
    });

    it('digestAndErrors', 0, () => {
      const digest = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      expect(isSha256Hex(digest)).assertTrue();
      expect(isSha256Hex(digest.toUpperCase())).assertTrue();
      expect(isSha256Hex('abc')).assertFalse();
      expect(blobErrorText('blob_too_large', 'x')).assertContain('上限');
      expect(blobErrorText('not_found', 'x')).assertContain('不存在');
      expect(blobErrorText('other', 'fallback')).assertContain('other');
    });

    it('blobFramesShape', 0, () => {
      const digest = 'a'.repeat(64);
      const begin = buildBlobPutBeginFrame(digest, 10, 8);
      expect(begin['type']).assertEqual('blob_put_begin');
      expect(begin['blobId']).assertEqual(digest);
      expect(begin['size']).assertEqual(10);
      expect(begin['chunkSize']).assertEqual(8);
      const chunk = buildBlobPutChunkFrame(digest, 0, 'aGVsbG8=');
      expect(chunk['type']).assertEqual('blob_put_chunk');
      expect(chunk['index']).assertEqual(0);
      expect(chunk['data']).assertEqual('aGVsbG8=');
      const end = buildBlobPutEndFrame(digest);
      expect(end['type']).assertEqual('blob_put_end');
      const getBegin = buildBlobGetBeginFrame('', 'att_1');
      expect(getBegin['type']).assertEqual('blob_get_begin');
      expect(getBegin['attachmentId']).assertEqual('att_1');
      expect(getBegin['blobId']).assertUndefined();
      const ack = buildBlobGetAckFrame(digest, 12, true);
      expect(ack['receivedBytes']).assertEqual(12);
      expect(ack['ok']).assertTrue();
    });

    it('stageFramesShape', 0, () => {
      const req = buildBlobStageRequestFrame(
        'stg_1',
        'hub_1',
        'upload',
        '',
        'b'.repeat(64),
        1024,
        'a.bin',
        'application/octet-stream'
      );
      expect(req['type']).assertEqual('blob_stage_request');
      expect(req['direction']).assertEqual('upload');
      expect(req['hubId']).assertEqual('hub_1');
      expect(req['size']).assertEqual(1024);
      const ack = buildBlobStageAckFrame('stg_1', 'put', false, 'disabled', '', 'staging_unsupported', 'no');
      expect(ack['type']).assertEqual('blob_stage_ack');
      expect(ack['state']).assertEqual('disabled');
      expect(ack['ok']).assertFalse();
    });

    it('sliceBytesBounds', 0, () => {
      const data = new Uint8Array([1, 2, 3, 4, 5]);
      const head = sliceBytes(data, 0, 3);
      expect(head.length).assertEqual(3);
      expect(head[0]).assertEqual(1);
      expect(head[2]).assertEqual(3);
      const tail = sliceBytes(data, 4, 10);
      expect(tail.length).assertEqual(1);
      expect(tail[0]).assertEqual(5);
      expect(sliceBytes(data, 9, 2).length).assertEqual(0);
    });

    it('confirmProjection', 0, () => {
      const topConfirm: DbMessage = {
        id: 'msg_1',
        kind: 'confirm',
        confirm: { status: 'approved', actionLabel: '写文件', target: '/tmp/a' }
      };
      const confirm = hubConfirmOf(topConfirm);
      expect(confirm !== undefined).assertTrue();
      if (confirm !== undefined) {
        expect(confirm.status).assertEqual('approved');
        expect(confirm.actionLabel).assertEqual('写文件');
      }
      expect(hubConfirmIdOf(topConfirm)).assertEqual('msg_1');

      const metaConfirm: DbMessage = {
        id: 'cf_bot_1_c_1',
        kind: 'confirm',
        meta: {
          botId: 'bot_1',
          botName: '机器人',
          confirmationId: 'c_1',
          confirm: { status: 'denied', actionLabel: '删文件', target: 'a.txt', expiresAt: 123 }
        }
      };
      const nested = hubConfirmOf(metaConfirm);
      expect(nested !== undefined).assertTrue();
      if (nested !== undefined) {
        expect(hubNormalizeConfirmStatus(nested.status ?? '')).assertEqual('rejected');
        expect(nested.expiresAt).assertEqual(123);
      }
      expect(hubConfirmIdOf(metaConfirm)).assertEqual('c_1');
      expect(hubConfirmBotIdOf(metaConfirm)).assertEqual('bot_1');
      expect(hubConfirmStatusLabel('denied')).assertEqual('已拒绝');
      expect(hubConfirmStatusLabel('approved')).assertEqual('已确认');
      expect(hubConfirmStatusLabel('expired')).assertEqual('已过期');
      expect(hubConfirmStatusLabel('pending')).assertEqual('待确认');
      expect(hubConfirmStatusLabel('submitting')).assertEqual('已提交，等待主终端确认');
    });

    it('progressProjection', 0, () => {
      expect(hubProgressStatusLabel('success')).assertEqual('执行完成');
      expect(hubProgressStatusLabel('failed')).assertEqual('执行失败');
      expect(hubProgressStatusLabel('running')).assertEqual('执行中');
      expect(hubProgressStatusLabel('')).assertEqual('执行中');
      expect(hubProgressStatusTone('success')).assertEqual('success');
      expect(hubProgressStatusTone('failed')).assertEqual('danger');
      expect(hubProgressStatusTone('expired')).assertEqual('warning');
      expect(hubProgressStatusTone('running')).assertEqual('active');
      expect(hubProgressIsTerminal('success')).assertTrue();
      expect(hubProgressIsTerminal('failed')).assertTrue();
      expect(hubProgressIsTerminal('running')).assertFalse();
      expect(hubProgressPhaseLabel('tool_call')).assertEqual('调用工具');
      expect(hubProgressPhaseLabel('waiting_approval')).assertEqual('等待审批');
      expect(hubProgressPhaseLabel('custom')).assertEqual('custom');
    });
  });
}
