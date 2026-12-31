import localUnitTest from './LocalUnit.test';
import hubProtocolTest from './HubProtocol.test';
import hubAttachmentAndCardsTest from './HubAttachmentAndCards.test';

export default function testsuite() {
  localUnitTest();
  hubProtocolTest();
  hubAttachmentAndCardsTest();
}
