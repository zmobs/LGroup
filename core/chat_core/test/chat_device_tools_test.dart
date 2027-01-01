import 'package:lgroup_chat_core/lgroup_chat_core.dart';
import 'package:test/test.dart';

void main() {
  test('ChatDeviceStatus 解析 tools 并丢弃非法项', () {
    final device = ChatDeviceStatus.tryParse(<String, dynamic>{
      'terminalId': 'term_1',
      'botId': 'bot_1',
      'tools': <dynamic>[
        <String, dynamic>{
          'name': 'rsync',
          'version': 'rsync 3.2.7',
          'appId': 'rsync',
          'path': '/usr/bin/rsync',
        },
        <String, dynamic>{'name': 'Bad Name', 'version': '1.0'},
        <String, dynamic>{'name': 'tar', 'version': '  ', 'appId': 'Bad Id'},
      ],
    });
    expect(device, isNotNull);
    expect(device!.tools.map((tool) => tool.name).toList(), <String>[
      'rsync',
      'tar',
    ]);
    expect(device.tools.first.version, 'rsync 3.2.7');
    expect(device.tools.first.appId, 'rsync');
    expect(device.tools.last.version, isEmpty);
    expect(device.tools.last.appId, isEmpty);
  });

  test('缺 tools 字段时为空列表', () {
    final device = ChatDeviceStatus.tryParse(<String, dynamic>{
      'terminalId': 'term_1',
    });
    expect(device?.tools, isEmpty);
  });
}
