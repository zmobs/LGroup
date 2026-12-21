import 'package:do_builder/composition/builtin_dashboard_cards.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
  testWidgets('音乐卡片用通用组件渲染曲目、全宽进度条与图标按钮', (tester) async {
    final binding = musicDashboardCardBinding();
    final dispatcher = _RecordingDispatcher();
    final controller = PluginUiController(
      pluginId: 'builtin.music',
      document: binding.card!,
      dispatcher: dispatcher,
      env: const <String, Object?>{'compact': false},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '正在播放'},
        'music': <String, Object?>{
          'empty': false,
          'title': '夜曲',
          'artist': '周杰伦',
          'progress': 0.25,
          'time': '0:30 / 2:00',
          'playIcon': 'pause',
        },
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 168,
            child: PluginUiRenderer(
              pluginId: 'builtin.music',
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('正在播放'), findsOneWidget);
    expect(find.text('夜曲'), findsOneWidget);
    expect(find.text('周杰伦'), findsOneWidget);
    expect(find.text('0:30 / 2:00'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byTooltip('上一首'), findsOneWidget);
    expect(find.byTooltip('下一首'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

    await tester.tap(find.byTooltip('播放 / 暂停'));
    await tester.pumpAndSettle();
    expect(dispatcher.actions, ['music.toggle']);
  });

  testWidgets('音乐卡片空态展示简短短语且不展示进度条', (tester) async {
    final binding = musicDashboardCardBinding();
    final controller = PluginUiController(
      pluginId: 'builtin.music',
      document: binding.card!,
      dispatcher: _RecordingDispatcher(),
      env: const <String, Object?>{'compact': true},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '正在播放'},
        'music': <String, Object?>{
          'empty': true,
          'title': '',
          'artist': '',
          'progress': 0.0,
          'time': '',
          'playIcon': 'play',
        },
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 220,
            height: 108,
            child: PluginUiRenderer(
              pluginId: 'builtin.music',
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没在播放音乐'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('音乐卡片其宽度铺满卡片，进度条不再被控制按钮挤到右侧', (tester) async {
    final binding = musicDashboardCardBinding();
    final controller = PluginUiController(
      pluginId: 'builtin.music',
      document: binding.card!,
      dispatcher: _RecordingDispatcher(),
      env: const <String, Object?>{'compact': false},
      initialState: <String, Object?>{
        'panel': <String, Object?>{'title': '正在播放'},
        'music': <String, Object?>{
          'empty': false,
          'title': '夜曲',
          'artist': '周杰伦',
          'progress': 0.25,
          'time': '0:30 / 2:00',
          'playIcon': 'play',
        },
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 168,
            child: PluginUiRenderer(
              pluginId: 'builtin.music',
              controller: controller,
              node: controller.document.root,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = tester.getSize(find.byType(LinearProgressIndicator));
    expect(bar.width, 320);
  });
}
