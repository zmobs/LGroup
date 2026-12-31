import localUnitTest from './LocalUnit.test';
import hubProtocolTest from './HubProtocol.test';
import hubAttachmentAndCardsTest from './HubAttachmentAndCards.test';
import hubStagingAndCacheTest from './HubStagingAndCache.test';
import hubClientCacheAndResponseTest from './HubClientCacheAndResponse.test';
import hubEpochVersionTest from './HubEpochVersion.test';

export default function testsuite() {
  localUnitTest();
  hubProtocolTest();
  hubAttachmentAndCardsTest();
  hubStagingAndCacheTest();
  hubClientCacheAndResponseTest();
  hubEpochVersionTest();
}
