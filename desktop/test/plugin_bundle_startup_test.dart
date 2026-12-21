import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/models/startup_item.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_host.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_app_kit/services/plugins/startup_actions.dart';
import 'package:dobuilder_app_kit/services/startup_item_service.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

/// 启动项管理的假服务：不碰真实注册表，只记录调用。
class _FakeStartupService extends StartupItemService {
  _FakeStartupService(this.items);

  final List<StartupItem> items;
  final List<String> calls = <String>[];

  @override
  Future<List<StartupItem>> listItems() async => List<StartupItem>.of(items);

  @override
  Future<void> setEnabled(StartupItem item, bool enabled) async {
    calls.add('setEnabled:${item.name}:$enabled');
  }

  @override
  Future<void> deleteItem(StartupItem item) async {
    calls.add('delete:${item.name}');
  }

  @override
  Future<void> addItem(StartupItemDraft draft) async {
    calls.add('add:${draft.name}');
  }
}

StartupItem _item({
  String name = 'DemoApp',
  String location = r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
  String approvedLocation = r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
  bool enabled = true,
}) {
  return StartupItem(
    id: 'registry|currentUser|$location|$name',
    name: name,
    command: r'C:\Apps\demo.exe',
    kind: StartupItemKind.registry,
    scope: StartupItemScope.currentUser,
    location: location,
    approvedLocation: approvedLocation,
    enabled: enabled,
  );
}

