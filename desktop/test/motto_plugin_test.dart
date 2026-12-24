import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/motto_style.dart';
import 'package:lgroup_app_kit/services/plugins/motto_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup/composition/builtin_dashboard_cards.dart';
import 'package:lgroup/composition/dashboard_catalog.dart';
import 'package:lgroup/composition/dashboard_contributions.dart';
import 'package:lgroup/composition/plugin_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// `testWidgets` 的假异步时钟里真实文件 IO 可能永远不完成，面板测试用内存配置。
class _MemoryConfig extends AppConfig {
  _MemoryConfig() : super(rootDirectory: Directory.systemTemp);

  Map<String, dynamic> stored = <String, dynamic>{};

  @override
  Future<Map<String, dynamic>> readPluginConfig(String pluginId) async =>
      Map<String, dynamic>.from(stored);

  @override
  Future<void> writePluginConfig(
    String pluginId,
    Map<String, dynamic> values,
  ) async {
    stored = Map<String, dynamic>.from(values);
  }
}

class _NoopDispatcher implements PluginActionDispatcher {
  const _NoopDispatcher();

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_motto_');
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  AppConfig createConfig() {
    return AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
  }

  test(
    'persists multiple mottos with the interval, keeping style when cleared',
    () async {
      final config = createConfig();
      final service = MottoService(config: config);
      await service.load();
      expect(service.hasMottos, isFalse);
      expect(service.mottos, isEmpty);
      expect(service.intervalSeconds, MottoService.defaultIntervalSeconds);
      expect(service.style.fontSize, MottoStyle.defaultFontSize);
      expect(service.style.fontFamily, isNull);

      await service.save(
        const ['  保持好奇，持续构建。  ', '', '先把它做出来，再把它做对。', '保持好奇，持续构建。'],
        style: const MottoStyle(fontFamily: 'KaiTi', fontSize: 20),
        intervalSeconds: 30,
      );
      expect(service.mottos, const ['保持好奇，持续构建。', '先把它做出来，再把它做对。']);
      expect(service.intervalSeconds, 30);
      expect(service.style.fontFamily, 'KaiTi');
      expect(service.style.fontSize, 20);

      final reloaded = MottoService(config: config);
      await reloaded.load();
      expect(reloaded.mottos, const ['保持好奇，持续构建。', '先把它做出来，再把它做对。']);
      expect(reloaded.intervalSeconds, 30);
      expect(reloaded.style.fontFamily, 'KaiTi');
      expect(reloaded.style.fontSize, 20);

      await reloaded.save(const []);
      expect(reloaded.hasMottos, isFalse);
      expect(reloaded.style.fontFamily, 'KaiTi');
      expect(reloaded.intervalSeconds, 30);
      expect(
        await config.readPluginConfig(MottoService.pluginId),
        isNot(contains('mottos')),
      );

      final cleared = MottoService(config: config);
      await cleared.load();
      expect(cleared.hasMottos, isFalse);
      expect(cleared.style.fontSize, 20);
      expect(cleared.intervalSeconds, 30);
    },
  );

  test('migrates the legacy single text into the motto list', () async {
    final config = _MemoryConfig();
    config.stored = <String, dynamic>{
      'text': '旧版的一句座右铭',
      'fontFamily': 'SimSun',
      'fontSize': 16,
    };

    final service = MottoService(config: config);
    await service.load();
    expect(service.mottos, const ['旧版的一句座右铭']);
    expect(service.text, '旧版的一句座右铭');
    expect(service.style.fontFamily, 'SimSun');
    expect(service.intervalSeconds, MottoService.defaultIntervalSeconds);
  });

  test('normalizes mottos and the scroll interval', () {
    expect(MottoService.normalize('  hello  '), 'hello');
    final long = '座' * (MottoService.maxLength + 10);
    expect(MottoService.normalize(long).runes.length, MottoService.maxLength);

    expect(MottoService.normalizeMottos(const [' a ', '', 'a', 'b']), const [
      'a',
      'b',
    ]);
    final many = List<String>.generate(
      MottoService.maxMottos + 5,
      (index) => '第$index条',
    );
    expect(
      MottoService.normalizeMottos(many),
      hasLength(MottoService.maxMottos),
    );

    expect(MottoService.normalizeInterval(0), MottoService.minIntervalSeconds);
    expect(
      MottoService.normalizeInterval(99999),
      MottoService.maxIntervalSeconds,
    );
    expect(MottoService.normalizeInterval(4.6), 5);
    expect(
      MottoService.normalizeInterval(null),
      MottoService.defaultIntervalSeconds,
    );
    expect(
      MottoService.normalizeInterval('8'),
      MottoService.defaultIntervalSeconds,
    );
  });

