import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import 'support/plugin_source.dart';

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

/// 网址收藏的声明式页面：分组列表 + 新增/编辑弹窗。
///
/// 这里直接渲染包内 `ui.json`，守住「表头行/图标绑定/弹窗开关」这几处只有
/// 真正交给渲染器才会暴露的问题。
void main() {
  if (!pluginSourceAvailable) {
    test('缺少 ../../lg-plugin', () {}, skip: 'lg-plugin 未检出，跳过官方插件包用例');
    return;
  }

  testWidgets('网址收藏页面按分组渲染，并可用 form.editOpen 打开编辑弹窗', (tester) async {
    final raw = File(pluginSourcePath('com.dobuilder.web_bookmarks', 'ui.json'))
        .readAsStringSync();
    final parsed = parsePluginUiDocument(
      jsonDecode(raw),
      allowedActions: const <String>{
        'web_bookmarks.load',
        'web_bookmarks.save',
        'web_bookmarks.delete',
        'web_bookmarks.open',
        'web_bookmarks.select',
        'ui.set_form',
        'ui.close',
      },
    );
    expect(parsed.issues, isEmpty);
    final document = parsed.value!;

    final controller = PluginUiController(
      pluginId: 'com.dobuilder.web_bookmarks',
      document: document,
      dispatcher: const _NoopDispatcher(),
      initialState: <String, Object?>{
        'count': 2,
        'groupCount': 2,
        'rows': <Object?>[
          <String, Object?>{
            'rowKey': 'group-0',
            'isHeader': true,
            'hasIcon': false,
            'label': '工作 · 1',
            'id': '',
            'title': '',
            'url': '',
            'group': '工作',
          },
          <String, Object?>{
            'rowKey': 'bookmark-b1',
            'isHeader': false,
            'hasIcon': false,
            'icon': null,
            'label': '',
            'id': 'b1',
            'title': '示例站点',
            'url': 'https://example.com',
            'group': '工作',
          },
          <String, Object?>{
            'rowKey': 'group-1',
            'isHeader': true,
            'hasIcon': false,
            'label': '未分组 · 1',
            'id': '',
            'title': '',
            'url': '',
            'group': '',
          },
          <String, Object?>{
            'rowKey': 'bookmark-b2',
            'isHeader': false,
            'hasIcon': false,
            'icon': null,
            'label': '',
            'id': 'b2',
            'title': '另一个站点',
            'url': 'https://another.example',
            'group': '',
          },
        ],
      },
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 760,
            height: 900,
            child: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => PluginUiRenderer(
                  pluginId: 'com.dobuilder.web_bookmarks',
                  controller: controller,
                  node: document.root,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('工作 · 1'), findsOneWidget);
    expect(find.text('示例站点'), findsOneWidget);
    expect(find.text('未分组 · 1'), findsOneWidget);
    expect(find.text('新增网址'), findsOneWidget);

    // 编辑按钮的动作（web_bookmarks.select）会给编辑表单 + editOpen 赋值。
    controller.setFormValue('form.editOpen', true);
    controller.setFormValue('form.editId', 'b1');
    controller.setFormValue('form.title', '示例站点');
    controller.setFormValue('form.url', 'https://example.com');
    controller.setFormValue('form.group', '工作');
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('新增 / 编辑网址'), findsOneWidget);
    expect(find.text('示例站点'), findsWidgets);

    controller.setFormValue('form.editOpen', false);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
