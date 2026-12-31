import 'dart:async';
import 'dart:convert';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_renderer.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_tokens.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDispatcher implements PluginActionDispatcher {
  final List<({String action, Map<String, Object?> params})> calls =
      <({String action, Map<String, Object?> params})>[];
  final Map<String, PluginActionResult Function(Map<String, Object?>)>
  handlers = <String, PluginActionResult Function(Map<String, Object?>)>{};

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    calls.add((action: action, params: params));
    final handler = handlers[action];
    return handler == null ? const PluginActionResult() : handler(params);
  }
}

PluginUiDocument _document(
  Map<String, Object?> root, {
  Map<String, Object?>? onLoad,
}) {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'onLoad': ?onLoad,
    'root': root,
  });
  expect(result.value, isNotNull, reason: result.issues.join('\n'));
  return result.value!;
}

Future<void> _pump(
  WidgetTester tester, {
  required PluginUiDocument document,
  required PluginActionDispatcher dispatcher,
  Map<String, Object?> initialState = const <String, Object?>{},
  Map<String, Object?> initialForm = const <String, Object?>{},
  VoidCallback? onClose,
  ImageProvider? Function(String relativePath)? imageResolver,
  void Function(PluginUiController controller)? onControllerReady,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PluginPageHost(
          pluginId: 'test',
          document: document,
          dispatcher: dispatcher,
          initialState: initialState,
          initialForm: initialForm,
          onClose: onClose,
          imageResolver: imageResolver,
          onControllerReady: onControllerReady,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('文本绑定 state', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.name'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'name': '你好'},
    );
    expect(find.text('你好'), findsOneWidget);
  });

  testWidgets('按钮动作参数按表单值解析', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'textField',
          'bind': 'form.name',
          'label': '名称',
          'testKey': 'name',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'variant': 'primary',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'name': '{{form.name}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'name': 'abc'},
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:name:input')),
      'xyz',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(dispatcher.calls.single.action, 'test.save');
    expect(dispatcher.calls.single.params['name'], 'xyz');
  });

  testWidgets('disabledIf 条件成立时按钮不可用', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '清空记录',
          'onTap': <String, Object?>{'action': 'test.clear'},
          'disabledIf': <String, Object?>{'path': 'state.count', 'equals': 0},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'count': 0},
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '清空记录'))
          .onPressed,
      isNull,
    );
  });

  testWidgets('disabledIf 条件不成立时按钮可用', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '清空记录',
          'onTap': <String, Object?>{'action': 'test.clear'},
          'disabledIf': <String, Object?>{'path': 'state.count', 'equals': 0},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'count': 3},
    );
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '清空记录'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('onLoad 用返回的 form 初始化页面', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['test.load'] = (_) =>
          const PluginActionResult(form: <String, Object?>{'name': 'init'});
    final document = _document(
      <String, Object?>{
        'type': 'textField',
        'bind': 'form.name',
        'label': '名称',
        'testKey': 'name',
      },
      onLoad: <String, Object?>{'action': 'test.load'},
    );
    await _pump(tester, document: document, dispatcher: dispatcher);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('plugin:test:name:input')),
    );
    expect(field.controller?.text, 'init');
  });

  testWidgets('动作失败显示错误条与重试', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['test.load'] = (_) => const PluginActionResult.failure('加载失败');
    final document = _document(
      <String, Object?>{'type': 'text', 'text': '内容'},
      onLoad: <String, Object?>{'action': 'test.load'},
    );
    await _pump(tester, document: document, dispatcher: dispatcher);
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('repeater 增加与编辑条目', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'repeater',
          'bind': 'form.items',
          'testKey': 'items',
          'minItems': 1,
          'maxItems': 3,
          'item': <String, Object?>{'type': 'textField', 'bind': 'item'},
          'addLabel': '添加一条',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'items': '{{form.items}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{
        'items': <Object?>['a'],
      },
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('plugin:test:items-add')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));

    await tester.enterText(find.byType(TextField).last, 'b');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(dispatcher.calls.single.params['items'], <String>['a', 'b']);
  });

  testWidgets('未知组件渲染占位，不崩溃', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'mystery'},
        <String, Object?>{'type': 'text', 'text': '还能看'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(find.textContaining('未知组件'), findsOneWidget);
    expect(find.text('还能看'), findsOneWidget);
  });

  testWidgets('动作返回 close 时回调关闭', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['test.save'] = (_) => const PluginActionResult(close: true);
    var closed = false;
    final document = _document(<String, Object?>{
      'type': 'button',
      'label': '保存',
      'onTap': <String, Object?>{'action': 'test.save'},
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      onClose: () => closed = true,
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });

  testWidgets('image 组件通过 imageResolver 解析包内资源', (tester) async {
    final provider = MemoryImage(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    final requested = <String>[];
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'image', 'src': 'logo.png', 'height': 'sm'},
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      imageResolver: (relativePath) {
        requested.add(relativePath);
        return provider;
      },
    );
    expect(requested, <String>['logo.png']);
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, same(provider));
  });

  testWidgets('checkbox 写入表单并可被按钮读取', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'checkbox',
          'bind': 'form.agree',
          'label': '同意',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'agree': '{{form.agree}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'agree': false},
    );
    await tester.tap(find.text('同意'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.params['agree'], isTrue);
  });

  testWidgets('segmented 切换表单值并驱动 visibleIf', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'segmented',
          'bind': 'form.view',
          'options': <Object?>[
            <String, Object?>{'label': '条目', 'value': 'entries'},
            <String, Object?>{'label': '源码', 'value': 'source'},
          ],
        },
        <String, Object?>{
          'type': 'text',
          'text': '条目视图',
          'visibleIf': <String, Object?>{
            'path': 'form.view',
            'equals': 'entries',
          },
        },
        <String, Object?>{
          'type': 'text',
          'text': '源码视图',
          'visibleIf': <String, Object?>{
            'path': 'form.view',
            'equals': 'source',
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialForm: const <String, Object?>{'view': 'entries'},
    );
    expect(find.text('条目视图'), findsOneWidget);
    expect(find.text('源码视图'), findsNothing);
    await tester.tap(find.text('源码'));
    await tester.pumpAndSettle();
    expect(find.text('条目视图'), findsNothing);
    expect(find.text('源码视图'), findsOneWidget);
  });

  testWidgets('dialog 按 form 绑定弹出，关闭后写回 false', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['test.open'] = (_) =>
          const PluginActionResult(form: <String, Object?>{'dialogOpen': true});
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '打开',
          'onTap': <String, Object?>{'action': 'test.open'},
        },
        <String, Object?>{
          'type': 'dialog',
          'bind': 'form.dialogOpen',
          'title': '编辑条目',
          'children': <Object?>[
            <String, Object?>{
              'type': 'textField',
              'bind': 'form.name',
              'label': '名称',
            },
            <String, Object?>{
              'type': 'button',
              'label': '提交',
              'onTap': <String, Object?>{
                'action': 'test.submit',
                'params': <String, Object?>{'name': '{{form.name}}'},
              },
            },
          ],
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'dialogOpen': false, 'name': 'abc'},
    );
    expect(find.text('编辑条目'), findsNothing);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('编辑条目'), findsOneWidget);
    expect(find.text('提交'), findsOneWidget);
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'test.submit');
    expect(dispatcher.calls.last.params['name'], 'abc');

    await tester.tap(
      find.byKey(const ValueKey<String>('plugin:test:dialog-close')),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑条目'), findsNothing);
  });

  testWidgets('codeEditor 编辑后写回表单', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'codeEditor',
          'bind': 'form.sql',
          'label': 'SQL',
          'minLines': 4,
          'maxLines': 8,
        },
        <String, Object?>{
          'type': 'button',
          'label': '执行',
          'onTap': <String, Object?>{
            'action': 'test.run',
            'params': <String, Object?>{'sql': '{{form.sql}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'sql': 'select 1'},
    );
    await tester.enterText(find.byType(TextField).first, 'select 2');
    await tester.pumpAndSettle();
    await tester.tap(find.text('执行'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.params['sql'], 'select 2');
  });

  testWidgets('dataGrid 渲染单元格、行操作与勾选写回', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称'},
            <String, Object?>{'key': 'size', 'label': '大小', 'align': 'end'},
          ],
          'selectBind': 'form.selected',
          'rowActions': <Object?>[
            <String, Object?>{
              'label': '删除',
              'variant': 'danger',
              'onTap': <String, Object?>{
                'action': 'row.delete',
                'params': <String, Object?>{'name': '{{item.name}}'},
              },
            },
          ],
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'selected': '{{form.selected}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A', 'size': 1},
          <String, Object?>{'name': 'B', 'size': 2},
        ],
      },
      initialForm: const <String, Object?>{
        'selected': <Object?>[false, false],
      },
    );
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('大小'), findsOneWidget);

    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').first);
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'row.delete');
    expect(dispatcher.calls.last.params['name'], 'A');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.params['selected'], <Object?>[false, true]);
  });

  testWidgets('dataGrid 支持 columnsBind 动态列', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'columnsBind': <String, Object?>{'bind': 'state.columns'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'Alice', 'age': 20},
        ],
        'columns': <Object?>[
          <String, Object?>{'key': 'name', 'label': '姓名'},
          <String, Object?>{'key': 'age', 'label': '年龄'},
        ],
      },
    );
    expect(find.text('姓名'), findsOneWidget);
    expect(find.text('年龄'), findsOneWidget);
    expect(find.text('Alice'), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
  });

  testWidgets('dynamicForm 按 state 字段描述生成输入并写回 form 嵌套 map', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'dynamicForm',
          'fields': <String, Object?>{'bind': 'state.fields'},
          'bind': 'form.row',
          'emptyText': '没有字段',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'row.save',
            'params': <String, Object?>{'row': '{{form.row}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'fields': <Object?>[
          <String, Object?>{'key': 'name', 'label': '名称', 'type': 'text'},
          <String, Object?>{'key': 'age', 'label': '年龄', 'type': 'number'},
          <String, Object?>{
            'key': 'role',
            'label': '角色',
            'type': 'select',
            'options': <Object?>[
              <String, Object?>{'value': 'user', 'label': '普通'},
              <String, Object?>{'value': 'admin', 'label': '管理员'},
            ],
          },
          <String, Object?>{
            'key': 'active',
            'label': '启用',
            'type': 'switch',
            'onChange': <String, Object?>{
              'action': 'row.toggle',
              'params': <String, Object?>{'active': '{{form.row.active}}'},
            },
          },
        ],
      },
      initialForm: const <String, Object?>{
        'row': <String, Object?>{'role': 'user', 'active': false},
      },
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.labelText == '名称',
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.labelText == '名称',
      ),
      'Ada',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (widget) => widget is TextField && widget.decoration?.labelText == '年龄',
      ),
      '18',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'row.toggle');
    expect(dispatcher.calls.single.params['active'], isTrue);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final saveCall = dispatcher.calls.last;
    expect(saveCall.action, 'row.save');
    final row = saveCall.params['row'] as Map;
    expect(row['name'], 'Ada');
    expect(row['age'], 18);
    expect(row['role'], 'user');
    expect(row['active'], isTrue);
  });

  testWidgets('dynamicForm 无字段时显示 emptyText', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'dynamicForm',
      'fields': <String, Object?>{'bind': 'state.fields'},
      'bind': 'form.row',
      'emptyText': '没有字段',
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{'fields': <Object?>[]},
    );
    expect(find.text('没有字段'), findsOneWidget);
  });

  testWidgets('list 项内表单输入写回主控制器 form 数组', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'item': <String, Object?>{
            'type': 'row',
            'children': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': <String, Object?>{'bind': 'item.name'},
              },
              <String, Object?>{
                'type': 'checkbox',
                'bind': 'form.selected',
                'label': '选择',
              },
            ],
          },
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'selected': '{{form.selected}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'name': 'A'},
          <String, Object?>{'name': 'B'},
        ],
      },
      initialForm: const <String, Object?>{
        'selected': <Object?>[false, false],
      },
    );
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.params['selected'], <Object?>[false, true]);
  });

  testWidgets('list 项内 switch 支持 onChange 动作', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'item': <String, Object?>{
            'type': 'switch',
            'bind': 'form.enabled',
            'label': '启用',
            'onChange': <String, Object?>{
              'action': 'test.toggle',
              'params': <String, Object?>{
                'id': '{{item.id}}',
                'enabled': '{{form.enabled}}',
              },
            },
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 'a'},
        ],
      },
      initialForm: const <String, Object?>{
        'enabled': <Object?>[false],
      },
    );
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.toggle');
    expect(dispatcher.calls.single.params['id'], 'a');
    expect(dispatcher.calls.single.params['enabled'], isTrue);
  });

  testWidgets('list 项内按钮按当前项解析参数并刷新页面 state', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['item.remove'] = (params) => const PluginActionResult(
        state: <String, Object?>{
          'items': <Object?>[
            <String, Object?>{'id': 'b', 'name': 'B'},
          ],
        },
      );
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'item': <String, Object?>{
            'type': 'column',
            'children': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': <String, Object?>{'bind': 'item.name'},
              },
              <String, Object?>{
                'type': 'button',
                'label': '删除',
                'onTap': <String, Object?>{
                  'action': 'item.remove',
                  'params': <String, Object?>{'id': '{{item.id}}'},
                },
              },
            ],
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 'a', 'name': 'A'},
          <String, Object?>{'id': 'b', 'name': 'B'},
        ],
      },
    );
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);

    await tester.tap(find.text('删除').first);
    await tester.pumpAndSettle();

    expect(dispatcher.calls.single.params['id'], 'a');
    expect(find.text('A'), findsNothing);
    expect(find.text('B'), findsOneWidget);
  });

  testWidgets('节点 key 与 list.keyField 提供稳定渲染身份', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'key': 'root',
      'children': <Object?>[
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'keyField': 'id',
          'item': <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{'bind': 'item.name'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 'a', 'name': 'A'},
          <String, Object?>{'id': 'b', 'name': 'B'},
        ],
      },
    );

    expect(
      find.byKey(const ValueKey<String>('plugin:test:key:root')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('plugin:test:list:a')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('plugin:test:list:b')),
      findsOneWidget,
    );
  });

  testWidgets('list 数据里重复身份不会让宿主断言崩掉', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'list',
      'items': <String, Object?>{'bind': 'state.items'},
      'item': <String, Object?>{
        'type': 'text',
        'text': <String, Object?>{'bind': 'item.name'},
      },
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'id': 'dup', 'name': 'A'},
          <String, Object?>{'id': 'dup', 'name': 'B'},
        ],
      },
    );

    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('plugin:test:list:dup')),
      findsOneWidget,
    );
  });

  testWidgets('list.source 分页数据源：首屏加载与加载更多', (tester) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['test.page'] = (_) => PluginActionResult(
        state: <String, Object?>{
          'rows': <Object?>[
            for (var i = 0; i < 3; i++)
              <String, Object?>{'id': 'row-$i', 'name': '行$i'},
          ],
        },
      );
    final document = _document(<String, Object?>{
      'type': 'list',
      'source': <String, Object?>{'action': 'test.page'},
      'pageSize': 3,
      'itemsKey': 'rows',
      'item': <String, Object?>{
        'type': 'text',
        'text': <String, Object?>{'bind': 'item.name'},
      },
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.pumpAndSettle();

    expect(find.text('行0'), findsOneWidget);
    expect(find.text('行2'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);
    final params = dispatcher.calls.single.params;
    expect(params['offset'], 0);
    expect(params['limit'], 3);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.length, 2);
    expect(dispatcher.calls.last.params['offset'], 3);
  });

  testWidgets('布局子集：flex / width / padding 生效', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'row',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '固定', 'width': 80},
        <String, Object?>{
          'type': 'text',
          'text': '弹性',
          'flex': 2,
          'padding': 'sm',
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);

    final flexes = tester
        .widgetList<Expanded>(find.byType(Expanded))
        .map((widget) => widget.flex)
        .toList();
    expect(flexes, contains(2));
    expect(find.text('固定'), findsOneWidget);
    expect(find.text('弹性'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SizedBox && widget.width == 80,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Padding &&
            widget.padding == EdgeInsets.all(pluginGap('sm')),
      ),
      findsWidgets,
    );
  });

  testWidgets('列支持 vertical justify，内容可垂直居中', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'justify': 'center',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '居中'},
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);

    final column = tester.widget<Column>(
      find.ancestor(of: find.text('居中'), matching: find.byType(Column)).first,
    );
    expect(column.mainAxisAlignment, MainAxisAlignment.center);
  });

  testWidgets('progress 支持 tone 与 thickness，且无 label 时不占额外间距', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'progress',
          'value': 0.5,
          'tone': 'warning',
          'thickness': 4,
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);

    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, 0.5);
    expect(progress.minHeight, 4);
    expect(progress.color, isNotNull);
    expect(
      find.descendant(
        of: find.byType(LinearProgressIndicator),
        matching: find.byType(SizedBox),
      ),
      findsNothing,
    );
  });

  testWidgets('button 支持 icon-only、tooltip 与 compact', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'row',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '',
          'icon': 'play',
          'tooltip': '播放',
          'variant': 'text',
          'compact': true,
          'onTap': <String, Object?>{'action': 'music.toggle'},
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);

    expect(find.byTooltip('播放'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'music.toggle');
  });

  testWidgets('dataGrid typed switch 行操作按 event.value 触发并刷新 state', (
    tester,
  ) async {
    final dispatcher = _FakeDispatcher()
      ..handlers['row.toggle'] = (params) {
        final name = params['name'];
        final enabled = params['enabled'] == true;
        return PluginActionResult(
          state: <String, Object?>{
            'rows': <Object?>[
              <String, Object?>{
                'name': 'A',
                'enabled': name == 'A' ? enabled : false,
              },
              <String, Object?>{
                'name': 'B',
                'enabled': name == 'B' ? enabled : true,
              },
            ],
          },
        );
      };
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'rows': <String, Object?>{'bind': 'state.rows'},
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称'},
      ],
      'rowActions': <Object?>[
        <String, Object?>{
          'type': 'switch',
          'bind': 'item.enabled',
          'onChange': <String, Object?>{
            'action': 'row.toggle',
            'params': <String, Object?>{
              'name': '{{item.name}}',
              'enabled': '{{event.value}}',
            },
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A', 'enabled': false},
          <String, Object?>{'name': 'B', 'enabled': true},
        ],
      },
    );
    expect(find.byType(Switch), findsNWidgets(2));
    expect(find.byType(SwitchListTile), findsNothing);
    var switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches.map((s) => s.value), <Object?>[false, true]);

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(dispatcher.calls.single.action, 'row.toggle');
    expect(dispatcher.calls.single.params['name'], 'A');
    expect(dispatcher.calls.single.params['enabled'], true);
    switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches.map((s) => s.value), <Object?>[true, true]);
  });

  testWidgets('dataGrid typed switch 在途禁用并在失败时回滚', (tester) async {
    final completer = Completer<PluginActionResult>();
    final calls = <({String action, Map<String, Object?> params})>[];
    final dispatcher = _AsyncDispatcher(
      onDispatch: (action, params) {
        calls.add((action: action, params: params));
        return completer.future;
      },
    );
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'rows': <String, Object?>{'bind': 'state.rows'},
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称'},
      ],
      'rowActions': <Object?>[
        <String, Object?>{
          'type': 'switch',
          'bind': 'item.enabled',
          'onChange': <String, Object?>{
            'action': 'row.toggle',
            'params': <String, Object?>{'enabled': '{{event.value}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A', 'enabled': false},
        ],
      },
    );
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    await tester.tap(find.byType(Switch));
    await tester.pump();

    var current = tester.widget<Switch>(find.byType(Switch));
    expect(current.value, isTrue);
    expect(current.onChanged, isNull);
    expect(calls.single.params['enabled'], true);

    completer.complete(const PluginActionResult.failure('失败', code: 'boom'));
    await tester.pumpAndSettle();

    current = tester.widget<Switch>(find.byType(Switch));
    expect(current.value, isFalse);
    expect(current.onChanged, isNotNull);
  });

  testWidgets('无 label/description 的 switch 渲染为紧凑 Switch', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'switch',
      'bind': 'form.enabled',
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialForm: const <String, Object?>{'enabled': true},
    );
    expect(find.byType(Switch), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('checkbox onChange 参数支持 event.value / event.checked', (
    tester,
  ) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'checkbox',
      'bind': 'form.ok',
      'label': '同意',
      'onChange': <String, Object?>{
        'action': 'test.check',
        'params': <String, Object?>{
          'value': '{{event.value}}',
          'checked': '{{event.checked}}',
        },
      },
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'ok': false},
    );
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.check');
    expect(dispatcher.calls.single.params['value'], true);
    expect(dispatcher.calls.single.params['checked'], true);
  });

  testWidgets('渲染器组件类型与 kPluginComponents 白名单一致', (tester) async {
    expect(
      kPluginUiRendererComponentTypes,
      equals(kPluginComponents.keys.toSet()),
    );
  });

  testWidgets('数值 gap 与 token gap 均生效', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'gap': 24,
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'first'},
        <String, Object?>{'type': 'text', 'text': 'second'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final firstBottom = tester.getBottomLeft(find.text('first')).dy;
    final secondTop = tester.getTopLeft(find.text('second')).dy;
    expect(secondTop - firstBottom, closeTo(24, 0.01));

    await tester.pumpWidget(const SizedBox.shrink());
    final tokenDocument = _document(<String, Object?>{
      'type': 'column',
      'gap': 'md',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'first'},
        <String, Object?>{'type': 'text', 'text': 'second'},
      ],
    });
    await _pump(tester, document: tokenDocument, dispatcher: _FakeDispatcher());
    final tokenBottom = tester.getBottomLeft(find.text('first')).dy;
    final tokenTop = tester.getTopLeft(find.text('second')).dy;
    expect(tokenTop - tokenBottom, closeTo(pluginGap('md'), 0.01));
  });

  testWidgets('四边 padding 对象生效', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'padding': <String, Object?>{
        'top': 10,
        'right': 0,
        'bottom': 20,
        'left': 30,
      },
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'padded'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Padding &&
            widget.padding == const EdgeInsets.fromLTRB(30, 10, 0, 20),
      ),
      findsOneWidget,
    );
  });

  testWidgets('min/max 宽高约束包 ConstrainedBox', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'text',
      'text': 'constrained',
      'minWidth': 120,
      'maxWidth': 240,
      'minHeight': 40,
      'maxHeight': 80,
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ConstrainedBox &&
            widget.constraints.minWidth == 120 &&
            widget.constraints.maxWidth == 240 &&
            widget.constraints.minHeight == 40 &&
            widget.constraints.maxHeight == 80,
      ),
      findsOneWidget,
    );
  });

  testWidgets('onTap 数组串行执行，首个失败即停止', (tester) async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['a.one'] = (_) => const PluginActionResult();
    dispatcher.handlers['a.bad'] = (_) =>
        const PluginActionResult.failure('failed', code: 'bad');
    dispatcher.handlers['a.after'] = (_) => const PluginActionResult();
    final document = _document(<String, Object?>{
      'type': 'row',
      'onTap': <Object?>[
        <String, Object?>{'action': 'a.one'},
        <String, Object?>{'action': 'a.bad'},
        <String, Object?>{'action': 'a.after'},
      ],
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'tap me'},
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.tap(find.text('tap me'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.map((call) => call.action).toList(), <String>[
      'a.one',
      'a.bad',
    ]);
  });

  testWidgets('button onTap 数组按链执行', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'button',
      'label': 'chain',
      'onTap': <Object?>[
        <String, Object?>{'action': 'b.one'},
        <String, Object?>{'action': 'b.two'},
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.tap(find.text('chain'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.map((call) => call.action).toList(), <String>[
      'b.one',
      'b.two',
    ]);
  });

  testWidgets('list 项与 dataGrid 行支持 item.index / item.count', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'item': <String, Object?>{
            'type': 'row',
            'children': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': '{{item.index}}/{{item.count}}',
              },
              <String, Object?>{
                'type': 'button',
                'label': 'Pick',
                'onTap': <String, Object?>{
                  'action': 'item.pick',
                  'params': <String, Object?>{
                    'index': '{{item.index}}',
                    'count': '{{item.count}}',
                  },
                },
              },
            ],
          },
        },
        <String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.items'},
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': 'Name'},
          ],
          'rowActions': <Object?>[
            <String, Object?>{
              'label': 'RowHit',
              'onTap': <String, Object?>{
                'action': 'row.pick',
                'params': <String, Object?>{
                  'index': '{{item.index}}',
                  'count': '{{item.count}}',
                },
              },
            },
          ],
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'name': 'A'},
          <String, Object?>{'name': 'B'},
          <String, Object?>{'name': 'C'},
        ],
      },
    );
    expect(find.text('0/3'), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('2/3'), findsOneWidget);

    await tester.tap(find.text('Pick').at(1));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'item.pick');
    expect(dispatcher.calls.last.params['index'], 1);
    expect(dispatcher.calls.last.params['count'], 3);

    await tester.tap(find.text('RowHit').at(1));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'row.pick');
    expect(dispatcher.calls.last.params['index'], 1);
    expect(dispatcher.calls.last.params['count'], 3);
  });

  testWidgets('dialog 支持 size=lg 与 actions 按钮触发动作', (tester) async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['dialog.confirm'] = (_) =>
        const PluginActionResult(state: <String, Object?>{'done': 'ok'});
    final document = _document(<String, Object?>{
      'type': 'dialog',
      'bind': 'form.dialogOpen',
      'title': 'Large Dialog',
      'size': 'lg',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.done'},
        },
      ],
      'actions': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': 'Confirm',
          'onTap': <String, Object?>{'action': 'dialog.confirm'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'done': 'wait'},
      initialForm: const <String, Object?>{'dialogOpen': true},
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SizedBox && widget.width == 720,
      ),
      findsOneWidget,
    );
    expect(find.text('wait'), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.last.action, 'dialog.confirm');
    expect(find.text('ok'), findsOneWidget);
  });

  testWidgets('tabs 默认渲染第一个 tab，切换到第二个并支持绑定与 badge', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'tabs',
          'bind': 'form.active',
          'children': <Object?>[
            <String, Object?>{
              'type': 'tab',
              'label': '第一页',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': '内容一'},
              ],
            },
            <String, Object?>{
              'type': 'tab',
              'label': <String, Object?>{'bind': 'state.secondLabel'},
              'icon': 'settings',
              'badge': <String, Object?>{'bind': 'state.badgeCount'},
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': '内容二'},
              ],
            },
          ],
        },
        <String, Object?>{
          'type': 'button',
          'label': '读取',
          'onTap': <String, Object?>{
            'action': 'test.read',
            'params': <String, Object?>{'active': '{{form.active}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'secondLabel': '第二页',
        'badgeCount': 3,
      },
      initialForm: const <String, Object?>{'active': 0},
    );
    expect(find.text('内容一'), findsOneWidget);
    expect(find.text('内容二'), findsNothing);
    expect(find.text('第二页'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.text('第二页'));
    await tester.pumpAndSettle();
    expect(find.text('内容二'), findsOneWidget);
    expect(find.text('内容一'), findsNothing);

    await tester.tap(find.text('读取'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.read');
    expect(dispatcher.calls.single.params['active'], 1);
  });

  testWidgets('表单校验失败阻止动作并显示字段错误，合法后清除错误', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'textField',
          'bind': 'form.name',
          'label': '名称',
          'required': true,
          'minLength': 2,
          'pattern': '^[a-z]+${r'$'}',
          'testKey': 'name',
        },
        <String, Object?>{
          'type': 'button',
          'label': '保存',
          'validate': <String, Object?>{'bind': 'state.needValidate'},
          'onTap': <String, Object?>{'action': 'test.save'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'needValidate': true},
      initialForm: const <String, Object?>{'name': ''},
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls, isEmpty);
    expect(find.text('此项为必填项'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:name:input')),
      'A1',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls, isEmpty);
    expect(find.text('格式不正确'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:name:input')),
      'abc',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.action, 'test.save');
    expect(find.text('此项为必填项'), findsNothing);
    expect(find.text('格式不正确'), findsNothing);
  });

  testWidgets('list 超过 50 行且有高度约束时使用 ListView 虚拟化并可滚动', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'list',
      'height': 200,
      'items': <String, Object?>{'bind': 'state.rows'},
      'item': <String, Object?>{
        'type': 'text',
        'text': <String, Object?>{'bind': 'item.name'},
      },
    });
    final rows = <Object?>[
      for (var index = 0; index < 60; index++)
        <String, Object?>{'id': index, 'name': 'row $index'},
    ];
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: <String, Object?>{'rows': rows},
    );
    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('row 0'), findsOneWidget);
    expect(find.text('row 59'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('row 59'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('row 59'), findsOneWidget);
  });

  testWidgets('dataGrid pageSize=2 本地分页且 selectBind 按原始行下标写回', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'pageSize': 2,
          'columns': <Object?>[
            <String, Object?>{'key': 'name', 'label': '名称'},
          ],
          'selectBind': 'form.selected',
        },
        <String, Object?>{
          'type': 'button',
          'label': '读取选择',
          'onTap': <String, Object?>{
            'action': 'test.selected',
            'params': <String, Object?>{'selected': '{{form.selected}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A'},
          <String, Object?>{'name': 'B'},
          <String, Object?>{'name': 'C'},
        ],
      },
      initialForm: const <String, Object?>{
        'selected': <Object?>[false, false, false],
      },
    );
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
    expect(find.text('C'), findsNothing);
    expect(find.text('第 1 / 2 页'), findsOneWidget);

    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('C'), findsOneWidget);
    expect(find.text('第 2 / 2 页'), findsOneWidget);

    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取选择'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.single.params['selected'], <Object?>[
      false,
      false,
      true,
    ]);
  });

  testWidgets('旧式行操作按钮在途时显示行内 spinner 并在完成后恢复', (tester) async {
    final completer = Completer<PluginActionResult>();
    final dispatcher = _AsyncDispatcher(
      onDispatch: (action, params) => action == 'row.slow'
          ? completer.future
          : Future<PluginActionResult>.value(const PluginActionResult()),
    );
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'rows': <String, Object?>{'bind': 'state.rows'},
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称'},
      ],
      'rowActions': <Object?>[
        <String, Object?>{
          'label': '处理',
          'variant': 'primary',
          'onTap': <String, Object?>{
            'action': 'row.slow',
            'params': <String, Object?>{'name': '{{item.name}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A'},
        ],
      },
    );
    await tester.tap(find.text('处理'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    completer.complete(const PluginActionResult());
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('处理'), findsOneWidget);
  });

  test('ui.set_busy 切换手动忙碌态并可清除', () async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[],
    });
    final controller = PluginUiController(
      pluginId: 'test',
      document: document,
      dispatcher: _FakeDispatcher(),
    );
    expect(controller.busy, isFalse);
    await controller.dispatch(
      const PluginUiActionRef(
        action: 'ui.set_busy',
        params: <String, Object?>{'value': true},
      ),
    );
    expect(controller.busy, isTrue);
    expect(controller.resolvePath('ui.busy'), isTrue);
    await controller.dispatch(
      const PluginUiActionRef(
        action: 'ui.set_busy',
        params: <String, Object?>{'value': false},
      ),
    );
    expect(controller.busy, isFalse);
    expect(controller.resolvePath('ui.busy'), isFalse);
  });

  testWidgets('ui.refresh 定时静默执行且 dispose 后停止', (tester) async {
    final dispatcher = _FakeDispatcher();
    final parsed = parsePluginUiDocument(<String, Object?>{
      'schemaVersion': 1,
      'refresh': <String, Object?>{
        'intervalSeconds': 1,
        'action': <String, Object?>{
          'action': 'test.refresh',
          'params': <String, Object?>{'v': '{{state.v}}'},
        },
      },
      'root': <String, Object?>{'type': 'column', 'children': <Object?>[]},
    });
    expect(parsed.value, isNotNull, reason: parsed.issues.join('\n'));
    PluginUiController? controller;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'test',
            document: parsed.value!,
            dispatcher: dispatcher,
            initialState: const <String, Object?>{'v': 7},
            onControllerReady: (c) {
              controller = c;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(controller, isNotNull);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(dispatcher.calls.where((c) => c.action == 'test.refresh').length, 1);
    expect(dispatcher.calls.first.params['v'], 7);
    expect(controller!.busy, isFalse);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(seconds: 3));
    expect(dispatcher.calls.where((c) => c.action == 'test.refresh').length, 1);
  });

  testWidgets('timeoutMs 超时后写入 error', (tester) async {
    final dispatcher = _AsyncDispatcher(
      onDispatch: (action, params) => Completer<PluginActionResult>().future,
    );
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[],
      }),
      dispatcher: dispatcher,
    );
    final future = controller.dispatchPrepared(
      const PluginUiActionRef(action: 'test.slow', timeoutMs: 150),
      const <String, Object?>{},
    );
    await tester.pump(const Duration(milliseconds: 200));
    final ok = await future;
    expect(ok, isFalse);
    expect(controller.error, contains('超时'));
    controller.dispose();
  });

  testWidgets('debounceMs 连续调用只执行最后一次', (tester) async {
    final dispatcher = _FakeDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[],
      }),
      dispatcher: dispatcher,
    );
    const ref = PluginUiActionRef(action: 'test.deb', debounceMs: 80);
    final first = controller.dispatchPrepared(ref, <String, Object?>{
      'value': 'a',
    });
    final second = controller.dispatchPrepared(ref, <String, Object?>{
      'value': 'b',
    });
    expect(await first, isFalse);
    await tester.pump(const Duration(milliseconds: 100));
    expect(await second, isTrue);
    expect(dispatcher.calls.length, 1);
    expect(dispatcher.calls.single.params['value'], 'b');
    controller.dispose();
  });

  testWidgets('debounce 动作在按钮上不卡住', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'textField', 'bind': 'form.q'},
        <String, Object?>{
          'type': 'button',
          'label': '去抖',
          'onTap': <String, Object?>{
            'action': 'test.deb',
            'debounceMs': 100,
            'params': <String, Object?>{'value': '{{form.q}}'},
          },
        },
      ],
    });
    PluginUiController? controller;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'test',
            document: document,
            dispatcher: dispatcher,
            initialForm: const <String, Object?>{'q': 'a'},
            onControllerReady: (c) {
              controller = c;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('去抖'));
    await tester.pump(const Duration(milliseconds: 30));
    controller!.setFormValue('form.q', 'b');
    await tester.pump();
    await tester.tap(find.text('去抖'));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    expect(dispatcher.calls.where((c) => c.action == 'test.deb').length, 1);
    expect(dispatcher.calls.single.params['value'], 'b');
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '去抖'),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('semanticsLabel 与图标按钮可读名称', (tester) async {
    final handle = tester.ensureSemantics();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '标题',
          'semanticsLabel': '标题语义',
        },
        <String, Object?>{
          'type': 'button',
          'icon': 'add',
          'onTap': <String, Object?>{'action': 'test.add'},
        },
        <String, Object?>{
          'type': 'button',
          'icon': 'edit',
          'semanticsLabel': '编辑项',
          'onTap': <String, Object?>{'action': 'test.edit'},
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(find.bySemanticsLabel('标题语义'), findsOneWidget);
    expect(find.bySemanticsLabel('操作'), findsWidgets);
    expect(find.bySemanticsLabel('编辑项'), findsWidgets);
    handle.dispose();
  });

  testWidgets('tappable 支持键盘 Enter/Space 激活', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': '点我',
          'onTap': <String, Object?>{'action': 'test.tap'},
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    final detector = tester.widget<FocusableActionDetector>(
      find.byType(FocusableActionDetector),
    );
    expect(detector.enabled, isTrue);
    final focus = Focus.of(tester.element(find.text('点我')));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(dispatcher.calls.where((c) => c.action == 'test.tap').length, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(dispatcher.calls.where((c) => c.action == 'test.tap').length, 2);
  });

  testWidgets('text selectable 与 overflow', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': '可选中文本', 'selectable': true},
        <String, Object?>{
          'type': 'text',
          'text': '裁剪文本',
          'maxLines': 1,
          'overflow': 'clip',
        },
        <String, Object?>{
          'type': 'text',
          'text': '淡出文本',
          'maxLines': 1,
          'overflow': 'fade',
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final selectable = tester.widget<SelectableText>(
      find.byType(SelectableText),
    );
    expect(selectable.data, '可选中文本');
    expect(tester.widget<Text>(find.text('裁剪文本')).overflow, TextOverflow.clip);
    expect(tester.widget<Text>(find.text('淡出文本')).overflow, TextOverflow.fade);
  });

  testWidgets('image placeholder/aspectRatio/radius 生效', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'image',
          'placeholder': '加载中',
          'aspectRatio': 2,
          'radius': 'lg',
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(find.text('加载中'), findsOneWidget);
    final ratio = tester.widget<AspectRatio>(find.byType(AspectRatio));
    expect(ratio.aspectRatio, 2);
    final container = tester.widget<Container>(
      find.descendant(
        of: find.byType(AspectRatio),
        matching: find.byType(Container),
      ),
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.borderRadius, BorderRadius.circular(AppRadii.lg));
  });

  testWidgets('image errorText 在加载失败时显示', (tester) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0l'
      'EQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'image',
          'src': 'pic.png',
          'errorText': '加载失败',
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      imageResolver: (path) => MemoryImage(bytes),
    );
    final imageFinder = find.byType(Image);
    expect(imageFinder, findsOneWidget);
    final image = tester.widget<Image>(imageFinder);
    expect(image.errorBuilder, isNotNull);
    final fallback = image.errorBuilder!(
      tester.element(imageFinder),
      Exception('boom'),
      null,
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: fallback)));
    expect(find.text('加载失败'), findsOneWidget);
  });

  test('retry=2 失败两次后成功则合并 state 且无 error', () async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['test.retry'] = (_) {
      if (dispatcher.calls.length < 3) {
        return const PluginActionResult.failure('临时失败');
      }
      return const PluginActionResult(state: <String, Object?>{'done': true});
    };
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[],
      }),
      dispatcher: dispatcher,
    );
    final ok = await controller.dispatchPrepared(
      const PluginUiActionRef(action: 'test.retry', retry: 2),
      const <String, Object?>{},
    );
    expect(ok, isTrue);
    expect(dispatcher.calls.length, 3);
    expect(controller.state['done'], isTrue);
    expect(controller.error, isNull);
    controller.dispose();
  });

  test('retry=1 始终失败则调用两次并显示最终错误', () async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['test.retry'] = (_) =>
        const PluginActionResult.failure('最终失败');
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[],
      }),
      dispatcher: dispatcher,
    );
    final ok = await controller.dispatchPrepared(
      const PluginUiActionRef(action: 'test.retry', retry: 1),
      const <String, Object?>{},
    );
    expect(ok, isFalse);
    expect(dispatcher.calls.length, 2);
    expect(controller.error, '最终失败');
    controller.dispose();
  });

  testWidgets('renderer 解析动作 retry 并在失败后重试', (tester) async {
    final dispatcher = _FakeDispatcher();
    dispatcher.handlers['test.retry'] = (_) {
      if (dispatcher.calls.length < 2) {
        return const PluginActionResult.failure('临时失败');
      }
      return const PluginActionResult(state: <String, Object?>{'done': true});
    };
    final document = _document(<String, Object?>{
      'type': 'button',
      'label': '重试',
      'onTap': <String, Object?>{'action': 'test.retry', 'retry': 1},
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.length, 2);
    expect(find.text('临时失败'), findsNothing);
  });

  testWidgets('textField autofocus 并触发 onChange（去抖只执行最后一次）', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'textField',
      'bind': 'form.q',
      'label': '查询',
      'testKey': 'q',
      'autofocus': true,
      'onChange': <String, Object?>{
        'action': 'test.q',
        'debounceMs': 80,
        'params': <String, Object?>{'value': '{{event.value}}'},
      },
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    final field = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('plugin:test:q:input')),
    );
    expect(field.autofocus, isTrue);
    expect(field.focusNode?.hasFocus, isTrue);

    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:q:input')),
      'a',
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:q:input')),
      'ab',
    );
    await tester.pump(const Duration(milliseconds: 20));
    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:q:input')),
      'abc',
    );
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump();
    final calls = dispatcher.calls
        .where((call) => call.action == 'test.q')
        .toList();
    expect(calls.length, 1);
    expect(calls.single.params['value'], 'abc');
  });

  testWidgets('textField secret 默认隐藏并可切换显示', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'textField',
      'bind': 'form.secret',
      'label': '密钥',
      'testKey': 'secret',
      'secret': true,
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final input = find.byKey(
      const ValueKey<String>('plugin:test:secret:input'),
    );
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    expect(find.byIcon(Icons.visibility_off), findsOneWidget);

    await tester.tap(find.byTooltip('显示'));
    await tester.pump();
    expect(tester.widget<TextField>(input).obscureText, isFalse);
    expect(find.byIcon(Icons.visibility), findsOneWidget);

    await tester.tap(find.byTooltip('隐藏'));
    await tester.pump();
    expect(tester.widget<TextField>(input).obscureText, isTrue);
  });

  testWidgets('list 支持 searchBind 过滤与 sortBy/sortOrder 排序并更新 count', (
    tester,
  ) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'textField',
          'bind': 'form.q',
          'testKey': 'q',
        },
        <String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.items'},
          'searchBind': 'form.q',
          'sortBy': 'name',
          'sortOrder': 'desc',
          'item': <String, Object?>{
            'type': 'row',
            'children': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': <String, Object?>{'bind': 'item.name'},
              },
              <String, Object?>{
                'type': 'text',
                'text': <String, Object?>{'bind': 'item.count'},
              },
            ],
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      initialState: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'name': 'alpha'},
          <String, Object?>{'name': 'beta'},
          <String, Object?>{'name': 'delta'},
          <String, Object?>{'name': 'gamma'},
        ],
      },
      initialForm: const <String, Object?>{'q': ''},
    );
    expect(find.text('4'), findsNWidgets(4));
    expect(
      tester.getTopLeft(find.text('gamma')).dy,
      lessThan(tester.getTopLeft(find.text('delta')).dy),
    );
    expect(
      tester.getTopLeft(find.text('delta')).dy,
      lessThan(tester.getTopLeft(find.text('beta')).dy),
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('plugin:test:q:input')),
      'ta',
    );
    await tester.pumpAndSettle();
    expect(find.text('alpha'), findsNothing);
    expect(find.text('gamma'), findsNothing);
    expect(find.text('delta'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);
    expect(find.text('2'), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.text('delta')).dy,
      lessThan(tester.getTopLeft(find.text('beta')).dy),
    );
  });

  testWidgets('dataGrid 支持 sortBy/sortOrder、列 width 与 onRowTap', (
    tester,
  ) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'dataGrid',
      'rows': <String, Object?>{'bind': 'state.rows'},
      'sortBy': 'name',
      'sortOrder': 'desc',
      'columns': <Object?>[
        <String, Object?>{'key': 'name', 'label': '名称', 'width': 140},
        <String, Object?>{'key': 'size', 'label': '大小'},
      ],
      'onRowTap': <String, Object?>{
        'action': 'row.tap',
        'params': <String, Object?>{
          'name': '{{item.name}}',
          'index': '{{item.index}}',
          'count': '{{item.count}}',
        },
      },
      'rowActions': <Object?>[
        <String, Object?>{
          'label': '操作',
          'onTap': <String, Object?>{
            'action': 'row.action',
            'params': <String, Object?>{'name': '{{item.name}}'},
          },
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'rows': <Object?>[
          <String, Object?>{'name': 'A', 'size': 1},
          <String, Object?>{'name': 'B', 'size': 2},
          <String, Object?>{'name': 'C', 'size': 3},
        ],
      },
    );
    expect(
      tester.getTopLeft(find.text('C')).dy,
      lessThan(tester.getTopLeft(find.text('B')).dy),
    );
    expect(
      tester.getTopLeft(find.text('B')).dy,
      lessThan(tester.getTopLeft(find.text('A')).dy),
    );
    final table = tester.widget<Table>(find.byType(Table));
    expect(table.columnWidths?[0], isA<FixedColumnWidth>());
    expect((table.columnWidths![0]! as FixedColumnWidth).value, 140);
    expect(table.columnWidths?[1], isA<FlexColumnWidth>());

    await tester.tap(find.text('B'));
    await tester.pumpAndSettle();
    final tapCall = dispatcher.calls.last;
    expect(tapCall.action, 'row.tap');
    expect(tapCall.params['name'], 'B');
    expect(tapCall.params['index'], 1);
    expect(tapCall.params['count'], 3);

    await tester.tap(find.widgetWithText(TextButton, '操作').first);
    await tester.pumpAndSettle();
    final actionCall = dispatcher.calls.last;
    expect(actionCall.action, 'row.action');
    expect(actionCall.params['name'], 'C');
    expect(
      dispatcher.calls.where((call) => call.action == 'row.tap').length,
      1,
    );
  });
  testWidgets('P1-9 border/shadow/radius 组合到 Decoration', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'padding': 8,
      'border': <String, Object?>{
        'width': 2,
        'color': '#FF0000',
        'radius': 'lg',
      },
      'shadow': 'medium',
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'card'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final decorated = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .where((box) => box.decoration is BoxDecoration)
        .map((box) => box.decoration as BoxDecoration)
        .where((decoration) => decoration.border != null)
        .toList();
    expect(decorated, isNotEmpty);
    final decoration = decorated.first;
    expect(decoration.border, isA<Border>());
    expect((decoration.border! as Border).top.width, 2);
    expect(decoration.boxShadow, isNotNull);
    expect(decoration.boxShadow!.single.blurRadius, 8);
    expect(decoration.borderRadius, BorderRadius.circular(AppRadii.lg));
  });

  testWidgets('P1-9 hoverBackground 悬停生效', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'hoverBackground': '#112233',
      'border': <String, Object?>{'radius': 'sm'},
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'hover me'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final target = find.text('hover me');
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pumpAndSettle();
    final container = tester
        .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
        .firstWhere((widget) => widget.decoration is BoxDecoration);
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xFF112233));
    expect(decoration.borderRadius, BorderRadius.circular(AppRadii.sm));
  });

  testWidgets('P1-9 pressedBackground 按下生效', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'pressedBackground': '#445566',
      'border': <String, Object?>{'radius': 'md'},
      'onTap': <String, Object?>{
        'action': 'x.tap',
        'params': <String, Object?>{},
      },
      'children': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'press me'},
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('press me')),
    );
    await tester.pump();
    final container = tester
        .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
        .firstWhere((widget) => widget.decoration is BoxDecoration);
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color, const Color(0xFF445566));
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('P1-10 row shrink 不溢出', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'row',
      'width': 120,
      'shrink': true,
      'gap': 4,
      'children': <Object?>[
        for (var i = 0; i < 3; i++)
          <String, Object?>{
            'type': 'button',
            'label': '很长的按钮文案$i',
            'onTap': <String, Object?>{
              'action': 'noop',
              'params': <String, Object?>{},
            },
          },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(tester.takeException(), isNull);
    expect(find.byType(Flexible), findsNWidgets(3));
  });

  testWidgets('P1-10 row 缺省 shrink 保持自然宽度', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'row',
      'width': 300,
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': '按钮',
          'onTap': <String, Object?>{
            'action': 'noop',
            'params': <String, Object?>{},
          },
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    expect(tester.takeException(), isNull);
    expect(find.byType(Flexible), findsNothing);
  });

  testWidgets('P1-16 local 本地状态与 tabs 保留', (tester) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'textField',
          'bind': 'local.q',
          'label': 'query',
        },
        <String, Object?>{
          'type': 'checkbox',
          'bind': 'local.flag',
          'label': 'flag',
        },
        <String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'local.q'},
        },
        <String, Object?>{
          'type': 'tabs',
          'bind': 'local.active',
          'children': <Object?>[
            <String, Object?>{
              'type': 'tab',
              'label': 'A',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': 'tab-a'},
              ],
            },
            <String, Object?>{
              'type': 'tab',
              'label': 'B',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': 'tab-b'},
              ],
            },
          ],
        },
      ],
    });
    PluginUiController? readyController;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PluginPageHost(
            pluginId: 'test',
            document: document,
            dispatcher: _FakeDispatcher(),
            onControllerReady: (controller) => readyController = controller,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pumpAndSettle();
    expect(find.text('hello'), findsWidgets);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.text('tab-a'), findsOneWidget);
    await tester.tap(find.text('B'));
    await tester.pumpAndSettle();
    expect(find.text('tab-b'), findsOneWidget);
    await tester.tap(find.text('A'));
    await tester.pumpAndSettle();
    expect(find.text('tab-a'), findsOneWidget);

    final controller = readyController!;
    expect(controller.local['q'], 'hello');
    expect(controller.local['flag'], true);
    expect(controller.local['active'], 0);
    expect(controller.form.containsKey('q'), isFalse);
    expect(controller.form.containsKey('flag'), isFalse);

    final fresh = PluginUiController(
      pluginId: 'test',
      document: document,
      dispatcher: _FakeDispatcher(),
    );
    expect(fresh.local, isEmpty);
  });

  test('P0-13 格式化器扩展', () {
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(<String, Object?>{
        'type': 'column',
        'children': <Object?>[],
      }),
      dispatcher: _FakeDispatcher(),
    );
    expect(controller.formatValue(1234.567, 'number'), '1,234.57');
    expect(controller.formatValue(1234567.5, 'number'), '1,234,567.5');
    expect(controller.formatValue(-12345.6, 'number'), '-12,345.6');
    expect(controller.formatValue('abc', 'number'), 'abc');
    expect(controller.formatValue(1234.56, 'currency'), '¥1,234.56');
    expect(controller.formatValue(1234.5, 'currency'), '¥1,234.50');
    final date = DateTime(2026, 3, 5, 12);
    expect(
      controller.formatValue(date.toIso8601String(), 'date'),
      '2026-03-05',
    );
    expect(
      controller.formatValue(date.millisecondsSinceEpoch, 'date'),
      '2026-03-05',
    );
    expect(controller.formatValue('not-a-date', 'date'), 'not-a-date');
    expect(
      controller.formatValue(
        DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
        'relativeTime',
      ),
      contains('5 分钟前'),
    );
    expect(
      controller.formatValue(
        DateTime.now().subtract(const Duration(days: 2)).toIso8601String(),
        'relativeTime',
      ),
      contains('2 天前'),
    );
    expect(
      controller.formatValue(DateTime.now().toIso8601String(), 'relativeTime'),
      '刚刚',
    );
    const longText = '123456789012345678901234567890';
    expect(
      controller.formatValue(longText, 'truncate'),
      '123456789012345678901234…',
    );
    expect(controller.formatValue('short', 'truncate'), 'short');
  });

  testWidgets('动作 then 链按顺序执行，任一步失败即停止', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'button',
          'label': 'go',
          'onTap': <String, Object?>{
            'action': 'a',
            'then': <Object?>[
              <String, Object?>{'action': 'b'},
              <String, Object?>{'action': 'c'},
            ],
          },
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.map((call) => call.action).toList(), <String>[
      'a',
      'b',
      'c',
    ]);

    dispatcher.calls.clear();
    dispatcher.handlers['b'] = (_) =>
        const PluginActionResult.failure('B 失败', code: 'bad');
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.map((call) => call.action).toList(), <String>[
      'a',
      'b',
    ]);
    expect(find.text('B 失败'), findsOneWidget);
  });

  testWidgets('onTap 数组与 then 链嵌套按串行顺序执行', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'button',
      'label': 'nested',
      'onTap': <Object?>[
        <String, Object?>{
          'action': 'x',
          'then': <Object?>[
            <String, Object?>{'action': 'y'},
          ],
        },
        <String, Object?>{'action': 'z'},
      ],
    });
    await _pump(tester, document: document, dispatcher: dispatcher);
    await tester.tap(find.text('nested'));
    await tester.pumpAndSettle();
    expect(dispatcher.calls.map((call) => call.action).toList(), <String>[
      'x',
      'y',
      'z',
    ]);
  });

  testWidgets('chips 初始选中、点击切换写回表单并触发 onChange', (tester) async {
    final dispatcher = _FakeDispatcher();
    PluginUiController? controller;
    final document = _document(<String, Object?>{
      'type': 'chips',
      'bind': 'form.tags',
      'label': '标签',
      'options': <Object?>[
        <String, Object?>{'value': 'a', 'label': 'A'},
        <String, Object?>{'value': 'b', 'label': 'B'},
      ],
      'onChange': <String, Object?>{
        'action': 'test.changed',
        'params': <String, Object?>{'value': '{{event.value}}'},
      },
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{
        'tags': <Object?>['a'],
      },
      onControllerReady: (value) => controller = value,
    );
    expect(find.text('标签'), findsOneWidget);
    final chips = tester
        .widgetList<FilterChip>(find.byType(FilterChip))
        .toList();
    expect(chips.length, 2);
    expect(chips[0].selected, isTrue);
    expect(chips[1].selected, isFalse);

    await tester.tap(find.widgetWithText(FilterChip, 'B'));
    await tester.pumpAndSettle();
    expect(controller!.form['tags'], <Object?>['a', 'b']);
    expect(dispatcher.calls.single.action, 'test.changed');
    expect(dispatcher.calls.single.params['value'], <Object?>['a', 'b']);

    await tester.tap(find.widgetWithText(FilterChip, 'A'));
    await tester.pumpAndSettle();
    expect(controller!.form['tags'], <Object?>['b']);
  });

  testWidgets('chips 支持绑定 options', (tester) async {
    final dispatcher = _FakeDispatcher();
    final document = _document(<String, Object?>{
      'type': 'chips',
      'bind': 'form.picked',
      'options': <String, Object?>{'bind': 'state.options'},
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{
        'options': <Object?>[
          <String, Object?>{'value': 'x', 'label': 'X'},
          <String, Object?>{'value': 'y', 'label': 'Y'},
        ],
      },
      initialForm: const <String, Object?>{
        'picked': <Object?>['y'],
      },
    );
    final chips = tester
        .widgetList<FilterChip>(find.byType(FilterChip))
        .toList();
    expect(chips.length, 2);
    expect(chips[0].selected, isFalse);
    expect(chips[1].selected, isTrue);
    await tester.tap(find.widgetWithText(FilterChip, 'X'));
    await tester.pumpAndSettle();
    final updated = tester
        .widgetList<FilterChip>(find.byType(FilterChip))
        .toList();
    expect(updated[0].selected, isTrue);
    expect(updated[1].selected, isTrue);
  });

  testWidgets('numberField stepper 增减、边界禁用并写回表单', (tester) async {
    final dispatcher = _FakeDispatcher();
    PluginUiController? controller;
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'numberField',
          'bind': 'form.count',
          'label': '数量',
          'min': 0,
          'max': 2,
          'step': 1,
          'stepper': true,
          'suffix': '个',
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialForm: const <String, Object?>{'count': 0},
      onControllerReady: (value) => controller = value,
    );
    IconButton buttonFor(IconData icon) =>
        tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon));

    expect(buttonFor(Icons.remove).onPressed, isNull);
    expect(buttonFor(Icons.add).onPressed, isNotNull);
    expect(find.text('个'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(controller!.form['count'], 1);
    var field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '1');
    expect(buttonFor(Icons.remove).onPressed, isNotNull);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(controller!.form['count'], 2);
    expect(buttonFor(Icons.add).onPressed, isNull);

    await tester.tap(find.byIcon(Icons.remove));
    await tester.pumpAndSettle();
    expect(controller!.form['count'], 1);
    await tester.tap(find.byIcon(Icons.remove));
    await tester.pumpAndSettle();
    expect(controller!.form['count'], 0);
    expect(buttonFor(Icons.remove).onPressed, isNull);
    field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, '0');
  });

  testWidgets('text lineHeight 与 letterSpacing 反映在 TextStyle 上', (
    tester,
  ) async {
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'text',
          'text': 'styled',
          'lineHeight': 1.5,
          'letterSpacing': 2,
        },
        <String, Object?>{
          'type': 'text',
          'text': 'selectable',
          'selectable': true,
          'lineHeight': 1.2,
          'letterSpacing': -1,
        },
      ],
    });
    await _pump(tester, document: document, dispatcher: _FakeDispatcher());
    final text = tester.widget<Text>(find.text('styled'));
    expect(text.style?.height, 1.5);
    expect(text.style?.letterSpacing, 2);
    final selectable = tester.widget<SelectableText>(
      find.byType(SelectableText),
    );
    expect(selectable.style?.height, 1.2);
    expect(selectable.style?.letterSpacing, -1);
  });

  testWidgets('image width token 与数值生效', (tester) async {
    final provider = MemoryImage(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    );
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'image',
          'src': 'a.png',
          'width': 'xs',
          'height': 'xs',
        },
        <String, Object?>{
          'type': 'image',
          'src': 'b.png',
          'width': 160,
          'height': 'sm',
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: _FakeDispatcher(),
      imageResolver: (_) => provider,
    );
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images.length, 2);
    expect(images[0].width, 20);
    expect(images[1].width, 160);
  });

  testWidgets('progress animate 从旧值补间到新值', (tester) async {
    final dispatcher = _FakeDispatcher();
    PluginUiController? controller;
    final document = _document(<String, Object?>{
      'type': 'column',
      'children': <Object?>[
        <String, Object?>{
          'type': 'progress',
          'value': <String, Object?>{'bind': 'state.ratio'},
          'animate': true,
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'ratio': 0.2},
      onControllerReady: (value) => controller = value,
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      closeTo(0.2, 0.001),
    );

    controller!.state['ratio'] = 0.8;
    controller!.notifyStateChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final mid = tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value!;
    expect(mid, greaterThan(0.2));
    expect(mid, lessThan(0.8));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      closeTo(0.8, 0.001),
    );
  });

  testWidgets('keyValue animate 数值补间到终值并保留格式化', (tester) async {
    final dispatcher = _FakeDispatcher();
    PluginUiController? controller;
    final document = _document(<String, Object?>{
      'type': 'keyValue',
      'animate': true,
      'items': <Object?>[
        <String, Object?>{
          'label': '百分比',
          'value': <String, Object?>{
            'bind': 'state.ratio',
            'format': 'percent',
          },
        },
        <String, Object?>{
          'label': '数量',
          'value': <String, Object?>{'bind': 'state.count'},
        },
      ],
    });
    await _pump(
      tester,
      document: document,
      dispatcher: dispatcher,
      initialState: const <String, Object?>{'ratio': 0.2, 'count': 10},
      onControllerReady: (value) => controller = value,
    );
    expect(find.text('20%'), findsOneWidget);
    expect(find.text('10'), findsOneWidget);

    controller!.state['ratio'] = 0.8;
    controller!.state['count'] = 42;
    controller!.notifyStateChanged();
    await tester.pumpAndSettle();
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
  });
}

class _AsyncDispatcher implements PluginActionDispatcher {
  _AsyncDispatcher({required this.onDispatch});

  final Future<PluginActionResult> Function(
    String action,
    Map<String, Object?> params,
  )
  onDispatch;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) {
    return onDispatch(action, params);
  }
}