  test('normalizes unknown fonts and font sizes from config', () {
    final style = MottoStyle.fromJson(<String, dynamic>{
      'fontFamily': 'NotARealFont',
      'fontSize': 21,
    });
    expect(style.fontFamily, isNull);
    expect(style.fontId, MottoStyle.defaultFontId);
    expect(style.fontSize, 20);

    expect(MottoStyle.fontFamilyFor('kaiti'), 'KaiTi');
    expect(MottoStyle.fontFamilyFor('missing'), isNull);
    expect(MottoStyle.normalizeFontSize(null), MottoStyle.defaultFontSize);
    expect(
      MottoStyle.fromJson(<String, dynamic>{
        'fontFamily': 'KaiTi',
        'fontSize': 20,
      }).toJson(),
      <String, dynamic>{'fontFamily': 'KaiTi', 'fontSize': 20},
    );
  });

  test('座右铭改为市场分发，旧版面板使用通用兜底卡片', () {
    expect(PluginRegistry.byId(MottoService.pluginId), isNull);
    final panels = PluginDashboardContributions
        .legacyPanelsByContributionId[MottoService.pluginId];
    expect(panels, isNotNull);
    final panel = panels!.single;
    expect(panel.id, DashboardCatalog.mottoPanelId);
    expect(panel.title, '座右铭');
    expect(panel.settingsPath, 'ui.json');
    expect(builtinFallbackCard(panel.id), isNotNull);
    expect(builtinFallbackTick(panel.id)?.action, 'motto.status');
    expect(builtinFallbackDispatcherWrapper(panel.id), isNotNull);
  });

  test('通用兜底卡的动作按间隔轮播并返回样式', () async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(
      const ['第一条', '第二条', '第三条'],
      style: const MottoStyle(fontFamily: 'KaiTi', fontSize: 20),
      intervalSeconds: 3,
    );
    var now = DateTime(2026, 1, 1, 12);
    final dispatcher = MottoCardDispatcher(service: service, now: () => now);

    Future<Map<String, Object?>> status() async {
      final result = await dispatcher.dispatch(
        'motto.status',
        const <String, Object?>{},
      );
      return (result.state['motto']! as Map).cast<String, Object?>();
    }

    var motto = await status();
    expect(motto['empty'], isFalse);
    expect(motto['text'], '第一条');
    expect(motto['fontFamily'], 'KaiTi');
    expect(motto['fontSize'], 20);

    now = now.add(const Duration(seconds: 3));
    motto = await status();
    expect(motto['text'], '第二条');

    now = now.add(const Duration(seconds: 3));
    motto = await status();
    expect(motto['text'], '第三条');

    now = now.add(const Duration(seconds: 3));
    motto = await status();
    expect(motto['text'], '第一条');

    await service.save(const []);
    motto = await status();
    expect(motto['empty'], isTrue);
    expect(motto['text'], '');
  });

  test('插件卡片的 motto.status 动作与兜底卡共用轮播计算', () async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(
      const ['第一条', '第二条'],
      style: const MottoStyle(fontFamily: 'KaiTi', fontSize: 32),
      intervalSeconds: 2,
    );
    var now = DateTime(2026, 1, 1, 12);
    final handler = MottoStatusHandler(service: service, now: () => now);
    final context = PluginInvocationContext(
      pluginId: MottoService.pluginId,
      dataDirectory: Directory.systemTemp,
    );

    var result = await handler.invoke(context, const <String, Object?>{
      'compact': true,
    });
    var motto = (result.state['motto']! as Map).cast<String, Object?>();
    expect(motto['text'], '第一条');
    expect(motto['fontFamily'], 'KaiTi');
    expect(motto['fontSize'], 16);

    now = now.add(const Duration(seconds: 2));
    result = await handler.invoke(context, const <String, Object?>{});
    motto = (result.state['motto']! as Map).cast<String, Object?>();
    expect(motto['text'], '第二条');
    expect(motto['fontSize'], 22);
  });

  testWidgets('通用兜底卡按绑定样式渲染座右铭并带编辑按钮', (tester) async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(const [
      '宁静致远',
    ], style: const MottoStyle(fontFamily: 'KaiTi', fontSize: 20));
    final dispatcher = MottoCardDispatcher(service: service);
    final controller = PluginUiController(
      pluginId: MottoService.pluginId,
      document: builtinFallbackCard(MottoService.pluginId)!,
      dispatcher: const _NoopDispatcher(),
      env: const <String, Object?>{'compact': false},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
      },
    );
    addTearDown(controller.dispose);
    await controller.load();
    final state = await dispatcher.dispatch(
      'motto.status',
      const <String, Object?>{},
    );
    controller.state.addAll(state.state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 108,
            child: PluginUiRenderer(
              pluginId: MottoService.pluginId,
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final text = tester.widget<Text>(find.text('宁静致远'));
    expect(text.style?.fontFamily, 'KaiTi');
    expect(text.style?.fontSize, 20);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
  });
}
