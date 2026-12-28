import 'dart:io';

import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/models/motto_style.dart';
import 'package:lgroup_app_kit/services/plugins/motto_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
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
    // 用户设置的字号必须原样生效；溢出交给卡片文本的 autoFit 处理。
    expect(mottoState['fontSize'], 32);

    final document = builtinFallbackCard(MottoService.pluginId)!;
    // 顶部紧凑槽位：240x140，宿主统一内边距 12/10。
    final box = await _pump(
      tester,
      document: document,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
        'motto': mottoState,
      },
      env: const <String, Object?>{'compact': true},
      width: 240,
      height: 140,
      hostPadding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    );

    // 顶部槽位是定高的：内容再长也不能撑破卡片。
    expect(tester.takeException(), isNull);
    final text = tester.widget<Text>(find.text('把复杂留给自己，把简单留给用户。'));
    expect(text.style?.fontSize, 32);
    final motto = tester.getRect(find.text('把复杂留给自己，把简单留给用户。'));
    expect(motto.top, greaterThanOrEqualTo(box.top));
    expect(motto.bottom, lessThanOrEqualTo(box.bottom));

    final button = tester.getRect(find.byType(IconButton));
    // 编辑按钮贴在内容区右缘（宿主内边距 12 + 根节点内边距 8），
    // 而不是卡片正中。
    expect(button.right, closeTo(box.right - 20, 1.5));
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
      height: 140,
      hostPadding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('座右铭'), findsOneWidget);
    expect(find.text('宁静致远'), findsOneWidget);
    final button = tester.getRect(find.byType(IconButton));
    expect(button.right, closeTo(box.right - 20, 1.5));
  });

  testWidgets('座右铭卡片：标题行贴顶、画笔收小、正文在剩余空间居中', (tester) async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(const ['宁静致远'], style: const MottoStyle(fontSize: 20));
    final dispatcher = MottoCardDispatcher(service: service);
    final result = await dispatcher.dispatch(
      'motto.status',
      const <String, Object?>{'compact': false},
    );
    final mottoState = (result.state['motto']! as Map).cast<String, Object?>();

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
      height: 140,
      hostPadding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    );

    expect(tester.takeException(), isNull);
    final title = tester.getRect(find.text('座右铭'));
    final button = tester.getRect(find.byType(IconButton));
    final motto = tester.getRect(find.text('宁静致远'));

    // 画笔收口到 20x20（compact 档是 24x24）。
    expect(button.width, closeTo(20, 0.5));
    expect(button.height, closeTo(20, 0.5));

    // 标题行贴卡片顶端：标题上缘 = 宿主内边距 10 + 根节点内边距 8。
    expect(title.top, closeTo(box.top + 18, 1.5));
    // 画笔与标题顶端对齐（不是垂直居中），并贴住内容区右缘。
    expect(button.top, closeTo(title.top, 1.5));
    expect(button.right, closeTo(box.right - 20, 1.5));

    // 正文在标题行下方的剩余空间里居中：剩余区 = 标题行底部 + gap(4)
    // 到内容区底部（宿主 10 + 根节点 8）。
    final areaTop = title.bottom + 4;
    final areaBottom = box.bottom - 18;
    expect(motto.top, greaterThan(title.bottom));
    expect((motto.center.dy - (areaTop + areaBottom) / 2).abs(), lessThan(10));
  });

  testWidgets('座右铭卡片：紧凑槽位的画笔同样收小', (tester) async {
    final service = MottoService(config: _MemoryConfig());
    await service.save(const ['宁静致远'], style: const MottoStyle(fontSize: 20));
    final dispatcher = MottoCardDispatcher(service: service);
    final result = await dispatcher.dispatch(
      'motto.status',
      const <String, Object?>{'compact': true},
    );
    final mottoState = (result.state['motto']! as Map).cast<String, Object?>();

    final document = builtinFallbackCard(MottoService.pluginId)!;
    await _pump(
      tester,
      document: document,
      state: <String, Object?>{
        'panel': <String, Object?>{'title': '座右铭'},
        'motto': mottoState,
      },
      env: const <String, Object?>{'compact': true},
      width: 240,
      height: 140,
      hostPadding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
    );

    expect(tester.takeException(), isNull);
    final button = tester.getRect(find.byType(IconButton));
    expect(button.width, closeTo(20, 0.5));
    expect(button.height, closeTo(20, 0.5));
  });

  testWidgets('text：autoFit 保留用户字号并在窄容器里等比缩小', (tester) async {
    const content = '长长长长长长长长长长长长长长长长长长';
    final document = _document(<String, Object?>{
      'type': 'column',
      'align': 'stretch',
      'padding': 'sm',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': content,
          'fontSize': 32,
          'autoFit': true,
          'maxLines': 1,
        },
      ],
    });
    final box = await _pump(
      tester,
      document: document,
      width: 160,
      height: 120,
    );

    expect(tester.takeException(), isNull);
    final text = tester.widget<Text>(find.text(content));
    expect(text.style?.fontSize, 32);
    final rect = tester.getRect(find.text(content));
    expect(rect.left, greaterThanOrEqualTo(box.left));
    expect(rect.right, lessThanOrEqualTo(box.right));
    // 32px 原文远超窄容器，缩小后应落在容器内而不是被裁掉。
    expect(rect.width, lessThanOrEqualTo(box.width - 16));
  });

  testWidgets('button：size 档位决定图标按钮的命中区', (tester) async {
    Future<Rect> pumpButton(Map<String, Object?> props) async {
      final document = _document(<String, Object?>{
        'type': 'row',
        'children': <Object?>[
          <String, Object?>{
            'type': 'button',
            'label': '',
            'icon': 'edit',
            'onTap': <String, Object?>{'action': 'test.edit'},
            ...props,
          },
        ],
      });
      await _pump(tester, document: document, width: 240);
      return tester.getRect(find.byType(IconButton));
    }

    // xs：卡片角标用，20x20。
    final xs = await pumpButton(<String, Object?>{'size': 'xs'});
    expect(xs.width, closeTo(20, 0.5));
    expect(xs.height, closeTo(20, 0.5));

    // sm / compact：24x24。
    final sm = await pumpButton(<String, Object?>{'size': 'sm'});
    expect(sm.width, closeTo(24, 0.5));
    expect(sm.height, closeTo(24, 0.5));

    final compact = await pumpButton(<String, Object?>{'compact': true});
    expect(compact.width, closeTo(24, 0.5));
    expect(compact.height, closeTo(24, 0.5));

    // md：M3 默认尺寸（40x40）。
    final md = await pumpButton(<String, Object?>{'size': 'md'});
    expect(md.width, greaterThanOrEqualTo(40));
  });

  test('插件核心：按钮 size 只接受 xs / sm / md', () {
    final ok = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{
            'type': 'button',
            'label': '',
            'icon': 'edit',
            'size': 'xs',
            'onTap': <String, Object?>{'action': 'test.edit'},
          },
        ],
      },
    });
    expect(ok.value, isNotNull);
    expect(
      ok.issues.where((issue) => issue.severity == PluginIssueSeverity.error),
      isEmpty,
    );

    final bad = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'root': <String, Object?>{
        'type': 'column',
        'children': <Object?>[
          <String, Object?>{
            'type': 'button',
            'label': '',
            'icon': 'edit',
            'size': 'huge',
            'onTap': <String, Object?>{'action': 'test.edit'},
          },
        ],
      },
    });
    expect(
      bad.issues.any(
        (issue) =>
            issue.severity == PluginIssueSeverity.error &&
            issue.message.contains('size'),
      ),
      isTrue,
    );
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
