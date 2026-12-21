import 'package:dobuilder_app_kit/models/chat_models.dart';
import 'package:dobuilder_app_kit/services/chat/cloud_credential_gate.dart';
import 'package:flutter_test/flutter_test.dart';

/// 云端页的起点判定：这四种情况必须互斥，且各自的修复动作不同。
///
/// 混在一起的代价很具体：服务端显示「在线」，界面却弹「请输入配对码」。
void main() {
  const credentials = ChatCredentials(
    serverUrl: 'https://chat.example.dev',
    terminalId: 'term_mac',
    token: 'tk',
  );

  test('凭据与配置地址一致可以直接连', () {
    expect(
      decideCloudCredentialPhase(
        credentials: credentials,
        credentialFileExists: true,
        configuredServerUrl: 'https://chat.example.dev',
      ),
      CloudCredentialPhase.ready,
    );
  });

  test('配置没填地址时用凭据里的地址', () {
    expect(
      decideCloudCredentialPhase(
        credentials: credentials,
        credentialFileExists: true,
        configuredServerUrl: '',
      ),
      CloudCredentialPhase.ready,
    );
  });

  test('地址不一致判为 mismatch，不再当成没配对', () {
    expect(
      decideCloudCredentialPhase(
        credentials: credentials,
        credentialFileExists: true,
        configuredServerUrl: 'https://other.example.dev',
      ),
      CloudCredentialPhase.mismatch,
    );
  });

  test('文件在但读不出判为 unreadable：这是钥匙串问题，不是没配对', () {
    expect(
      decideCloudCredentialPhase(
        credentials: null,
        credentialFileExists: true,
        configuredServerUrl: 'https://chat.example.dev',
      ),
      CloudCredentialPhase.unreadable,
    );
  });

  test('真没有凭据文件才去配对/申领', () {
    expect(
      decideCloudCredentialPhase(
        credentials: null,
        credentialFileExists: false,
        configuredServerUrl: 'https://chat.example.dev',
      ),
      CloudCredentialPhase.needCredentials,
    );
  });
}
