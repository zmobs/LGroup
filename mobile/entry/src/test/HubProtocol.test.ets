import { describe, it, expect } from '@ohos/hypium';
import {
  appendHubIdQuery,
  buildGcmNonce,
  buildLanUrl,
  buildSessionAad,
  buildTranscript,
  bytesEqual,
  isValidHubId,
  normalizeRelayUrl
} from '../main/ets/hub/HubPure';

export default function hubProtocolTest() {
  describe('hubProtocolPure', () => {
    it('transcriptFieldOrder', 0, () => {
      const transcript = buildTranscript({
        v: 1,
        hubId: 'hub_abc',
        deviceId: 'harmony-1',
        nonceH: 'aa',
        nonceD: 'bb',
        tsH: 100,
        tsD: 200,
        purpose: 'lan',
        hubKey: 'hk',
        deviceKey: 'dk',
        ephH: 'eh',
        ephD: 'ed'
      });
      const expected = '{"v":1,"hubId":"hub_abc","deviceId":"harmony-1","nonceH":"aa",' +
        '"nonceD":"bb","tsH":100,"tsD":200,"purpose":"lan","hubKey":"hk",' +
        '"deviceKey":"dk","ephH":"eh","ephD":"ed"}';
      expect(transcript).assertEqual(expected);
    });

    it('gcmNonceLayout', 0, () => {
      const nonce = buildGcmNonce(258);
      expect(nonce.length).assertEqual(12);
      expect(nonce[0]).assertEqual(0x4c);
      expect(nonce[1]).assertEqual(0x47);
      expect(nonce[2]).assertEqual(0x48);
      expect(nonce[3]).assertEqual(0x31);
      expect(nonce[4]).assertEqual(0);
      expect(nonce[5]).assertEqual(0);
      expect(nonce[6]).assertEqual(0);
      expect(nonce[7]).assertEqual(0);
      expect(nonce[8]).assertEqual(0);
      expect(nonce[9]).assertEqual(0);
      expect(nonce[10]).assertEqual(1);
      expect(nonce[11]).assertEqual(2);
    });

    it('sessionAad', 0, () => {
      expect(buildSessionAad('sess_1', 'p2h', 7)).assertEqual('sess_1|p2h|7');
      expect(buildSessionAad('sess_1', 'h2p', 8)).assertEqual('sess_1|h2p|8');
    });

    it('relayUrlNormalize', 0, () => {
      expect(normalizeRelayUrl('chat.laizutuan.com')).assertEqual('wss://chat.laizutuan.com/api/hub/relay');
      expect(normalizeRelayUrl('https://chat.laizutuan.com/')).assertEqual('wss://chat.laizutuan.com/api/hub/relay');
      expect(normalizeRelayUrl('wss://h/api/hub/relay')).assertEqual('wss://h/api/hub/relay');
      expect(appendHubIdQuery('wss://h/api/hub/relay', 'hub_1')).assertEqual('wss://h/api/hub/relay?hubId=hub_1');
    });

    it('lanUrlBuild', 0, () => {
      expect(buildLanUrl('192.168.1.5', 48987, '/hub-link')).assertEqual('ws://192.168.1.5:48987/hub-link');
      expect(buildLanUrl('ws://192.168.1.5:48987', 48987, '/hub-link')).assertEqual('ws://192.168.1.5:48987/hub-link');
      expect(buildLanUrl('ws://192.168.1.5:48987/hub-link', 48987, '')).assertEqual('ws://192.168.1.5:48987/hub-link');
    });

    it('hubIdAndBytes', 0, () => {
      expect(isValidHubId('hub_abc-1:2.3')).assertTrue();
      expect(isValidHubId('')).assertFalse();
      expect(isValidHubId('bad id')).assertFalse();
      expect(bytesEqual(new Uint8Array([1, 2]), new Uint8Array([1, 2]))).assertTrue();
      expect(bytesEqual(new Uint8Array([1, 2]), new Uint8Array([1, 3]))).assertFalse();
    });
  });
}
