import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:lgroup_app_kit/modules/dashboard/domain/dashboard_card_size.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_registry.dart';
import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/plugin_source.dart';

class _RecordingDispatcher implements PluginActionDispatcher {
  final List<String> actions = <String>[];

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    actions.add(action);
    return const PluginActionResult();
  }
}

PluginUiDocument _parseCard(String path) {
  final result = parsePluginUiDocument(
    jsonDecode(File(path).readAsStringSync()),
    allowedActions: kDashboardHostActions,
  );
  expect(result.issues.where((issue) => issue.isError), isEmpty, reason: path);
  return result.value!;
}

const Key _surfaceKey = Key('card-paint-surface');

Future<PluginUiController> _pumpOfficialCard(
  WidgetTester tester, {
  required PluginUiDocument doc,
  required Map<String, Object?> state,
  required double width,
  required double height,
  bool compact = true,
  PluginActionDispatcher? dispatcher,
}) async {
  final controller = PluginUiController(
    pluginId: 'contract',
    document: doc,
    dispatcher: dispatcher ?? _RecordingDispatcher(),
    env: <String, Object?>{
      'compact': compact,
      'sizeClass': DashboardCardSizeContract.resolveSizeClass(
        width,
        height,
      ).wire,
      'width': width - 24,
      'height': height - 20,
    },
    initialState: state,
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: _surfaceKey,
            child: SizedBox(
              width: width,
              height: height,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: PluginUiRenderer(
                  pluginId: 'contract',
                  controller: controller,
                  node: doc.root,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 统计卡片子树实际绘制到画布上的像素数。
///
/// 组件树里“找得到 Text”不代表它被真正画出来；漏写 paint 的渲染对象会
/// 让整张卡片静默空白。这里要求卡片区域至少有一批不透明像素。
Future<int> _paintedPixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_surfaceKey),
  );
  final data = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return bytes;
  });
  expect(data, isNotNull, reason: '卡片未能生成像素快照');
  final bytes = data!.buffer.asUint8List();
  var painted = 0;
  for (var i = 3; i < bytes.length; i += 4) {
    if (bytes[i] > 0) {
      painted++;
    }
  }
  return painted;
}