PluginInvocationContext _context() {
  return PluginInvocationContext(
    pluginId: 'com.dobuilder.startup',
    dataDirectory: Directory.systemTemp,
  );
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  group('启动项插件包', () {
    test('只从市场包分发：未安装时不在插件目录，安装后可用，卸载后消失', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final data = await Directory.systemTemp.createTemp(
        'dobuilder_startup_bundle_',
      );
      try {
        final catalog = PluginCatalogService.instance;
        await catalog.load(dataDirectory: data);

        // 启动项已完全迁出内置目录，未安装时不应有回退页面。
        expect(catalog.entryFor('com.dobuilder.startup'), isNull);

        final manifest = await catalog.installFromDirectory(
          '$pluginSourceRoot/com.dobuilder.startup',
          allowReservedIds: true,
        );
        expect(manifest.id, 'com.dobuilder.startup');
        final entry = catalog.entryFor('com.dobuilder.startup');
        expect(entry, isNotNull);
        expect(entry!.source, PluginEntrySource.installed);
        expect(entry.usable, isTrue, reason: entry.disabledReason);
        expect(entry.document, isNotNull);
        expect(entry.isBuiltinUi, isFalse);
        for (final action in entry.manifest.uses) {
          expect(
            PluginUiActionRegistry.instance.supports(action),
            isTrue,
            reason: '缺少宿主动作 $action',
          );
        }

        await catalog.uninstall('com.dobuilder.startup');
        expect(catalog.entryFor('com.dobuilder.startup'), isNull);
      } finally {
        if (await data.exists()) {
          await data.delete(recursive: true);
        }
      }
    });

    test('UI 文档自身可解析（声明式页面无错误）', () {
      final raw = File('$pluginSourceRoot/com.dobuilder.startup/ui.json')
          .readAsStringSync();
      final result = parsePluginUiDocument(
        jsonDecode(raw),
        allowedActions: <String>{
          'startup.load',
          'startup.set_enabled',
          'startup.delete',
          'startup.add',
          'startup.copy_command',
          'startup.export',
          'ui.set_form',
          'ui.close',
        },
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.type, 'column');
    });
  });

  group('启动项宿主动作', () {
    test('load 返回条目与统计', () async {
      final service = _FakeStartupService(<StartupItem>[
        _item(),
        _item(name: 'Other', enabled: false),
      ]);
      final result = await StartupLoadHandler(service: service)
          .invoke(_context(), const <String, Object?>{});
      expect(result.ok, isTrue);
      expect(result.state['count'], 2);
      expect(result.state['enabledCount'], 1);
      final items = result.state['items'] as List<Object?>;
      expect(items, hasLength(2));
      final first = items.first as Map<String, Object?>;
      expect(first['name'], 'DemoApp');
      expect(first['enabledLabel'], '已启用');
    });

    test('set_enabled 只接受白名单里的注册表位置', () async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final handler = StartupSetEnabledHandler(service: service);

      final ok = await handler.invoke(_context(), <String, Object?>{
        'item': <String, Object?>{
          'name': 'DemoApp',
          'kind': 'registry',
          'scope': 'currentUser',
          'location': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
          'approvedLocation': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
        },
        'enabled': false,
      });
      expect(ok.ok, isTrue);
      expect(service.calls.single, 'setEnabled:DemoApp:false');

      final rejected = await handler.invoke(_context(), <String, Object?>{
        'item': <String, Object?>{
          'name': 'Evil',
          'kind': 'registry',
          'scope': 'currentUser',
          'location':
              r'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
          'approvedLocation': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
        },
        'enabled': false,
      });
      expect(rejected.ok, isFalse);
      expect(rejected.code, 'bad_params');
      expect(service.calls, hasLength(1));
    });

    test('delete 拒绝白名单外的启动文件夹文件', () async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final handler = StartupDeleteHandler(service: service);
      final rejected = await handler.invoke(_context(), <String, Object?>{
        'item': <String, Object?>{
          'name': 'Evil',
          'kind': 'startupFolder',
          'scope': 'currentUser',
          'location': r'C:\Windows\System32',
          'approvedLocation': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder',
          'filePath': r'C:\Windows\System32\evil.exe',
        },
      });
      expect(rejected.ok, isFalse);
      expect(rejected.code, 'bad_params');
      expect(service.calls, isEmpty);
    });

    test('copy_command 只复制白名单条目的启动命令', () async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final copied = <String>[];
      final handler = StartupCopyCommandHandler(
        service: service,
        copy: (text) async => copied.add(text),
      );
      final ok = await handler.invoke(_context(), <String, Object?>{
        'item': <String, Object?>{
          'name': 'DemoApp',
          'command': r'C:\Apps\demo.exe',
          'kind': 'registry',
          'scope': 'currentUser',
          'location': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
          'approvedLocation': r'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run',
        },
      });
      expect(ok.ok, isTrue);
      expect(copied, <String>[r'C:\Apps\demo.exe']);

      final rejected = await handler.invoke(_context(), <String, Object?>{
        'item': <String, Object?>{
          'name': 'Evil',
          'kind': 'registry',
          'scope': 'currentUser',
          'location':
              r'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce',
        },
      });
      expect(rejected.ok, isFalse);
      expect(rejected.code, 'bad_params');
      expect(copied, hasLength(1));
    });

    test('add 拒绝重名启动项', () async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final handler = StartupAddHandler(service: service);
      final duplicated = await handler.invoke(_context(), <String, Object?>{
        'name': 'DemoApp',
        'command': r'C:\Apps\demo.exe',
        'scope': 'currentUser',
      });
      expect(duplicated.ok, isFalse);
      expect(duplicated.code, 'duplicate');
      expect(service.calls, isEmpty);

      final ok = await handler.invoke(_context(), <String, Object?>{
        'name': 'NewApp',
        'command': r'C:\Apps\new.exe',
        'scope': 'currentUser',
      });
      expect(ok.ok, isTrue);
      expect(service.calls.single, 'add:NewApp');
    });
  });

  group('启动项声明式页面端到端', () {
    testWidgets('页面加载条目，行内操作调用宿主动作', (tester) async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final registry = PluginUiActionRegistry(
        handlers: <PluginActionHandler>[
          StartupLoadHandler(service: service),
          StartupSetEnabledHandler(service: service),
          StartupDeleteHandler(service: service),
          StartupAddHandler(service: service),
        ],
      );
      final raw = File('$pluginSourceRoot/com.dobuilder.startup/ui.json')
          .readAsStringSync();
      final parsed = parsePluginUiDocument(
        jsonDecode(raw),
        allowedActions: <String>{
          'startup.load',
          'startup.set_enabled',
          'startup.delete',
          'startup.add',
          'startup.copy_command',
          'startup.export',
          'ui.set_form',
          'ui.close',
        },
      );
      expect(parsed.value, isNotNull, reason: parsed.issues.join('\n'));

      final dispatcher = registry.dispatcherFor(
        pluginId: 'com.dobuilder.startup',
        dataDirectory: Directory.systemTemp,
        permissions: const <String>{'process'},
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.dobuilder.startup',
              document: parsed.value!,
              dispatcher: dispatcher,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // onLoad 走 startup.load，表格里出现条目与统计。
      expect(find.text('DemoApp'), findsOneWidget);
      // 「已启用」既是统计项的标签，也是表格里的状态列。
      expect(find.text('已启用'), findsNWidgets(2));

      // 「停用」按钮对已启用的项是禁用的，「启用」按钮可用。
      final enableButton = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '启用'),
      );
      expect(enableButton.onPressed, isNull);
      final disableButton = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '停用'),
      );
      expect(disableButton.onPressed, isNotNull);

      await tester.tap(find.widgetWithText(TextButton, '停用'));
      await tester.pumpAndSettle();

      expect(service.calls.single, 'setEnabled:DemoApp:false');
    });

    testWidgets('「新增启动项」按钮能打开弹窗', (tester) async {
      final service = _FakeStartupService(<StartupItem>[_item()]);
      final registry = PluginUiActionRegistry(
        handlers: <PluginActionHandler>[
          StartupLoadHandler(service: service),
          StartupSetEnabledHandler(service: service),
          StartupDeleteHandler(service: service),
          StartupAddHandler(service: service),
        ],
      );
      final raw = File('$pluginSourceRoot/com.dobuilder.startup/ui.json')
          .readAsStringSync();
      final parsed = parsePluginUiDocument(
        jsonDecode(raw),
        allowedActions: <String>{
          'startup.load',
          'startup.set_enabled',
          'startup.delete',
          'startup.add',
          'startup.copy_command',
          'startup.export',
          'ui.set_form',
          'ui.close',
        },
      );
      final dispatcher = registry.dispatcherFor(
        pluginId: 'com.dobuilder.startup',
        dataDirectory: Directory.systemTemp,
        permissions: const <String>{'process'},
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.dobuilder.startup',
              document: parsed.value!,
              dispatcher: dispatcher,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, '新增启动项'));
      await tester.pumpAndSettle();

      expect(find.text('新增启动项'), findsWidgets);
      expect(find.byType(TextField), findsNWidgets(2));
    });
  });
}
