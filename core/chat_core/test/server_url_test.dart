import 'package:dobuilder_chat_core/protocol.dart';
import 'package:test/test.dart';

/// Worker 地址规范化：补协议、去尾斜杠、丢 query/fragment，
/// 并把已解绑的旧部署域名换成现在的域名。
void main() {
  test('补 https 并去掉尾斜杠', () {
    expect(
      normalizeChatServerUrl(' chat.example.workers.dev/ '),
      'https://chat.example.workers.dev',
    );
    expect(normalizeChatServerUrl(''), '');
  });

  test('旧部署域名换成现在的域名，路径保留', () {
    expect(
      normalizeChatServerUrl('https://dobuilder.inputstory.com/'),
      'https://chat.laizutuan.com',
    );
    expect(
      normalizeChatServerUrl('dobuilder.inputstory.com/api/version/'),
      'https://chat.laizutuan.com/api/version',
    );
    expect(
      kLegacyChatServerHosts['dobuilder.inputstory.com'],
      'chat.laizutuan.com',
    );
  });

  test('当前域名原样保留', () {
    expect(
      normalizeChatServerUrl('https://chat.laizutuan.com/'),
      'https://chat.laizutuan.com',
    );
  });
}
