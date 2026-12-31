import localUnitTest from './LocalUnit.test';
import hubProtocolTest from './HubProtocol.test';
import hubAttachmentAndCardsTest from './HubAttachmentAndCards.test';
import hubStagingAndCacheTest from './HubStagingAndCache.test';

export default function testsuite() {
  localUnitTest();
  hubProtocolTest();
  hubAttachmentAndCardsTest();
  hubStagingAndCacheTest();
}
