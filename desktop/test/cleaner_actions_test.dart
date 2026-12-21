import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/cleaner_service.dart';
import 'package:dobuilder_app_kit/services/plugins/cleaner_actions.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

class _FakeCleanerRunner implements CleanerActionRunner {
  _FakeCleanerRunner(this._categories, this.results);

  final List<CleanerCategory> _categories;
  final Map<String, Map<String, Object?>> results;
  final List<String> scanned = <String>[];
  final List<List<String>> cleaned = <List<String>>[];

  @override
  List<CleanerCategory> categories() => _categories;

  @override
  Future<Map<String, Object?>> scan(String id) async {
    scanned.add(id);
    return results[id]!;
  }

  @override
  Future<List<Map<String, Object?>>> clean(List<String> ids) async {
    cleaned.add(List<String>.of(ids));
    return <Map<String, Object?>>[
      for (final id in ids)
        <String, Object?>{'id': id, 'freedBytes': 1024, 'failed': 0},
    ];
  }
}

CleanerCategory _category(String id, {bool requiresAdmin = false}) {
  return CleanerCategory(
    id: id,
    name: '项目 $id',
    description: '描述 $id',
    kind: CleanerTargetKind.folderContents,
    paths: const <String>[],
    requiresAdmin: requiresAdmin,
  );
}

PluginInvocationContext _context() {
  return PluginInvocationContext(
    pluginId: 'com.dobuilder.cleaner',
    dataDirectory: Directory.systemTemp,
  );
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  group('清理宿主动作', () {
    late _FakeCleanerRunner runner;

    setUp(() {
      runner = _FakeCleanerRunner(
        <CleanerCategory>[
          _category('temp', requiresAdmin: true),
          _category('recycle'),
        ],
        <String, Map<String, Object?>>{
          'temp': <String, Object?>{
            'id': 'temp',
            'bytes': 2048,
            'fileCount': 2,
            'denied': 0,
            'exists': true,
          },
          'recycle': <String, Object?>{
            'id': 'recycle',
            'bytes': 0,
            'fileCount': 0,
            'denied': 0,
            'exists': true,
          },
        },
      );
    });

    test('scan 汇总容量并默认选中可清理项', () async {
      final result = await CleanerScanHandler(runner: runner)
          .invoke(_context(), const <String, Object?>{});

      expect(result.ok, isTrue);
      expect(result.state['totalBytes'], 2048);
      expect(result.state['totalFiles'], 2);
      expect(result.state['availableCount'], 1);
      expect(result.state['scanning'], isFalse);
      final rows = result.state['categories'] as List<Object?>;
      expect(rows, hasLength(2));
      expect((rows.first as Map<String, Object?>)['statusLabel'], '可清理');
      expect((rows.first as Map<String, Object?>)['adminLabel'], '需管理员');
      expect(result.form['selected'], <bool>[true, false]);
      expect(runner.scanned, <String>['temp', 'recycle']);
    });

    test('clean 按 selection 映射清理项并刷新列表', () async {
      final result = await CleanerCleanHandler(runner: runner)
          .invoke(_context(), <String, Object?>{
            'selection': <Object?>[true, false],
          });

      expect(result.ok, isTrue);
      expect(runner.cleaned.single, <String>['temp']);
      expect(result.state['lastFreedBytes'], 1024);
      expect(result.state['lastFailed'], 0);
      expect(result.state['cleaning'], isFalse);
      expect(result.form['selected'], <bool>[true, false]);
      expect(result.toast, contains('释放'));
    });

    test('clean 只接受已知清理项 id', () async {
      final handler = CleanerCleanHandler(runner: runner);
      final unknown = await handler.invoke(_context(), <String, Object?>{
        'ids': <Object?>['C:\\Windows'],
      });
      expect(unknown.ok, isFalse);
      expect(unknown.code, 'bad_params');

      final empty = await handler.invoke(_context(), <String, Object?>{
        'selection': <Object?>[false, false],
      });
      expect(empty.ok, isFalse);
      expect(empty.code, 'bad_params');
      expect(runner.cleaned, isEmpty);
    });

    test('非官方插件不能调用清理动作', () async {
      final registry = PluginUiActionRegistry(
        handlers: <PluginActionHandler>[
          CleanerScanHandler(runner: runner),
          CleanerCleanHandler(runner: runner),
        ],
      );
      final dispatcher = registry.dispatcherFor(
        pluginId: 'com.example.cleaner',
        dataDirectory: Directory.systemTemp,
      );
      final result = await dispatcher.dispatch(
        'cleaner.scan',
        const <String, Object?>{},
      );
      expect(result.ok, isFalse);
      expect(result.code, 'forbidden');
      expect(runner.scanned, isEmpty);
    });
  });

  group('清理声明式页面端到端', () {
    testWidgets('页面加载预览并执行选中清理', (tester) async {
      final runner = _FakeCleanerRunner(
        <CleanerCategory>[_category('temp'), _category('recycle')],
        <String, Map<String, Object?>>{
          'temp': <String, Object?>{
            'id': 'temp',
            'bytes': 2048,
            'fileCount': 2,
            'denied': 0,
            'exists': true,
          },
          'recycle': <String, Object?>{
            'id': 'recycle',
            'bytes': 0,
            'fileCount': 0,
            'denied': 0,
            'exists': true,
          },
        },
      );
      final parsed = parsePluginUiDocument(
        jsonDecode(
          File('$pluginSourceRoot/com.dobuilder.cleaner/ui.json')
              .readAsStringSync(),
        ),
        allowedActions: <String>{
          'cleaner.scan',
          'cleaner.clean',
          'ui.set_form',
          'ui.close',
        },
      );
      expect(parsed.value, isNotNull, reason: parsed.issues.join('\n'));

      final registry = PluginUiActionRegistry(
        handlers: <PluginActionHandler>[
          CleanerScanHandler(runner: runner),
          CleanerCleanHandler(runner: runner),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PluginPageHost(
              pluginId: 'com.dobuilder.cleaner',
              document: parsed.value!,
              dispatcher: registry.dispatcherFor(
                pluginId: 'com.dobuilder.cleaner',
                dataDirectory: Directory.systemTemp,
                permissions: const <String>{'files'},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('项目 temp'), findsOneWidget);
      expect(find.text('可清理'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '清理选中'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '立即清理'));
      await tester.pumpAndSettle();

      expect(runner.cleaned.single, <String>['temp']);
    });
  });
}
