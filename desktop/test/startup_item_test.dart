import 'package:dobuilder_app_kit/models/startup_item.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('StartupItem.decodeList', () {
    test('解析注册表与启动文件夹启动项', () {
      const json = '''
[
  {
    "name": "MyTool",
    "command": "C:\\\\Tools\\\\MyTool.exe --silent",
    "kind": "registry",
    "scope": "currentUser",
    "location": "HKCU:\\\\Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Run",
    "approvedLocation": "HKCU:\\\\Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Explorer\\\\StartupApproved\\\\Run",
    "filePath": null,
    "enabled": true
  },
  {
    "name": "Shortcut.lnk",
    "command": "C:\\\\Tools\\\\Other.exe",
    "kind": "startupFolder",
    "scope": "allUsers",
    "location": "C:\\\\ProgramData\\\\Startup",
    "approvedLocation": "HKLM:\\\\Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Explorer\\\\StartupApproved\\\\StartupFolder",
    "filePath": "C:\\\\ProgramData\\\\Startup\\\\Shortcut.lnk",
    "enabled": false
  }
]
''';

      final items = StartupItem.decodeList(json);

      expect(items, hasLength(2));
      expect(items[0].name, 'MyTool');
      expect(items[0].kind, StartupItemKind.registry);
      expect(items[0].scope, StartupItemScope.currentUser);
      expect(items[0].enabled, isTrue);
      expect(items[0].sourceLabel, '注册表 · 当前用户');
      expect(items[0].id, contains('registry|currentUser|'));

      expect(items[1].name, 'Shortcut.lnk');
      expect(items[1].kind, StartupItemKind.startupFolder);
      expect(items[1].scope, StartupItemScope.allUsers);
      expect(items[1].enabled, isFalse);
      expect(items[1].filePath, r'C:\ProgramData\Startup\Shortcut.lnk');
    });

    test('空输出或非数组返回空列表', () {
      expect(StartupItem.decodeList(null), isEmpty);
      expect(StartupItem.decodeList('   '), isEmpty);
      expect(StartupItem.decodeList('{"name":"single"}'), isEmpty);
    });
  });
}
