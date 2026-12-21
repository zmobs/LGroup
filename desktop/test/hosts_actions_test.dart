import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/hosts_service.dart';
import 'package:dobuilder_app_kit/services/plugins/hosts_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

class _FakeHostsService extends HostsService {
  _FakeHostsService(this.text)
    : super(filePath: r'C:\Windows\System32\drivers\etc\hosts');

  String text;
  final List<String> saved = <String>[];
  bool elevated = false;

  @override
  Future<HostsSnapshot> read() async {
    return HostsSnapshot(text: text, exists: true);
  }

  @override
  Future<bool> isElevated() async => elevated;

  @override
  Future<HostsSaveResult> save(String value) async {
    saved.add(value);
    text = HostsService.normalizeForEditor(value);
    return const HostsSaveResult(elevated: false, backupPath: null);
  }
}

PluginInvocationContext _context() {
  return PluginInvocationContext(
    pluginId: 'com.dobuilder.hosts',
    dataDirectory: Directory.systemTemp,
  );
}

Map<String, Object?> _entry(HostsEntry entry) {
  return <String, Object?>{
    'lineIndex': entry.lineIndex,
    'ip': entry.ip,
    'hostnames': entry.hostnames,
    'enabled': entry.enabled,
    'comment': entry.comment ?? '',
  };
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  const sample = '127.0.0.1 localhost\n# 10.0.0.1 disabled.local\n';
  final entries = HostsService.parse(sample);

  group('hosts 宿主动作', () {
    test('load 返回条目、统计与权限状态', () async {
      final service = _FakeHostsService(sample)..elevated = true;
      final result = await HostsLoadHandler(service: service)
          .invoke(_context(), const <String, Object?>{});
      expect(result.ok, isTrue);
      expect(result.state['count'], 2);
      expect(result.state['enabledCount'], 1);
      expect(result.state['elevatedLabel'], '管理员权限');
      expect(result.form['text'], sample);
      expect(result.form['view'], 'entries');
    });

    test('apply 支持启用、停用、删除、新增与编辑', () async {
      final handler = HostsApplyHandler();

      final disabled = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'toggle',
        'entry': _entry(entries.first),
        'enabled': false,
      });
      expect(disabled.ok, isTrue);
      expect(disabled.form['text'], contains('# 127.0.0.1 localhost'));
      expect(disabled.state['dirty'], isTrue);

      final removed = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'delete',
        'entry': _entry(entries.first),
      });
      expect(removed.ok, isTrue);
      expect(removed.form['text'], isNot(contains('localhost')));

      final added = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'add',
        'ip': '127.0.0.2',
        'hostnames': 'example.com www.example.com',
        'comment': '本地开发',
      });
      expect(added.ok, isTrue);
      expect(
        added.form['text'],
        contains('127.0.0.2 example.com www.example.com # 本地开发'),
      );

      final updated = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'update',
        'entry': _entry(entries.first),
        'ip': '127.0.0.3',
        'hostnames': 'demo.local',
        'comment': '改过',
      });
      expect(updated.ok, isTrue);
      expect(updated.form['text'], contains('127.0.0.3 demo.local # 改过'));
      expect(updated.form['text'], isNot(contains('127.0.0.1 localhost')));
    });

    test('apply 拒绝过期行号与非法输入', () async {
      final handler = HostsApplyHandler();
      final stale = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'delete',
        'entry': <String, Object?>{
          'lineIndex': 99,
          'ip': '127.0.0.1',
          'hostnames': <String>['localhost'],
          'enabled': true,
        },
      });
      expect(stale.ok, isFalse);
      expect(stale.code, 'bad_params');

      final invalidIp = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'add',
        'ip': 'not-an-ip',
        'hostnames': 'example.com',
      });
      expect(invalidIp.ok, isFalse);
      expect(invalidIp.code, 'bad_params');

      final invalidHost = await handler.invoke(_context(), <String, Object?>{
        'text': sample,
        'op': 'add',
        'ip': '127.0.0.2',
        'hostnames': 'bad/host',
      });
      expect(invalidHost.ok, isFalse);
      expect(invalidHost.code, 'bad_params');
    });

    test('save 写入当前文本并刷新状态', () async {
      final service = _FakeHostsService(sample);
      final result = await HostsSaveHandler(service: service).invoke(
        _context(),
        <String, Object?>{'text': '127.0.0.9 saved.local\n'},
      );
      expect(result.ok, isTrue);
      expect(service.saved.single, '127.0.0.9 saved.local\n');
      expect(result.state['count'], 1);
      expect(result.state['dirty'], isFalse);
      expect(result.form['text'], '127.0.0.9 saved.local\n');
      expect(result.toast, contains('hosts 已保存'));
    });
  });

  group('Hosts 声明式页面端到端', () {
    testWidgets('页面加载条目，停用后保存写入文本', (tester) async {
      final service = _FakeHostsService('127.0.0.1 localhost\n');
      final parsed = parsePluginUiDocument(
        jsonDecode(
          File('$pluginSourceRoot/com.dobuilder.hosts/ui.json')
              .readAsStringSync(),
        ),
        allowedActions: <String>{
          'hosts.load',
          'hosts.save',
          'hosts.apply',
          'ui.set_form',
          'ui.close',
        },
      );
      expect(parsed.value, isNotNull, reason: parsed.issues.join('\n'));

      final registry = PluginUiActionRegistry(
        handlers: <PluginActionHandler>[
          HostsLoadHandler(service: service),
          HostsSaveHandler(service: service),
          HostsApplyHandler(service: service),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.dobuilder.hosts',
              document: parsed.value!,
              dispatcher: registry.dispatcherFor(
                pluginId: 'com.dobuilder.hosts',
                dataDirectory: Directory.systemTemp,
                permissions: const <String>{'files'},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('127.0.0.1'), findsOneWidget);
      expect(find.text('localhost'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '停用').first);
      await tester.pumpAndSettle();
      expect(service.saved, isEmpty);
      expect(find.text('已停用'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '继续保存'));
      await tester.pumpAndSettle();

      expect(service.saved.single, contains('# 127.0.0.1 localhost'));
    });
  });
}
