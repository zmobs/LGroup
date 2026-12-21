import 'dart:io';

import 'package:dobuilder_app_kit/services/hosts_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('HostsService.parse', () {
    test('区分启用、停用与纯注释行', () {
      const text = '''
# 这是普通注释
127.0.0.1 localhost
0.0.0.0 ads.example.com tracker.example.com # 广告拦截
#10.0.0.8 internal.example.com
  # 127.0.0.2 spaced.example.com
''';

      final entries = HostsService.parse(text);

      expect(entries, hasLength(4));
      expect(entries[0].ip, '127.0.0.1');
      expect(entries[0].hostnames, ['localhost']);
      expect(entries[0].enabled, isTrue);

      expect(entries[1].ip, '0.0.0.0');
      expect(entries[1].hostnames, ['ads.example.com', 'tracker.example.com']);
      expect(entries[1].comment, '广告拦截');

      expect(entries[2].ip, '10.0.0.8');
      expect(entries[2].enabled, isFalse);
      expect(entries[2].lineIndex, 3);

      expect(entries[3].ip, '127.0.0.2');
      expect(entries[3].enabled, isFalse);
    });

    test('忽略不包含合法地址的行', () {
      const text = '''
# 2024-01-01 备注
not an ip
1.2.3
::1 localhost
''';

      final entries = HostsService.parse(text);

      expect(entries, hasLength(1));
      expect(entries.single.ip, '::1');
    });
  });

  group('HostsService 编辑', () {
    test('停用与启用条目时保留缩进和内容', () {
      const text = '127.0.0.1 localhost\n  10.0.0.2   dev.local\n';
      final entries = HostsService.parse(text);
      final disabled = HostsService.setEntryEnabled(text, entries[1], false);
      expect(disabled, contains('  # 10.0.0.2   dev.local'));

      final reenabled = HostsService.setEntryEnabled(
        disabled,
        HostsService.parse(disabled)[1],
        true,
      );
      expect(reenabled, text);
    });

    test('追加映射并生成规范的行', () {
      const text = '# header\n127.0.0.1 localhost';
      final updated = HostsService.appendEntry(
        text,
        ip: '0.0.0.0',
        hostnames: const ['example.com', 'www.example.com'],
        comment: '本地屏蔽',
      );

      expect(
        updated,
        '# header\n127.0.0.1 localhost\n'
        '0.0.0.0 example.com www.example.com # 本地屏蔽\n',
      );
    });

    test('编辑映射时保留原行的启用状态', () {
      const text = '# 10.0.0.2 old.local\n';
      final entry = HostsService.parse(text).single;
      final updated = HostsService.replaceEntry(
        text,
        entry,
        ip: '10.0.0.3',
        hostnames: const ['new.local'],
      );

      expect(updated, '# 10.0.0.3 new.local\n');
      expect(HostsService.parse(updated).single.enabled, isFalse);
    });

    test('删除条目只移除对应行', () {
      const text = '127.0.0.1 one\n127.0.0.1 two\n127.0.0.1 three\n';
      final entry = HostsService.parse(text)[1];

      expect(
        HostsService.removeEntry(text, entry),
        '127.0.0.1 one\n127.0.0.1 three\n',
      );
    });
  });

  test('读写时统一换行并创建备份', () async {
    final root = await Directory.systemTemp.createTemp('dobuilder_hosts_');
    addTearDown(() async {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    final hosts = File(p.join(root.path, 'hosts'));
    await hosts.writeAsString('127.0.0.1 localhost\r\n');
    final backups = Directory(p.join(root.path, 'backups'));
    final service = HostsService(
      filePath: hosts.path,
      backupDirectory: backups,
    );

    final snapshot = await service.read();
    expect(snapshot.exists, isTrue);
    expect(snapshot.text, '127.0.0.1 localhost\n');

    final result = await service.save('${snapshot.text}0.0.0.0 ads.local\n');

    expect(result.elevated, isFalse);
    expect(result.backupPath, isNotNull);
    expect(
      File(result.backupPath!).readAsStringSync(),
      '127.0.0.1 localhost\r\n',
    );
    expect(
      hosts.readAsStringSync(),
      '127.0.0.1 localhost\r\n0.0.0.0 ads.local\r\n',
    );
    expect(backups.listSync().whereType<File>(), hasLength(1));
  });

  test('文件不存在时返回模板内容', () async {
    final root = await Directory.systemTemp.createTemp('dobuilder_hosts_');
    addTearDown(() async {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    final service = HostsService(filePath: p.join(root.path, 'hosts'));
    final snapshot = await service.read();

    expect(snapshot.exists, isFalse);
    expect(snapshot.text, contains('127.0.0.1 localhost'));
  });
}