void main() {
  testWidgets('所有官方卡片在紧凑/页面槽位都真正绘制出内容', (tester) async {
    if (!pluginSourceAvailable) {
      return;
    }
    final cases = <({String path, Map<String, Object?> state})>[
      (
        path: '$pluginSourceRoot/com.dobuilder.deepseek_peak/card.json',
        state: <String, Object?>{
          'panel': <String, Object?>{'title': 'DeepSeek 时段'},
          'headline': '当前高峰时段',
          'tone': 'warning',
          'icon': 'warning',
          'accent': '#E6A23C',
          'background': '#FAEDDC',
          'progress': 0.42,
          'detail': '较高负载',
          'remainingLabel': '距离空闲还有',
          'switchAt': DateTime.now()
              .add(const Duration(hours: 2))
              .millisecondsSinceEpoch,
          'switchText': '下次切换：今天 14:30',
        },
      ),
      (
        path: '$pluginSourceRoot/com.dobuilder.motto/card.json',
        state: <String, Object?>{
          'panel': <String, Object?>{'title': '座右铭'},
          'motto': <String, Object?>{
            'empty': false,
            'text': '把复杂留给自己，把简单留给用户。',
            'fontFamily': 'KaiTi',
            'fontSize': 16.0,
            'intervalSeconds': 15,
          },
        },
      ),
      (
        path: '$pluginSourceRoot/com.dobuilder.system_info/card.json',
        state: <String, Object?>{
          'panel': <String, Object?>{'title': '系统信息'},
          'metrics': <String, Object?>{
            'system_info': <String, Object?>{
              'cpu': <String, Object?>{'ratio': 0.42, 'status': 'normal'},
              'gpu': <String, Object?>{'ratio': 0.75, 'status': 'warning'},
              'memory': <String, Object?>{'ratio': 0.9, 'status': 'error'},
            },
          },
        },
      ),
      (
        path: '$pluginSourceRoot/com.dobuilder.opencode/card_window.json',
        state: <String, Object?>{
          'panel': <String, Object?>{'title': '5 小时额度'},
          'metric': <String, Object?>{
            'ratio': 0.42,
            'status': 'normal',
            'expiresAtLabel': '12-24 18:00',
          },
        },
      ),
      (
        path: '$pluginSourceRoot/com.dobuilder.opencode/card_summary.json',
        state: <String, Object?>{
          'panel': <String, Object?>{'title': '额度汇总'},
          'metrics': <String, Object?>{
            'opencode_quota': <String, Object?>{
              'rolling': <String, Object?>{
                'usedPercent': <String, Object?>{
                  'label': '5 小时额度',
                  'ratio': 0.42,
                  'status': 'normal',
                  'expiresAtLabel': '12-24 18:00',
                },
              },
              'weekly': <String, Object?>{
                'usedPercent': <String, Object?>{
                  'label': '本周额度',
                  'ratio': 0.75,
                  'status': 'warning',
                  'expiresAtLabel': '12-27 09:00',
                },
              },
              'monthly': <String, Object?>{
                'usedPercent': <String, Object?>{
                  'label': '本月额度',
                  'ratio': 0.9,
                  'status': 'error',
                  'expiresAtLabel': '01-01 00:00',
                },
              },
            },
          },
        },
      ),
    ];

    for (final entry in cases) {
      final doc = _parseCard(entry.path);
      for (final scenario in <({bool compact, double width, double height})>[
        (compact: true, width: 240, height: 140),
        (compact: false, width: 320, height: 168),
      ]) {
        await _pumpOfficialCard(
          tester,
          doc: doc,
          state: entry.state,
          width: scenario.width,
          height: scenario.height,
          compact: scenario.compact,
        );
        expect(tester.takeException(), isNull, reason: entry.path);
        final painted = await _paintedPixels(tester);
        expect(
          painted,
          greaterThan(50),
          reason: '${entry.path} compact=${scenario.compact} 没有绘制出内容',
        );
      }
    }
  });

  testWidgets('官方卡片操作按钮可命中并派发动作', (tester) async {
    if (!pluginSourceAvailable) {
      return;
    }
    final motto = _parseCard('$pluginSourceRoot/com.dobuilder.motto/card.json');
    final mottoDispatcher = _RecordingDispatcher();
    await _pumpOfficialCard(
      tester,
      doc: motto,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
        'motto': <String, Object?>{
          'empty': false,
          'text': '把复杂留给自己，把简单留给用户。',
          'fontFamily': 'KaiTi',
          'fontSize': 16.0,
          'intervalSeconds': 15,
        },
      },
      width: 240,
      height: 140,
      dispatcher: mottoDispatcher,
    );
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pump();
    expect(mottoDispatcher.actions, contains('dashboard.open_settings'));

    final deepseek = _parseCard(
      '$pluginSourceRoot/com.dobuilder.deepseek_peak/card.json',
    );
    final deepseekDispatcher = _RecordingDispatcher();
    await _pumpOfficialCard(
      tester,
      doc: deepseek,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': 'DeepSeek 时段'},
        'headline': '当前高峰时段',
        'tone': 'warning',
        'icon': 'warning',
        'accent': '#E6A23C',
        'background': '#FAEDDC',
        'progress': 0.42,
        'detail': '较高负载',
        'remainingLabel': '距离空闲还有',
        'switchAt': DateTime.now()
            .add(const Duration(hours: 2))
            .millisecondsSinceEpoch,
        'switchText': '下次切换：今天 14:30',
      },
      width: 240,
      height: 140,
      dispatcher: deepseekDispatcher,
    );
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    expect(deepseekDispatcher.actions, contains('dashboard.open_settings'));
  });

  test('自研 RenderBox 必须继承已验证的 proxy 或显式实现绘制与命中测试', () {
    final roots = <String>['../core/app_kit/lib', 'lib'];
    final offenders = <String>[];
    for (final root in roots) {
      final directory = Directory(root);
      if (!directory.existsSync()) {
        continue;
      }
      for (final entity in directory.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) {
          continue;
        }
        final source = entity.readAsStringSync();
        final extendsRawRenderBox =
            RegExp(r'extends Render(Box|Object)\b').hasMatch(source) ||
            source.contains('RenderObjectWithChildMixin<');
        if (!extendsRawRenderBox) {
          continue;
        }
        final safeProxy = source.contains('extends RenderProxyBox');
        final hasPaint = source.contains('void paint(');
        final hasHitTest = source.contains('hitTestChildren(');
        if (!safeProxy && !(hasPaint && hasHitTest)) {
          offenders.add(entity.path);
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '以下渲染对象直接继承 RenderBox 却缺少 paint/hitTestChildren：'
          '${offenders.join(', ')}',
    );
  });

  test('卡片注册表按 owner 隔离卸载，不误伤其他插件', () {
    final doc = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{'type': 'text', 'text': 'x'},
    }).value!;
    final binding = DashboardCardUiBinding(pluginId: 'p', card: doc);
    DashboardCardRegistry.registerDslForOwner('plugin.a', 'panel_a', binding);
    DashboardCardRegistry.registerDslForOwner('plugin.b', 'panel_b', binding);
    DashboardCardRegistry.registerDsl('panel_builtin', binding);
    addTearDown(() {
      DashboardCardRegistry.unregisterOwner('plugin.a');
      DashboardCardRegistry.unregisterOwner('plugin.b');
      DashboardCardRegistry.unregisterDsl('panel_builtin');
    });

    expect(DashboardCardRegistry.ownerOf('panel_a'), 'plugin.a');
    DashboardCardRegistry.unregisterOwner('plugin.a');
    expect(DashboardCardRegistry.dslFor('panel_a'), isNull);
    expect(DashboardCardRegistry.dslFor('panel_b'), isNotNull);
    expect(DashboardCardRegistry.dslFor('panel_builtin'), isNotNull);
    expect(DashboardCardRegistry.ownerOf('panel_builtin'), isNull);

    DashboardCardRegistry.unregisterOwner('plugin.b');
    expect(DashboardCardRegistry.dslFor('panel_b'), isNull);
    expect(DashboardCardRegistry.dslFor('panel_builtin'), isNotNull);
  });
}
