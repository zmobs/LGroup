import localUnitTest from './LocalUnit.test';
import hubProtocolTest from './HubProtocol.test';

export default function testsuite() {
  localUnitTest();
  hubProtocolTest();
}
