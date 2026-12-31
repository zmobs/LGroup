import { describe, it, expect } from '@ohos/hypium';
import {
  evaluateHubEpoch,
  HUB_EPOCH_KIND_ABSENT,
  HUB_EPOCH_KIND_ADVANCED,
  HUB_EPOCH_KIND_FIRST,
  HUB_EPOCH_KIND_SAME,
  HUB_ERROR_BAD_FRAME,
  HUB_ERROR_UNTRUSTED_PEER,
  parseHubEpoch,
  parseHubProtocolVersion
} from '../main/ets/hub/HubPure';

export default function hubEpochVersionTest() {
  describe('hubEpochAndVersionPure', () => {
    it('parseEpochAbsentAndInvalid', 0, () => {
      const absent = parseHubEpoch(undefined);
      expect(absent.present).assertFalse();
      expect(absent.valid).assertTrue();
      expect(absent.value).assertEqual(0);

      const nullValue = parseHubEpoch(null);
      expect(nullValue.present).assertFalse();
      expect(nullValue.valid).assertTrue();

      const str = parseHubEpoch('3');
      expect(str.present).assertTrue();
      expect(str.valid).assertFalse();

      const zero = parseHubEpoch(0);
      expect(zero.valid).assertFalse();
      const negative = parseHubEpoch(-2);
      expect(negative.valid).assertFalse();
      const fraction = parseHubEpoch(1.5);
      expect(fraction.valid).assertFalse();

      const one = parseHubEpoch(1);
      expect(one.present).assertTrue();
      expect(one.valid).assertTrue();
      expect(one.value).assertEqual(1);
    });

    it('compareEpochFirstSameAdvanced', 0, () => {
      const absent = evaluateHubEpoch(undefined, 3, 0, 'hub_hello');
      expect(absent.accepted).assertTrue();
      expect(absent.kind).assertEqual(HUB_EPOCH_KIND_ABSENT);

      const first = evaluateHubEpoch(1, 0, 0, 'hub_hello');
      expect(first.accepted).assertTrue();
      expect(first.kind).assertEqual(HUB_EPOCH_KIND_FIRST);
      expect(first.epoch).assertEqual(1);
      expect(first.previousLastSeen).assertEqual(0);

      const same = evaluateHubEpoch(3, 3, 0, 'hub_hello');
      expect(same.accepted).assertTrue();
      expect(same.kind).assertEqual(HUB_EPOCH_KIND_SAME);

      const advanced = evaluateHubEpoch(4, 3, 0, 'hub_hello');
      expect(advanced.accepted).assertTrue();
      expect(advanced.kind).assertEqual(HUB_EPOCH_KIND_ADVANCED);
      expect(advanced.epoch).assertEqual(4);
      expect(advanced.previousLastSeen).assertEqual(3);
    });

    it('rejectEpochRollbackAndMismatch', 0, () => {
      const regressed = evaluateHubEpoch(2, 3, 0, 'hub_hello');
      expect(regressed.accepted).assertFalse();
      expect(regressed.code).assertEqual(HUB_ERROR_UNTRUSTED_PEER);
      expect(regressed.message.indexOf('低于本地已见 epoch=3') >= 0).assertTrue();

      const invalid = evaluateHubEpoch(0, 3, 0, 'hub_ready');
      expect(invalid.accepted).assertFalse();
      expect(invalid.code).assertEqual(HUB_ERROR_BAD_FRAME);

      const mismatch = evaluateHubEpoch(4, 0, 3, 'hub_ready');
      expect(mismatch.accepted).assertFalse();
      expect(mismatch.code).assertEqual(HUB_ERROR_BAD_FRAME);
    });

    it('parseProtocolVersion', 0, () => {
      const absent = parseHubProtocolVersion(undefined);
      expect(absent.present).assertFalse();
      expect(absent.valid).assertFalse();

      const str = parseHubProtocolVersion('1');
      expect(str.present).assertTrue();
      expect(str.valid).assertFalse();

      const zero = parseHubProtocolVersion(0);
      expect(zero.present).assertTrue();
      expect(zero.valid).assertFalse();
      const fraction = parseHubProtocolVersion(1.2);
      expect(fraction.valid).assertFalse();

      const v1 = parseHubProtocolVersion(1);
      expect(v1.present).assertTrue();
      expect(v1.valid).assertTrue();
      expect(v1.value).assertEqual(1);

      const v2 = parseHubProtocolVersion(2);
      expect(v2.valid).assertTrue();
      expect(v2.value).assertEqual(2);
    });
  });
}
