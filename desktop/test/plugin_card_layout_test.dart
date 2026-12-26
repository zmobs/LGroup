import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

class _Noop implements PluginActionDispatcher {
  const _Noop();
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async => const PluginActionResult();
}

PluginUiDocument _doc(String path, {Set<String>? allowed}) {
  final result = parsePluginUiDocument(
    jsonDecode(File(path).readAsStringSync()),
    allowedActions: allowed,
  );
  expect(result.issues.where((i) => i.isError), isEmpty, reason: path);
  return result.value!;
}

Future<void> _pump(
  WidgetTester tester,
  PluginUiDocument doc,
  Map<String, Object?> state,
  double height, {
  bool compact = true,
  double width = 220,
  Map<String, Object?>? env,
}) async {
  final controller = PluginUiController(
    pluginId: 'test',
    document: doc,
    dispatcher: const _Noop(),
    env: <String, Object?>{
      'compact': compact,
      // 与真实卡片宿主一致：槽位尺寸去掉卡片边框与宿主内边距。
      'width': width - 2,
      'height': height - 18,
      ...?env,
    },
    initialState: state,
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: height,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: PluginUiRenderer(
              pluginId: 'test',
              controller: controller,
              node: doc.root,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }
  testWidgets('deepseek card compact fits', (tester) async {
    final doc = _doc(
      '$pluginSourceRoot/com.dobuilder.deepseek_peak/card.json',
      allowed: kDashboardHostActions,
    );
    final state = <String, Object?>{
      'panel': <String, Object?>{'title': 'DeepSeek 时段'},
      'headline': '当前高峰时段',
      'tone': 'warning',
      'icon': 'warning',
      'accent': '#E6A23C',
      'background': '#FAEDDC',
      'progress': 0.42,
      'detail': '较高负载，建议避开高峰时段使用',
      'remainingLabel': '距离空闲还有',
      'switchAt': DateTime.now()
          .add(const Duration(hours: 2, minutes: 30))
          .millisecondsSinceEpoch,
      'switchText': '下次切换：今天 14:30',
    };
    await _pump(tester, doc, state, 116);
    expect(tester.takeException(), isNull);
    // 顶部实时面板（窄槽位）：标题与倒计时可见，次要说明行让位给 tooltip。
    expect(find.text('DeepSeek 时段'), findsOneWidget);
    expect(find.text('较高负载，建议避开高峰时段使用'), findsNothing);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, closeTo(0.42, 0.0001));
    expect(progress.color, const Color(0xFFE6A23C));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).color ==
                const Color(0xFFFAEDDC),
      ),
      findsOneWidget,
    );

    // 旧版宿主不注入 env.width / env.height 时保持原行为：说明行仍可见。
    await _pump(
      tester,
      doc,
      state,
      116,
      env: <String, Object?>{'width': null, 'height': null},
    );
    expect(tester.takeException(), isNull);
    expect(find.text('较高负载，建议避开高峰时段使用'), findsOneWidget);

    // 顶部槽位变宽且有余量时（300px 宽、130px 高），说明行恢复显示。
    await _pump(tester, doc, state, 130, width: 300);
    expect(tester.takeException(), isNull);
    expect(find.text('较高负载，建议避开高峰时段使用'), findsOneWidget);

    // 同卡片在数据大盘页按完整尺寸渲染，长文案也不能溢出。
    await _pump(tester, doc, state, 168, compact: false);
    expect(tester.takeException(), isNull);
    expect(find.text('距离空闲还有'), findsOneWidget);
    expect(find.text('下次切换：今天 14:30'), findsOneWidget);
    // 页面卡片窄列（220px）同样隐藏次要说明；宽列（300px）恢复。
    expect(find.text('较高负载，建议避开高峰时段使用'), findsNothing);
    await _pump(tester, doc, state, 168, compact: false, width: 300);
    expect(tester.takeException(), isNull);
    expect(find.text('较高负载，建议避开高峰时段使用'), findsOneWidget);
  });

  testWidgets('system info compact fits', (tester) async {
    final doc = _doc(
      '$pluginSourceRoot/com.dobuilder.system_info/card.json',
      allowed: kDashboardHostActions,
    );
    await _pump(tester, doc, <String, Object?>{
      'panel': <String, Object?>{'title': '系统信息'},
      'metrics': <String, Object?>{
        'system_info': <String, Object?>{
          'cpu': {'ratio': 0.42, 'status': 'normal'},
          'gpu': {'ratio': 0.75, 'status': 'warning'},
          'memory': {'ratio': 0.9, 'status': 'error'},
        },
      },
    }, 116);
    expect(tester.takeException(), isNull);
    expect(find.text('系统信息'), findsOneWidget);
  });

  testWidgets('opencode window compact fits', (tester) async {
    final doc = _doc(
      '$pluginSourceRoot/com.dobuilder.opencode/card_window.json',
      allowed: kDashboardHostActions,
    );
    await _pump(tester, doc, <String, Object?>{
      'panel': <String, Object?>{'title': '5 小时额度'},
      'metric': {
        'ratio': 0.42,
        'status': 'normal',
        'expiresAtLabel': '12-24 18:00',
      },
    }, 116);
    expect(tester.takeException(), isNull);
    expect(find.text('5 小时额度'), findsOneWidget);
  });

  testWidgets('motto card compact fits and switches with a vertical slide', (
    tester,
  ) async {
    final doc = _doc(
      '$pluginSourceRoot/com.dobuilder.motto/card.json',
      allowed: kDashboardHostActions,
    );
    final state = <String, Object?>{
      'panel': <String, Object?>{'title': '座右铭'},
      'motto': <String, Object?>{
        'empty': false,
        'text': '把复杂留给自己，把简单留给用户。',
        'fontFamily': 'KaiTi',
        'fontSize': 16.0,
        'intervalSeconds': 15,
      },
    };
    await _pump(tester, doc, state, 116);
    expect(tester.takeException(), isNull);
    expect(find.text('座右铭'), findsOneWidget);
    final text = tester.widget<Text>(find.text('把复杂留给自己，把简单留给用户。'));
    expect(text.style?.fontFamily, 'KaiTi');
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    // 轮播切换走上下方向的 slide（不是整块淡入淡出）。
    expect(find.byType(SlideTransition), findsWidgets);

    await _pump(tester, doc, state, 168, compact: false);
    expect(tester.takeException(), isNull);
    expect(find.text('座右铭'), findsOneWidget);
    expect(find.text('把复杂留给自己，把简单留给用户。'), findsOneWidget);
    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
  });

  testWidgets('opencode summary compact fits', (tester) async {
    final doc = _doc(
      '$pluginSourceRoot/com.dobuilder.opencode/card_summary.json',
      allowed: kDashboardHostActions,
    );
    await _pump(tester, doc, <String, Object?>{
      'panel': <String, Object?>{'title': '额度汇总'},
      'metrics': <String, Object?>{
        'opencode_quota': <String, Object?>{
          'rolling': {
            'usedPercent': {
              'label': '5 小时额度',
              'ratio': 0.42,
              'status': 'normal',
              'expiresAtLabel': '12-24 18:00',
            },
          },
          'weekly': {
            'usedPercent': {
              'label': '本周额度',
              'ratio': 0.75,
              'status': 'warning',
              'expiresAtLabel': '12-27 09:00',
            },
          },
          'monthly': {
            'usedPercent': {
              'label': '本月额度',
              'ratio': 0.9,
              'status': 'error',
              'expiresAtLabel': '01-01 00:00',
            },
          },
        },
      },
    }, 116);
    expect(tester.takeException(), isNull);
    // 汇总面板必须同时展示标题、三个指标与各自到期时间。
    expect(find.text('额度汇总'), findsOneWidget);
    expect(find.text('5 小时额度'), findsOneWidget);
    expect(find.text('本周额度'), findsOneWidget);
    expect(find.text('本月额度'), findsOneWidget);
    expect(find.text('12-24 18:00'), findsOneWidget);
    expect(find.text('12-27 09:00'), findsOneWidget);
    expect(find.text('01-01 00:00'), findsOneWidget);
  });

  test('官方卡片的紧凑态都要能取到面板标题', () {
    for (final name in <String>[
      'com.dobuilder.deepseek_peak/card.json',
      'com.dobuilder.motto/card.json',
      'com.dobuilder.opencode/card_summary.json',
      'com.dobuilder.opencode/card_window.json',
      'com.dobuilder.system_info/card.json',
    ]) {
      final raw = File('$pluginSourceRoot/$name').readAsStringSync();
      expect(raw, contains('state.panel.title'), reason: name);
    }
  });
}
