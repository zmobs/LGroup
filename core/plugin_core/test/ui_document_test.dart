import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

import 'fixtures.dart';

Map<String, Object?> _doc(Map<String, Object?> root, {Object? onLoad}) {
  return <String, Object?>{
    'schemaVersion': 1,
    if (onLoad != null) 'onLoad': onLoad,
    'root': root,
  };
}

void main() {
  group('parsePluginUiDocument', () {
    test('合法 motto UI', () {
      final result = parsePluginUiDocument(
        mottoUi(),
        allowedActions: mottoActions,
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final document = result.value!;
      expect(document.title, '座右铭');
      expect(document.onLoad?.action, 'motto.load');
      expect(document.root.type, 'column');
      expect(document.root.children.length, 5);
      final repeater = document.root.children[1].children.single;
      expect(repeater.type, 'repeater');
      expect(repeater.props['bind'], 'form.mottos');
      expect(repeater.props['item'], isA<Map<String, Object?>>());
    });

    test('布局属性不覆盖组件自有属性（image.height）', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': 'icon.png',
          'height': 'lg',
          'width': 120,
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'text', 'text': 'x', 'height': 5000}),
      );
      expect(bad.ok, isFalse);
      expect(bad.issues.join('\n'), contains('height'));
    });

    test('list.source 与 items 互斥且至少其一', () {
      final both = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'source': <String, Object?>{'action': 'test.page'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
        }),
      );
      expect(both.ok, isFalse);
      expect(both.issues.join('\n'), contains('不能同时使用'));

      final neither = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
        }),
      );
      expect(neither.ok, isFalse);
      expect(neither.issues.join('\n'), contains('items 或 source 之一'));

      final sourceOnly = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'source': <String, Object?>{
            'action': 'test.page',
            'params': <String, Object?>{'kind': 'user'},
          },
          'pageSize': 20,
          'itemsKey': 'rows',
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
        }),
      );
      expect(sourceOnly.ok, isTrue, reason: sourceOnly.issues.join('\n'));
    });

    test('未知组件保留为 unknown，但整页仍可用', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'webview'}),
      );
      expect(result.value, isNotNull);
      expect(result.hasErrors, isTrue);
      expect(result.value!.root.unknown, isTrue);
      expect(result.value!.root.type, 'webview');
    });

    test('缺少必填属性', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'button', 'label': '保存'},
          ],
        }),
      );
      expect(result.value, isNotNull);
      expect(
        result.errors.any((issue) => issue.path.endsWith('onTap')),
        isTrue,
      );
    });

    test('输入组件只能绑定 form', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'textField', 'bind': 'state.name'}),
      );
      expect(result.hasErrors, isTrue);
      expect(result.errors.single.path, 'ui.root.bind');
    });

    test('未知格式化器', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.name', 'format': 'eval'},
        }),
      );
      expect(result.hasErrors, isTrue);
    });

    test('条件只允许白名单操作符', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'visibleIf': <String, Object?>{'path': 'state.ready', 'gt': 1},
        }),
      );
      expect(result.hasErrors, isTrue);
    });

    test('允许脚本动作使用单段 id', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '生成',
              'onTap': <String, Object?>{'action': 'generate'},
            },
          ],
        }),
        allowedActions: <String>{'generate'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('image.src 支持绑定宿主数据 URL', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': <String, Object?>{'bind': 'state.qrImage'},
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.props['src'], isA<Map<String, Object?>>());
    });

    test('动作必须在 allowedActions 里', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'onTap': <String, Object?>{'action': 'motto.save'},
            },
          ],
        }),
        allowedActions: const <String>{'ui.close'},
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any(
          (issue) => issue.message.contains('未在 manifest.uses'),
        ),
        isTrue,
      );
    });

    test('动作参数不支持字符串内插值', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'onTap': <String, Object?>{
                'action': 'motto.save',
                'params': <String, Object?>{'text': '前缀 {{state.name}}'},
              },
            },
          ],
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(result.hasErrors, isTrue);
    });

    test('图片路径不能跳出包目录', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'image', 'src': '../secret.png'}),
      );
      expect(result.hasErrors, isTrue);
    });

    test('repeater 模板必须绑定 item', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'repeater',
          'bind': 'form.items',
          'item': <String, Object?>{'type': 'textField', 'bind': 'form.x'},
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any((issue) => issue.path.endsWith('item.bind')),
        isTrue,
      );
    });

    test('非容器组件不接受 children', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': 'hello',
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'x'},
          ],
        }),
      );
      expect(result.hasErrors, isTrue);
    });

    test('根节点无效时 value 为 null', () {
      final result = parsePluginUiDocument(<Object?>[]);
      expect(result.value, isNull);
      expect(result.hasErrors, isTrue);
    });

    test('不支持的 schemaVersion 不给 value', () {
      final json = mottoUi()..['schemaVersion'] = 2;
      final result = parsePluginUiDocument(json, allowedActions: mottoActions);
      expect(result.value, isNull);
      expect(result.hasErrors, isTrue);
    });

    test('onLoad 也受 allowedActions 约束', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'column'},
          onLoad: <String, Object?>{'action': 'motto.load'},
        ),
        allowedActions: const <String>{'motto.save'},
      );
      expect(result.hasErrors, isTrue);
    });

    test('visibleIf 合法时保留条件', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'visibleIf': <String, Object?>{'path': 'state.ready', 'equals': true},
        }),
        allowedActions: const <String>{},
      );
      expect(result.ok, isTrue);
      expect(result.value!.root.visibleIf?.op, PluginUiConditionOp.equals);
      expect(result.value!.root.visibleIf?.value, isTrue);
    });

    test('checkbox / segmented / dialog 通过校验', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'checkbox',
              'bind': 'form.agree',
              'label': '同意',
              'onChange': <String, Object?>{'action': 'test.save'},
            },
            <String, Object?>{
              'type': 'segmented',
              'bind': 'form.view',
              'options': <Object?>[
                <String, Object?>{'label': '条目', 'value': 'entries'},
                <String, Object?>{'label': '源码', 'value': 'source'},
              ],
            },
            <String, Object?>{
              'type': 'dialog',
              'bind': 'form.dialogOpen',
              'title': '编辑',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': '内容'},
              ],
            },
          ],
        }),
        allowedActions: const <String>{'test.save'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('codeEditor / dataGrid 通过校验', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'codeEditor', 'bind': 'form.sql'},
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
                    'action': 'test.delete',
                    'params': <String, Object?>{'name': '{{item.name}}'},
                  },
                },
              ],
            },
          ],
        }),
        allowedActions: const <String>{'test.delete'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('dynamicForm 通过校验，bind 必须是 form 绑定', () {
      final valid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dynamicForm',
          'fields': <String, Object?>{'bind': 'state.fields'},
          'bind': 'form.row',
          'emptyText': '暂无字段',
          'gap': 'sm',
        }),
      );
      expect(valid.ok, isTrue, reason: valid.issues.join('\n'));

      final invalidBind = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dynamicForm',
          'fields': <String, Object?>{'bind': 'state.fields'},
          'bind': 'state.row',
        }),
      );
      expect(invalidBind.hasErrors, isTrue);

      final invalidFields = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dynamicForm',
          'fields': <Object?>[],
          'bind': 'form.row',
        }),
      );
      expect(invalidFields.hasErrors, isTrue);
    });

    test('dialog.bind 只能是 form 绑定', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dialog',
          'bind': 'state.open',
          'title': '编辑',
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any(
          (issue) =>
              issue.path.endsWith('dialog.bind') || issue.path.endsWith('bind'),
        ),
        isTrue,
      );
    });
  });

  group('事件订阅', () {
    Map<String, Object?> _docWithSubscriptions(Object? subscriptions) {
      return <String, Object?>{
        'schemaVersion': 1,
        'subscriptions': subscriptions,
        'root': <String, Object?>{'type': 'column'},
      };
    }

    test('解析出订阅与处理动作', () {
      final result = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{
            'id': 'reminder',
            'source': 'reminder.due',
            'channel': 'diary',
            'onEvent': <String, Object?>{
              'action': 'reminder.refresh',
              'params': <String, Object?>{'from': '{{state.count}}'},
            },
          },
        ]),
        allowedActions: <String>{'reminder.refresh'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final subscriptions = result.value!.subscriptions;
      expect(subscriptions, hasLength(1));
      expect(subscriptions.single.id, 'reminder');
      expect(subscriptions.single.source, 'reminder.due');
      expect(subscriptions.single.channel, 'diary');
      expect(subscriptions.single.onEvent?.action, 'reminder.refresh');
    });

    test('没有声明订阅时为空列表', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column'}),
      );
      expect(result.ok, isTrue);
      expect(result.value!.subscriptions, isEmpty);
    });

    test('订阅 id 缺失、重复或非法时报错', () {
      final missing = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{'source': 'reminder.due'},
        ]),
      );
      expect(missing.hasErrors, isTrue);

      final duplicated = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{'id': 'a', 'source': 'reminder.due'},
          <String, Object?>{'id': 'a', 'source': 'reminder.due'},
        ]),
      );
      expect(duplicated.hasErrors, isTrue);

      final invalid = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{'id': 'Bad Id', 'source': 'reminder.due'},
        ]),
      );
      expect(invalid.hasErrors, isTrue);
    });

    test('缺少事件源时报错', () {
      final result = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{'id': 'reminder'},
        ]),
      );
      expect(result.hasErrors, isTrue);
    });

    test('处理动作未声明时报错', () {
      final result = parsePluginUiDocument(
        _docWithSubscriptions(<Object?>[
          <String, Object?>{
            'id': 'reminder',
            'source': 'reminder.due',
            'onEvent': <String, Object?>{'action': 'reminder.refresh'},
          },
        ]),
        allowedActions: <String>{'other.action'},
      );
      expect(result.hasErrors, isTrue);
    });

    test('subscriptions 不是数组时报错', () {
      final result = parsePluginUiDocument(
        _docWithSubscriptions(<String, Object?>{'id': 'reminder'}),
      );
      expect(result.hasErrors, isTrue);
    });
  });

  group('keyGrid 与生命周期', () {
    test('keyGrid 接受静态键位与状态通道', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'keyGrid',
          'columns': 8,
          'rows': 2,
          'keys': <Object?>[
            <String, Object?>{
              'id': 'C4',
              'label': 'A',
              'x': 0,
              'y': 0,
              'w': 1,
              'h': 2,
              'kind': 'white',
            },
            <String, Object?>{
              'id': 'C#4',
              'label': 'W',
              'x': 0.7,
              'y': 0,
              'w': 0.6,
              'h': 1.2,
              'kind': 'black',
            },
          ],
          'active': <String, Object?>{
            'session': '{{state.captureSession}}',
            'field': 'pressed',
          },
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.type, 'keyGrid');
    });

    test('keyGrid 缺少 keys 时报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'keyGrid'}),
      );
      expect(result.hasErrors, isTrue);
    });

    test('生命周期动作受 allowedActions 约束并解析成功', () {
      const actions = <String>{'test.show', 'test.hide', 'test.dispose'};
      final result = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'lifecycle': <String, Object?>{
          'show': <String, Object?>{'action': 'test.show'},
          'hide': <String, Object?>{'action': 'test.hide'},
          'dispose': <String, Object?>{'action': 'test.dispose'},
        },
        'root': <String, Object?>{'type': 'column'},
      }, allowedActions: actions);
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.lifecycle.show?.action, 'test.show');
      expect(result.value!.lifecycle.hide?.action, 'test.hide');
      expect(result.value!.lifecycle.dispose?.action, 'test.dispose');
    });

    test('未声明的生命周期动作报错', () {
      final result = parsePluginUiDocument(<String, Object?>{
        'schemaVersion': 1,
        'lifecycle': <String, Object?>{
          'hide': <String, Object?>{'action': 'test.hide'},
        },
        'root': <String, Object?>{'type': 'column'},
      }, allowedActions: const <String>{});
      expect(result.hasErrors, isTrue);
    });

    test('padding none 与 transition 过渡属性通过校验', () {
      final result = parsePluginUiDocument(_doc(<String, Object?>{
        'type': 'column',
        'padding': 'none',
        'children': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': '你好',
            'transition': 'fade',
          },
        ],
      }));
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.props['padding'], 'none');
      expect(result.value!.root.children.single.props['transition'], 'fade');
    });

    test('非法的 transition 值报错', () {
      final result = parsePluginUiDocument(_doc(<String, Object?>{
        'type': 'text',
        'text': '你好',
        'transition': 'bounce',
      }));
      expect(result.hasErrors, isTrue);
    });
  });
}
