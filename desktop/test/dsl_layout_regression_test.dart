import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/motto_style.dart';
import 'package:lgroup_app_kit/services/plugins/motto_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_tokens.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup/composition/builtin_dashboard_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// `testWidgets` 的异步步骤里真实文件 IO 可能永远不完成，座右铭测试用内存配置。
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

PluginUiDocument _document(Map<String, Object?> root) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

/// 渲染一段 DSL 文档，返回它在屏幕上的矩形。
///
/// [hostPadding] 用来模拟卡片宿主的内边距（紧凑槽位 10/8，页面 12/10）。
Future<Rect> _pump(
  WidgetTester tester, {
  required PluginUiDocument document,
  Map<String, Object?> state = const <String, Object?>{},
  Map<String, Object?> env = const <String, Object?>{},
  double width = 240,
  double height = 400,
  EdgeInsets hostPadding = EdgeInsets.zero,
}) async {
  final key = GlobalKey();
  final controller = PluginUiController(
    pluginId: 'test',
    document: document,
    dispatcher: const _NoopDispatcher(),
    env: <String, Object?>{'brightness': 'light', 'compact': false, ...env},
    initialState: state,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            key: key,
            width: width,
            height: height,
            child: Padding(
              padding: hostPadding,
              child: PluginUiRenderer(
                pluginId: 'test',
                controller: controller,
                node: document.root,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return tester.getRect(find.byKey(key));
}

void main() {
  testWidgets('row：尾部图标按钮按自然宽度贴在行尾', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'row',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '标题', 'flex': 1},
        <String, Object?>{
          'type': 'button',
          'label': '',
          'icon': 'edit',
          'compact': true,
          'onTap': <String, Object?>{'action': 'test.edit'},
        },
      ],
    });
    final box = await _pump(tester, document: document, width: 240);

    expect(find.byIcon(Icons.edit_outlined), findsOneWidget);
    final button = tester.getRect(find.byType(IconButton));
    final title = tester.getRect(find.text('标题'));
    // 按钮整体贴在行尾（不再是右半区的左端 / 卡片正中）。
    expect(button.right, closeTo(box.right, 0.5));
    // 标题吃掉剩余宽度（末尾留出默认 gap）。
    expect(title.left, closeTo(box.left, 0.5));
    expect(title.right, lessThanOrEqualTo(button.left));
  });

  testWidgets('row：按钮组不被弹性摊开（justify=end 时相邻）', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'row',
      'justify': 'end',
      'gap': 'sm',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '取消',
          'variant': 'text',
          'onTap': <String, Object?>{'action': 'test.cancel'},
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'variant': 'primary',
          'onTap': <String, Object?>{'action': 'test.save'},
        },
      ],
    });
    final box = await _pump(tester, document: document, width: 240);

    final cancel = tester.getRect(find.widgetWithText(TextButton, '取消'));
    final save = tester.getRect(find.widgetWithText(FilledButton, '保存'));
    // 两个按钮相邻：间距等于声明的 gap（sm = 8），而不是各占半行。
    expect(save.left - cancel.right, closeTo(8, 1.5));
    expect(save.right, closeTo(box.right, 0.5));
  });

  testWidgets('row/column：未声明 gap 时按默认 md 排布', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '第一行'},
        <String, Object?>{'type': 'text', 'text': '第二行'},
      ],
    });
    await _pump(tester, document: document, width: 240);

    final first = tester.getRect(find.text('第一行'));
    final second = tester.getRect(find.text('第二行'));
    // 默认间距是 md（12px）：引擎行为固定下来，别让插件包各自猜。
    expect(second.top - first.bottom, closeTo(12, 0.5));
  });

  testWidgets('座右铭卡片：编辑按钮贴右、正文不溢出槽位', (tester) async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(const [
      '把复杂留给自己，把简单留给用户。',
    ], style: const MottoStyle(fontSize: 32));
    final dispatcher = MottoCardDispatcher(service: service);
    final result = await dispatcher.dispatch(
      'motto.status',
      const <String, Object?>{'compact': true},
    );
    final mottoState = (result.state['motto']! as Map).cast<String, Object?>();
    // 紧凑槽位只有 108px：字号按槽位封顶，避免正文整块溢出卡片。
    expect(mottoState['fontSize'], 16);

    final document = builtinFallbackCard(MottoService.pluginId)!;
    // 顶部紧凑槽位：240x108，宿主内边距 10/8。
    final box = await _pump(
      tester,
      document: document,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
        'motto': mottoState,
      },
      env: const <String, Object?>{'compact': true},
      width: 240,
      height: 108,
      hostPadding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
    );

    // 顶部槽位是定高的：内容再长也不能撑破卡片。
    expect(tester.takeException(), isNull);
    final motto = tester.getRect(find.text('把复杂留给自己，把简单留给用户。'));
    expect(motto.bottom, lessThanOrEqualTo(box.bottom));

    final button = tester.getRect(find.byType(IconButton));
    // 编辑按钮贴在内容区右缘（宿主内边距 10 + 根节点内边距 8），
    // 而不是卡片正中。
    expect(button.right, closeTo(box.right - 18, 1.5));
    expect(button.left, greaterThan(box.left + 240 / 2));
  });

  testWidgets('座右铭卡片：页面槽位下标题行与正文都在卡内', (tester) async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(const ['宁静致远'], style: const MottoStyle(fontSize: 20));
    final dispatcher = MottoCardDispatcher(service: service);
    final result = await dispatcher.dispatch(
      'motto.status',
      const <String, Object?>{'compact': false},
    );
    final mottoState = (result.state['motto']! as Map).cast<String, Object?>();
    expect(mottoState['fontSize'], 20);

    final document = builtinFallbackCard(MottoService.pluginId)!;
    final box = await _pump(
      tester,
      document: document,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
        'motto': mottoState,
      },
      env: const <String, Object?>{'compact': false},
      width: 320,
      height: 168,
      hostPadding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('座右铭'), findsOneWidget);
    expect(find.text('宁静致远'), findsOneWidget);
    final button = tester.getRect(find.byType(IconButton));
    expect(button.right, closeTo(box.right - 20, 1.5));
  });

  test('颜色通道支持 8 位 hex（含 alpha）', () {
    expect(pluginHexColor('#E1EFEB'), const Color(0xFFE1EFEB));
    expect(pluginHexColor('E1EFEB'), const Color(0xFFE1EFEB));
    expect(pluginHexColor('#E1EFEB80'), const Color(0x80E1EFEB));
    expect(pluginHexColor('#12345'), isNull);
    expect(pluginHexColor('not-a-color'), isNull);
  });

  testWidgets('宿主把真实表面色注入 env', (tester) async {
    late Map<String, Object?> env;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: Builder(
          builder: (context) {
            env = pluginThemeEnv(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(env['brightness'], 'light');
    expect(env['surface'], matches(RegExp(r'^#[0-9A-F]{6}$')));
    expect(env['onSurface'], matches(RegExp(r'^#[0-9A-F]{6}$')));
  });

  test('插件核心：8 位 hex 通过校验，column 里的 flex 给警告', () {
    final ok = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'background': '#E1EFEB80',
        'children': <Object?>[],
      },
    });
    expect(ok.value, isNotNull);
    expect(
      ok.issues.where((issue) => issue.severity == PluginIssueSeverity.error),
      isEmpty,
    );

    final warned = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'x', 'flex': 1},
        ],
      },
    });
    expect(
      warned.issues.any(
        (issue) =>
            issue.severity == PluginIssueSeverity.warning &&
            issue.message.contains('column'),
      ),
      isTrue,
    );
  });
}
