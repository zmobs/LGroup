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
          'visibleIf': <String, Object?>{
            'path': 'state.ready',
            'greaterThan': 1,
          },
        }),
      );
      expect(result.hasErrors, isTrue);
    });

    test('条件支持数值比较与 all / any / not 组合', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'visibleIf': <String, Object?>{
            'all': <Object?>[
              <String, Object?>{
                'any': <Object?>[
                  <String, Object?>{'path': 'state.count', 'gt': 0},
                  <String, Object?>{'path': 'state.count', 'lte': -1},
                ],
              },
              <String, Object?>{
                'not': <String, Object?>{
                  'path': 'state.hidden',
                  'equals': true,
                },
              },
              <String, Object?>{'path': 'state.name', 'contains': 'a'},
            ],
          },
        }),
      );
      expect(result.hasErrors, isFalse, reason: result.errors.join('; '));
      final condition = result.value!.root.visibleIf!;
      expect(condition.op, PluginUiConditionOp.all);
      expect(condition.children, hasLength(3));
      expect(condition.children.first.op, PluginUiConditionOp.any);
      expect(condition.children[1].op, PluginUiConditionOp.not);
    });

    test('组合条件拒绝空数组与过深嵌套', () {
      final empty = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'visibleIf': <String, Object?>{'all': <Object?>[]},
        }),
      );
      expect(empty.hasErrors, isTrue);
      Object? nested = <String, Object?>{'path': 'state.a', 'equals': 1};
      for (var i = 0; i < 8; i++) {
        nested = <String, Object?>{'not': nested};
      }
      final deep = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'visibleIf': nested}),
      );
      expect(deep.hasErrors, isTrue);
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

    test('动作参数支持字符串模板', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'onTap': <String, Object?>{
                'action': 'motto.save',
                'params': <String, Object?>{
                  'text': '前缀 {{state.name | upper}} 后缀',
                  'url': 'https://{{state.host}}/{{state.path}}',
                },
              },
            },
          ],
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(ok.hasErrors, isFalse, reason: ok.errors.join('; '));

      final badTransform = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'motto.save',
            'params': <String, Object?>{'text': '{{state.name | eval}}'},
          },
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(badTransform.hasErrors, isTrue);

      final unmatched = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'motto.save',
            'params': <String, Object?>{'text': '{{state.name'},
          },
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(unmatched.hasErrors, isTrue);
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

    test('任意节点可以声明 onTap / onLongPress / disabledIf', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'row',
          'onTap': <String, Object?>{
            'action': 'motto.save',
            'params': <String, Object?>{'text': '{{state.name}}'},
          },
          'onLongPress': <String, Object?>{'action': 'motto.save'},
          'disabledIf': <String, Object?>{'path': 'state.busy', 'equals': true},
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '行'},
          ],
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(ok.hasErrors, isFalse, reason: ok.errors.join('; '));

      final undeclared = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': '行',
          'onTap': <String, Object?>{'action': 'motto.save'},
        }),
        allowedActions: const <String>{'ui.close'},
      );
      expect(undeclared.hasErrors, isTrue);
    });

    test('展示属性支持 state 绑定（含列表项 item.*）', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'gap': <String, Object?>{'bind': 'state.gap'},
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': <String, Object?>{'bind': 'state.actionLabel'},
              'size': <String, Object?>{'bind': 'state.buttonSize'},
              'compact': <String, Object?>{'bind': 'state.compact'},
              'onTap': <String, Object?>{'action': 'motto.save'},
            },
            <String, Object?>{
              'type': 'text',
              'text': '正文',
              'size': <String, Object?>{'bind': 'state.size'},
              'weight': <String, Object?>{'bind': 'state.weight'},
              'maxLines': <String, Object?>{'bind': 'state.maxLines'},
            },
            <String, Object?>{
              'type': 'list',
              'items': <String, Object?>{'bind': 'state.rows'},
              'item': <String, Object?>{
                'type': 'button',
                'label': <String, Object?>{'bind': 'item.label'},
                'onTap': <String, Object?>{'action': 'motto.save'},
              },
            },
          ],
        }),
        allowedActions: const <String>{'motto.save'},
      );
      expect(ok.hasErrors, isFalse, reason: ok.errors.join('; '));
    });

    test('select.options 支持 state 绑定', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'select',
          'bind': 'form.pick',
          'options': <String, Object?>{'bind': 'state.options'},
        }),
      );
      expect(ok.hasErrors, isFalse, reason: ok.errors.join('; '));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'select',
          'bind': 'form.pick',
          'options': <String, Object?>{'bind': 'bogus.options'},
        }),
      );
      expect(bad.hasErrors, isTrue);
    });

    test('transition 对象形式与非法参数', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': '内容',
          'transition': <String, Object?>{
            'type': 'slide',
            'durationMs': 300,
            'curve': 'easeInOut',
            'offset': 0.2,
            'direction': 'left',
          },
        }),
      );
      expect(ok.hasErrors, isFalse, reason: ok.errors.join('; '));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': '内容',
          'transition': <String, Object?>{'type': 'bounce', 'durationMs': 5000},
        }),
      );
      expect(bad.hasErrors, isTrue);
    });

    test('padding none 与 transition 过渡属性通过校验', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'padding': 'none',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': '你好',
              'transition': 'fade',
            },
          ],
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.props['padding'], 'none');
      expect(result.value!.root.children.single.props['transition'], 'fade');
    });

    test('text.autoFit 支持布尔值与绑定，非法值报错', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': '你好', 'autoFit': true},
            <String, Object?>{
              'type': 'text',
              'text': '你好',
              'autoFit': <String, Object?>{'bind': 'state.autoFit'},
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));
      expect(ok.value!.root.children.first.props['autoFit'], isTrue);

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'text', 'text': '你好', 'autoFit': 'yes'}),
      );
      expect(bad.hasErrors, isTrue);
    });

    test('非法的 transition 值报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': '你好',
          'transition': 'bounce',
        }),
      );
      expect(result.hasErrors, isTrue);
    });

    test('Loading 语义：button.busyLabel、list.loadingBind、progress 不确定进度', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'progress', 'label': '扫描中'},
            <String, Object?>{
              'type': 'list',
              'items': <String, Object?>{'bind': 'state.rows'},
              'loadingBind': <String, Object?>{'bind': 'state.loading'},
              'item': <String, Object?>{'type': 'text', 'text': 'x'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'busyLabel': '保存中…',
              'onTap': <String, Object?>{'action': 'test.save'},
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));
      final list = ok.value!.root.children[1];
      expect(list.props['loadingBind'], isA<Map<String, Object?>>());
      final button = ok.value!.root.children[2];
      expect(button.props['busyLabel'], '保存中…');

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'loadingBind': <String, Object?>{'bind': 'bogus.loading'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
        }),
      );
      expect(bad.hasErrors, isTrue);
    });
  });

  group('布局表达与多动作', () {
    test('gap 支持数值、token 与绑定，非法值报错', () {
      final numeric = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'gap': 8}),
      );
      expect(numeric.ok, isTrue, reason: numeric.issues.join('\n'));

      final bound = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'gap': <String, Object?>{'bind': 'state.gap'},
        }),
      );
      expect(bound.ok, isTrue, reason: bound.issues.join('\n'));

      final token = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'gap': 'sm'}),
      );
      expect(token.ok, isTrue, reason: token.issues.join('\n'));

      final tooLarge = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'gap': 999}),
      );
      expect(tooLarge.hasErrors, isTrue);

      final badToken = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'gap': 'huge'}),
      );
      expect(badToken.hasErrors, isTrue);
    });

    test('padding 支持边对象与绑定，负值/未知键报错', () {
      final valid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'padding': <String, Object?>{'top': 8, 'left': 'sm'},
        }),
      );
      expect(valid.ok, isTrue, reason: valid.issues.join('\n'));

      final bound = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'padding': <String, Object?>{'bind': 'form.pad'},
        }),
      );
      expect(bound.ok, isTrue, reason: bound.issues.join('\n'));

      final negative = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'padding': <String, Object?>{'top': -1},
        }),
      );
      expect(negative.hasErrors, isTrue);

      final unknownKey = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'padding': <String, Object?>{'start': 8},
        }),
      );
      expect(unknownKey.hasErrors, isTrue);
    });

    test('minWidth/maxWidth/minHeight/maxHeight 支持数值与绑定', () {
      final valid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'minWidth': 120,
          'maxWidth': <String, Object?>{'bind': 'state.maxWidth'},
          'minHeight': 40,
          'maxHeight': 800,
        }),
      );
      expect(valid.ok, isTrue, reason: valid.issues.join('\n'));

      final tooLarge = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'minWidth': 4097}),
      );
      expect(tooLarge.hasErrors, isTrue);

      final badString = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'maxHeight': 'lg'}),
      );
      expect(badString.hasErrors, isTrue);
    });

    test('onTap / onLongPress 支持动作数组（最多 8 个）', () {
      final valid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'onTap': <Object?>[
            <String, Object?>{'action': 'a.b'},
            <String, Object?>{'action': 'a.c'},
          ],
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '确定',
              'onTap': <String, Object?>{'action': 'a.b'},
            },
          ],
        }),
      );
      expect(valid.ok, isTrue, reason: valid.issues.join('\n'));

      final empty = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'onTap': <Object?>[]}),
      );
      expect(empty.hasErrors, isTrue);

      final nonObject = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'onTap': <Object?>[
            <String, Object?>{'action': 'a.b'},
            'a.c',
          ],
        }),
      );
      expect(nonObject.hasErrors, isTrue);
    });

    test('dialog 支持 size 与叶子 actions', () {
      final valid = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dialog',
          'bind': 'form.dialogOpen',
          'title': '确认',
          'size': 'lg',
          'actions': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '确定',
              'onTap': <String, Object?>{'action': 'a.b'},
            },
          ],
        }),
      );
      expect(valid.ok, isTrue, reason: valid.issues.join('\n'));

      final badSize = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dialog',
          'bind': 'form.dialogOpen',
          'title': '确认',
          'size': 'xl',
        }),
      );
      expect(badSize.hasErrors, isTrue);

      final containerAction = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dialog',
          'bind': 'form.dialogOpen',
          'title': '确认',
          'actions': <Object?>[
            <String, Object?>{'type': 'row', 'children': <Object?>[]},
          ],
        }),
      );
      expect(containerAction.hasErrors, isTrue);

      final missingType = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dialog',
          'bind': 'form.dialogOpen',
          'title': '确认',
          'actions': <Object?>[
            <String, Object?>{'label': '确定'},
          ],
        }),
      );
      expect(missingType.hasErrors, isTrue);
    });
  });

  group('dataGrid rowActions 通用节点', () {
    Map<String, Object?> docWithRowActions(List<Object?> rowActions) {
      return _doc(<String, Object?>{
        'type': 'dataGrid',
        'rows': <String, Object?>{'bind': 'state.rows'},
        'columns': <Object?>[
          <String, Object?>{'key': 'name', 'label': '名称'},
        ],
        'rowActions': rowActions,
      });
    }

    test('合法 typed switch 解析通过且无 error', () {
      final result = parsePluginUiDocument(
        docWithRowActions(<Object?>[
          <String, Object?>{
            'type': 'switch',
            'bind': 'item.enabled',
            'label': '启用',
            'onChange': <String, Object?>{
              'action': 'test.toggle',
              'params': <String, Object?>{
                'value': '{{event.value}}',
                'name': '{{item.name}}',
              },
            },
          },
        ]),
        allowedActions: const <String>{'test.toggle'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.errors, isEmpty);
    });

    test('typed 容器组件报 error', () {
      for (final type in const <String>['row', 'column']) {
        final result = parsePluginUiDocument(
          docWithRowActions(<Object?>[
            <String, Object?>{'type': type, 'children': <Object?>[]},
          ]),
        );
        expect(result.hasErrors, isTrue, reason: type);
        expect(
          result.errors.any((issue) => issue.message.contains('容器组件')),
          isTrue,
          reason: type,
        );
      }
    });

    test('typed switch 在 item 模板里必须绑定 form/item', () {
      final missingBind = parsePluginUiDocument(
        docWithRowActions(<Object?>[
          <String, Object?>{'type': 'switch', 'label': '启用'},
        ]),
      );
      expect(missingBind.hasErrors, isTrue);
      expect(
        missingBind.errors.any((issue) => issue.path.endsWith('bind')),
        isTrue,
      );

      final stateBind = parsePluginUiDocument(
        docWithRowActions(<Object?>[
          <String, Object?>{'type': 'switch', 'bind': 'state.enabled'},
        ]),
      );
      expect(stateBind.hasErrors, isTrue);
      expect(
        stateBind.errors.any((issue) => issue.path.endsWith('bind')),
        isTrue,
      );
    });

    test('旧式按钮 rowActions 仍解析通过', () {
      final result = parsePluginUiDocument(
        docWithRowActions(<Object?>[
          <String, Object?>{
            'label': '删除',
            'variant': 'danger',
            'onTap': <String, Object?>{
              'action': 'test.delete',
              'params': <String, Object?>{'name': '{{item.name}}'},
            },
          },
        ]),
        allowedActions: const <String>{'test.delete'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('tabs + 两个 tab 合法通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'tabs',
          'bind': 'form.activeTab',
          'gap': 'sm',
          'children': <Object?>[
            <String, Object?>{
              'type': 'tab',
              'label': '基本',
              'icon': 'settings',
              'badge': '2',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': '一'},
              ],
            },
            <String, Object?>{
              'type': 'tab',
              'label': '高级',
              'children': <Object?>[
                <String, Object?>{'type': 'text', 'text': '二'},
              ],
            },
          ],
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      expect(result.value!.root.type, 'tabs');
      expect(result.value!.root.children, hasLength(2));
      expect(result.value!.root.children.first.type, 'tab');
    });

    test('tab 出现在 tabs 外报 error', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{'type': 'tab', 'label': '孤立'},
          ],
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any((issue) => issue.message.contains('tab 只能作为')),
        isTrue,
      );
    });

    test('tabs 子节点含非 tab 报 error', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'tabs',
          'children': <Object?>[
            <String, Object?>{
              'type': 'tab',
              'label': '基本',
              'children': <Object?>[],
            },
            <String, Object?>{'type': 'text', 'text': '不是 tab'},
          ],
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any((issue) => issue.message.contains('必须是 tab')),
        isTrue,
      );
    });

    test('tabs 空子节点 / 缺 children 报 error', () {
      final empty = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'tabs',
          'children': <Object?>[],
        }),
      );
      expect(empty.hasErrors, isTrue);
      expect(
        empty.errors.any((issue) => issue.message.contains('至少需要一个 tab')),
        isTrue,
      );

      final missing = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'tabs'}),
      );
      expect(missing.hasErrors, isTrue);
      expect(
        missing.errors.any((issue) => issue.message.contains('至少需要一个 tab')),
        isTrue,
      );
    });

    test('tab 缺 label 报 error', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'tabs',
          'children': <Object?>[
            <String, Object?>{'type': 'tab', 'children': <Object?>[]},
          ],
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any((issue) => issue.path.endsWith('label')),
        isTrue,
      );
    });

    test('textField / codeEditor minLength 与 pattern 合法通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'textField',
              'bind': 'form.name',
              'minLength': 0,
              'maxLength': 40,
              'pattern': r'^[a-z]+$',
            },
            <String, Object?>{
              'type': 'codeEditor',
              'bind': 'form.sql',
              'minLength': 1,
              'maxLength': 4000,
              'pattern': r'^SELECT.*',
            },
          ],
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('pattern 非法正则报 error，路径指向 pattern', () {
      final textField = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'textField',
          'bind': 'form.name',
          'pattern': '[',
        }),
      );
      expect(textField.hasErrors, isTrue);
      expect(
        textField.errors.any((issue) => issue.path.endsWith('pattern')),
        isTrue,
      );

      final codeEditor = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'codeEditor',
          'bind': 'form.sql',
          'pattern': '(unclosed',
        }),
      );
      expect(codeEditor.hasErrors, isTrue);
      expect(
        codeEditor.errors.any((issue) => issue.path.endsWith('pattern')),
        isTrue,
      );
    });

    test('button validate 布尔与绑定通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'validate': true,
              'onTap': <String, Object?>{'action': 'test.save'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '提交',
              'validate': <String, Object?>{'bind': 'state.validate'},
              'onTap': <String, Object?>{'action': 'test.save'},
            },
          ],
        }),
        allowedActions: const <String>{'test.save'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('checkbox required 通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'checkbox',
          'bind': 'form.agree',
          'label': '同意',
          'required': true,
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('dataGrid pageSize 合法通过、越界报 error', () {
      Map<String, Object?> grid(Object? pageSize) => _doc(<String, Object?>{
        'type': 'dataGrid',
        'rows': <String, Object?>{'bind': 'state.rows'},
        'columns': <Object?>[
          <String, Object?>{'key': 'name', 'label': '名称'},
        ],
        'pageSize': pageSize,
      });

      final ok = parsePluginUiDocument(grid(20));
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      for (final badValue in const <int>[0, 201]) {
        final bad = parsePluginUiDocument(grid(badValue));
        expect(bad.hasErrors, isTrue, reason: '$badValue');
        expect(
          bad.errors.any((issue) => issue.path.endsWith('pageSize')),
          isTrue,
          reason: '$badValue',
        );
      }
    });

    test('非 onChange 位置也接受 {{event.value}} 模板', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'button',
          'label': '触发',
          'onTap': <String, Object?>{
            'action': 'test.save',
            'params': <String, Object?>{'value': '{{event.value}}'},
          },
        }),
        allowedActions: const <String>{'test.save'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });
  });

  group('批次 3：refresh 与动作超时/去抖', () {
    Map<String, Object?> docWithRefresh(Object? refresh) {
      return <String, Object?>{
        'schemaVersion': 1,
        if (refresh != null) 'refresh': refresh,
        'root': <String, Object?>{'type': 'column'},
      };
    }

    test('refresh 合法解析', () {
      final result = parsePluginUiDocument(
        docWithRefresh(<String, Object?>{
          'intervalSeconds': 30,
          'action': <String, Object?>{'action': 'a.b'},
        }),
        allowedActions: const <String>{'a.b'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final refresh = result.value!.refresh!;
      expect(refresh.intervalSeconds, 30);
      expect(refresh.action.action, 'a.b');
    });

    test('refresh intervalSeconds 越界报错', () {
      for (final value in const <int>[0, 3601]) {
        final result = parsePluginUiDocument(
          docWithRefresh(<String, Object?>{
            'intervalSeconds': value,
            'action': <String, Object?>{'action': 'a.b'},
          }),
          allowedActions: const <String>{'a.b'},
        );
        expect(result.hasErrors, isTrue, reason: '$value');
        expect(
          result.errors.any(
            (issue) => issue.path.endsWith('refresh.intervalSeconds'),
          ),
          isTrue,
          reason: '$value',
        );
      }
    });

    test('refresh 缺少 action 或非对象报错', () {
      final missing = parsePluginUiDocument(
        docWithRefresh(<String, Object?>{'intervalSeconds': 30}),
      );
      expect(missing.hasErrors, isTrue);
      expect(
        missing.errors.any((issue) => issue.path.endsWith('refresh.action')),
        isTrue,
      );

      final notObject = parsePluginUiDocument(docWithRefresh('30'));
      expect(notObject.hasErrors, isTrue);
      expect(
        notObject.errors.any((issue) => issue.path.endsWith('refresh')),
        isTrue,
      );
    });

    test('刷新动作受 allowedActions 约束', () {
      final result = parsePluginUiDocument(
        docWithRefresh(<String, Object?>{
          'intervalSeconds': 30,
          'action': <String, Object?>{'action': 'a.b'},
        }),
        allowedActions: const <String>{},
      );
      expect(result.hasErrors, isTrue);
    });

    test('动作 timeoutMs / debounceMs 合法解析', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'button',
          'label': '保存',
          'onTap': <String, Object?>{
            'action': 'a.b',
            'timeoutMs': 1000,
            'debounceMs': 300,
          },
        }),
        allowedActions: const <String>{'a.b'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));

      final onLoad = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'column'},
          onLoad: <String, Object?>{
            'action': 'a.b',
            'timeoutMs': 120000,
            'debounceMs': 0,
          },
        ),
        allowedActions: const <String>{'a.b'},
      );
      expect(onLoad.ok, isTrue, reason: onLoad.issues.join('\n'));
      expect(onLoad.value!.onLoad!.timeoutMs, 120000);
      expect(onLoad.value!.onLoad!.debounceMs, 0);
    });

    test('onTap 带 timeoutMs / debounceMs 字段校验并保留', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '确定',
              'onTap': <String, Object?>{
                'action': 'a.b',
                'timeoutMs': 1000,
                'debounceMs': 300,
              },
            },
          ],
        }),
        allowedActions: const <String>{'a.b'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final onTap = result.value!.root.children.single.props['onTap'];
      expect(onTap, isA<Map<String, Object?>>());
      expect((onTap as Map<String, Object?>)['timeoutMs'], 1000);
      expect(onTap['debounceMs'], 300);
    });

    test('动作超时/去抖非法范围报错', () {
      final timeoutCases = <int>[50, 700000];
      for (final value in timeoutCases) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': 'x',
            'onTap': <String, Object?>{
              'action': 'a.b',
              'timeoutMs': value,
            },
          }),
          allowedActions: const <String>{'a.b'},
        );
        expect(result.hasErrors, isTrue, reason: '$value');
        expect(
          result.errors.any((issue) => issue.path.endsWith('timeoutMs')),
          isTrue,
          reason: '$value',
        );
      }

      final debounce = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': 'x',
          'onTap': <String, Object?>{
            'action': 'a.b',
            'debounceMs': 6000,
          },
        }),
        allowedActions: const <String>{'a.b'},
      );
      expect(debounce.hasErrors, isTrue);
      expect(
        debounce.errors.any((issue) => issue.path.endsWith('debounceMs')),
        isTrue,
      );
    });
  });

  group('批次 3：无障碍、text 与 image 增强', () {
    test('semanticsLabel 字符串与绑定通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'semanticsLabel': '列表容器',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': 'x',
              'semanticsLabel': <String, Object?>{'bind': 'state.label'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '保存',
              'onTap': <String, Object?>{'action': 'a.b'},
              'semanticsLabel': '保存按钮',
            },
          ],
        }),
        allowedActions: const <String>{'a.b'},
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('semanticsLabel 过长或类型非法报错', () {
      final tooLong = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': 'x',
          'semanticsLabel': 'a' * 101,
        }),
      );
      expect(tooLong.hasErrors, isTrue);
      expect(
        tooLong.errors.any((issue) => issue.path.endsWith('semanticsLabel')),
        isTrue,
      );

      final badType = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': 'x',
          'semanticsLabel': 42,
        }),
      );
      expect(badType.hasErrors, isTrue);
      expect(
        badType.errors.any((issue) => issue.path.endsWith('semanticsLabel')),
        isTrue,
      );
    });

    test('text selectable 与 overflow 合法通过、非法 overflow 报错', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': 'a',
              'selectable': true,
              'overflow': 'ellipsis',
            },
            <String, Object?>{
              'type': 'text',
              'text': 'b',
              'selectable': <String, Object?>{'bind': 'state.selectable'},
              'overflow': <String, Object?>{'bind': 'state.overflow'},
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));
      expect(ok.value!.root.children.first.props['selectable'], isTrue);
      expect(ok.value!.root.children.first.props['overflow'], 'ellipsis');

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': 'x',
          'overflow': 'scroll',
        }),
      );
      expect(bad.hasErrors, isTrue);
      expect(
        bad.errors.any((issue) => issue.path.endsWith('overflow')),
        isTrue,
      );
    });

    test('image placeholder/errorText/aspectRatio/radius 合法通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': 'icon.png',
          'placeholder': '加载中',
          'errorText': <String, Object?>{'bind': 'state.errText'},
          'aspectRatio': 1.5,
          'radius': 'md',
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));

      final boundRatio = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': 'icon.png',
          'aspectRatio': <String, Object?>{'bind': 'state.ratio'},
          'radius': 'none',
        }),
      );
      expect(boundRatio.ok, isTrue, reason: boundRatio.issues.join('\n'));
    });

    test('image aspectRatio 越界与 radius 非法值报错', () {
      for (final value in const <num>[0, 11]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'image',
            'src': 'icon.png',
            'aspectRatio': value,
          }),
        );
        expect(result.hasErrors, isTrue, reason: '$value');
        expect(
          result.errors.any((issue) => issue.path.endsWith('aspectRatio')),
          isTrue,
          reason: '$value',
        );
      }

      final badRadius = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': 'icon.png',
          'radius': 'xl',
        }),
      );
      expect(badRadius.hasErrors, isTrue);
      expect(
        badRadius.errors.any((issue) => issue.path.endsWith('radius')),
        isTrue,
      );

      final badPlaceholder = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'image',
          'src': 'icon.png',
          'placeholder': 'a' * 81,
        }),
      );
      expect(badPlaceholder.hasErrors, isTrue);
    });

    test('动作 retry 合法 0/3 解析到 ActionRef，越界报错', () {
      for (final retry in const <int>[0, 3]) {
        final result = parsePluginUiDocument(
          _doc(
            <String, Object?>{'type': 'text', 'text': 'x'},
            onLoad: <String, Object?>{
              'action': 'motto.load',
              'retry': retry,
            },
          ),
          allowedActions: mottoActions,
        );
        expect(result.ok, isTrue, reason: result.issues.join('\n'));
        expect(result.value!.onLoad!.retry, retry);
        expect(result.value!.onLoad!.toJson()['retry'], retry);
      }

      for (final retry in const <int>[4, -1]) {
        final result = parsePluginUiDocument(
          _doc(
            <String, Object?>{'type': 'text', 'text': 'x'},
            onLoad: <String, Object?>{
              'action': 'motto.load',
              'retry': retry,
            },
          ),
          allowedActions: mottoActions,
        );
        expect(result.hasErrors, isTrue, reason: '$retry');
        expect(
          result.errors.any((issue) => issue.path == 'ui.onLoad.retry'),
          isTrue,
          reason: '$retry',
        );
      }
    });

    test('textField autofocus 与 onChange 校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'textField',
              'bind': 'form.name',
              'autofocus': true,
              'onChange': <String, Object?>{'action': 'motto.save'},
            },
            <String, Object?>{
              'type': 'textField',
              'bind': 'form.title',
              'autofocus': <String, Object?>{'bind': 'state.autoFocus'},
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'textField',
          'bind': 'form.name',
          'onChange': <String, Object?>{'params': <String, Object?>{}},
        }),
      );
      expect(bad.hasErrors, isTrue);
      expect(
        bad.errors.any((issue) => issue.path.endsWith('onChange.action')),
        isTrue,
      );
    });

    test('list 排序/过滤/搜索字段校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
          'sortBy': 'name',
          'sortOrder': 'asc',
          'searchBind': 'form.search',
          'searchFields': <Object?>['name', 'description'],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final badBind = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
          'searchBind': 'state.search',
        }),
      );
      expect(badBind.hasErrors, isTrue);
      expect(
        badBind.errors.any((issue) => issue.path.endsWith('searchBind')),
        isTrue,
      );

      final badOrder = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
          'sortOrder': 'up',
        }),
      );
      expect(badOrder.hasErrors, isTrue);
      expect(
        badOrder.errors.any((issue) => issue.path.endsWith('sortOrder')),
        isTrue,
      );

      final badFields = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'list',
          'items': <String, Object?>{'bind': 'state.rows'},
          'item': <String, Object?>{'type': 'text', 'text': 'x'},
          'searchFields': 'name',
        }),
      );
      expect(badFields.hasErrors, isTrue);
      expect(
        badFields.errors.any((issue) => issue.path.endsWith('searchFields')),
        isTrue,
      );
    });

    test('dataGrid onRowTap/sort/columns.width 校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'dataGrid',
          'rows': <String, Object?>{'bind': 'state.rows'},
          'columns': <Object?>[
            <String, Object?>{
              'key': 'name',
              'label': '名称',
              'width': 120,
            },
          ],
          'onRowTap': <String, Object?>{'action': 'motto.load'},
          'sortBy': 'name',
          'sortOrder': 'desc',
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      for (final width in const <num>[10, 2000]) {
        final bad = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'dataGrid',
            'rows': <String, Object?>{'bind': 'state.rows'},
            'columns': <Object?>[
              <String, Object?>{
                'key': 'name',
                'label': '名称',
                'width': width,
              },
            ],
          }),
        );
        expect(bad.hasErrors, isTrue, reason: '$width');
        expect(
          bad.errors.any((issue) => issue.path.endsWith('.width')),
          isTrue,
          reason: '$width',
        );
      }
    });

    test('radioGroup 合法与非法校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.choice',
          'label': '选项',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
            <String, Object?>{'value': 'b', 'label': 'B'},
          ],
          'required': true,
          'onChange': <String, Object?>{'action': 'test.refresh'},
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final badBind = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'radioGroup',
          'bind': 'state.choice',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
          ],
        }),
      );
      expect(badBind.hasErrors, isTrue);
      expect(badBind.errors.any((issue) => issue.path.endsWith('.bind')), isTrue);

      final badOptions = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.choice',
          'options': 'bad',
        }),
      );
      expect(badOptions.hasErrors, isTrue);
      expect(
        badOptions.errors.any((issue) => issue.path.endsWith('.options')),
        isTrue,
      );

      final boundOptions = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.choice',
          'options': <String, Object?>{'bind': 'state.options'},
        }),
      );
      expect(boundOptions.ok, isTrue, reason: boundOptions.issues.join('\n'));

      final badOnChange = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'radioGroup',
          'bind': 'form.choice',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
          ],
          'onChange': <String, Object?>{'params': <String, Object?>{}},
        }),
      );
      expect(badOnChange.hasErrors, isTrue);
      expect(
        badOnChange.errors.any((issue) => issue.path.contains('onChange')),
        isTrue,
      );
    });

    test('badge 合法与非法校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'badge', 'label': '新', 'tone': 'success'}),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final missingLabel = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'badge', 'tone': 'primary'}),
      );
      expect(missingLabel.hasErrors, isTrue);
      expect(
        missingLabel.errors.any((issue) => issue.path.endsWith('.label')),
        isTrue,
      );

      final badTone = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'badge', 'label': '新', 'tone': 'info'}),
      );
      expect(badTone.hasErrors, isTrue);
      expect(
        badTone.errors.any((issue) => issue.path.endsWith('.tone')),
        isTrue,
      );
    });

    test('datePicker/timePicker 合法与非法校验', () {
      for (final type in const <String>['datePicker', 'timePicker']) {
        final ok = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': type,
            'bind': 'form.when',
            'label': '时间',
            'placeholder': '请选择',
            'required': true,
            'onChange': <String, Object?>{'action': 'test.refresh'},
          }),
        );
        expect(ok.ok, isTrue, reason: '$type: ${ok.issues.join('\n')}');

        final badBind = parsePluginUiDocument(
          _doc(<String, Object?>{'type': type, 'bind': 'state.when'}),
        );
        expect(badBind.hasErrors, isTrue, reason: type);
        expect(
          badBind.errors.any((issue) => issue.path.endsWith('.bind')),
          isTrue,
          reason: type,
        );

        final badOnChange = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': type,
            'bind': 'form.when',
            'onChange': <String, Object?>{'params': <String, Object?>{}},
          }),
        );
        expect(badOnChange.hasErrors, isTrue, reason: type);
        expect(
          badOnChange.errors.any((issue) => issue.path.contains('onChange')),
          isTrue,
          reason: type,
        );
      }
    });

    test('section collapsible/collapsedBind/actions 校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'collapsible': true,
          'collapsedBind': 'form.collapsed',
          'actions': <Object?>[
            <String, Object?>{
              'type': 'button',
              'label': '刷新',
              'onTap': <String, Object?>{'action': 'test.refresh'},
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final boundCollapsible = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'collapsible': <String, Object?>{'bind': 'state.open'},
        }),
      );
      expect(boundCollapsible.ok, isTrue, reason: boundCollapsible.issues.join('\n'));

      final badCollapsedBind = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'collapsedBind': 'state.collapsed',
        }),
      );
      expect(badCollapsedBind.hasErrors, isTrue);
      expect(
        badCollapsedBind.errors.any((issue) => issue.path.endsWith('.collapsedBind')),
        isTrue,
      );

      final containerAction = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'actions': <Object?>[
            <String, Object?>{'type': 'row'},
          ],
        }),
      );
      expect(containerAction.hasErrors, isTrue);
      expect(
        containerAction.errors.any((issue) => issue.path.contains('actions')),
        isTrue,
      );

      final missingType = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'actions': <Object?>[
            <String, Object?>{'label': '刷新'},
          ],
        }),
      );
      expect(missingType.hasErrors, isTrue);
      expect(
        missingType.errors.any(
          (issue) => issue.path.endsWith('actions[0].type'),
        ),
        isTrue,
      );

      final tooMany = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'section',
          'title': '高级',
          'actions': <Object?>[
            for (var i = 0; i < 5; i++)
              <String, Object?>{
                'type': 'button',
                'label': '按钮$i',
                'onTap': <String, Object?>{'action': 'test.refresh'},
              },
          ],
        }),
      );
      expect(tooMany.hasErrors, isTrue);
      expect(
        tooMany.errors.any((issue) => issue.path.endsWith('.actions')),
        isTrue,
      );
    });

    test('grid columns/gap 校验', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'grid',
          'columns': 2,
          'gap': 8,
          'children': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'x'},
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final boundColumns = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'grid',
          'columns': <String, Object?>{'bind': 'state.columns'},
        }),
      );
      expect(boundColumns.ok, isTrue, reason: boundColumns.issues.join('\n'));

      for (final badColumns in const <Object>[0, 13, 1.5]) {
        final bad = parsePluginUiDocument(
          _doc(<String, Object?>{'type': 'grid', 'columns': badColumns}),
        );
        expect(bad.hasErrors, isTrue, reason: '$badColumns');
        expect(
          bad.errors.any((issue) => issue.path.endsWith('.columns')),
          isTrue,
          reason: '$badColumns',
        );
      }

      final missing = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'grid'}),
      );
      expect(missing.hasErrors, isTrue);
      expect(
        missing.errors.any((issue) => issue.path.endsWith('.columns')),
        isTrue,
      );
    });
  });

  group('P1-9 容器样式 border / shadow / 交互背景', () {
    test('border 合法对象通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'border': <String, Object?>{
            'width': 1.5,
            'color': '#112233',
            'radius': 'md',
          },
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('border width 0 / 9 报错', () {
      for (final width in const <num>[0, 9]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'column',
            'border': <String, Object?>{'width': width},
          }),
        );
        expect(result.hasErrors, isTrue, reason: '$width');
        expect(
          result.errors.any((issue) => issue.path.endsWith('border.width')),
          isTrue,
          reason: '$width',
        );
      }
    });

    test('border color / radius 非法与未知键报错', () {
      final badColor = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'border': <String, Object?>{'color': 'red'},
        }),
      );
      expect(badColor.hasErrors, isTrue);
      expect(
        badColor.errors.any((issue) => issue.path.endsWith('border.color')),
        isTrue,
      );

      final badRadius = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'border': <String, Object?>{'radius': 'xl'},
        }),
      );
      expect(badRadius.hasErrors, isTrue);
      expect(
        badRadius.errors.any((issue) => issue.path.endsWith('border.radius')),
        isTrue,
      );

      final unknownKey = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'border': <String, Object?>{'style': 'solid'},
        }),
      );
      expect(unknownKey.hasErrors, isTrue);
      expect(
        unknownKey.errors.any((issue) => issue.path.endsWith('border.style')),
        isTrue,
      );

      final notObject = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'border': 'md'}),
      );
      expect(notObject.hasErrors, isTrue);
      expect(
        notObject.errors.any((issue) => issue.path.endsWith('border')),
        isTrue,
      );
    });

    test('shadow 合法与绑定通过，非法值报错', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'shadow': 'medium',
          'children': <Object?>[
            <String, Object?>{
              'type': 'row',
              'shadow': <String, Object?>{'bind': 'state.shadow'},
              'children': <Object?>[],
            },
          ],
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'shadow': 'huge'}),
      );
      expect(bad.hasErrors, isTrue);
      expect(
        bad.errors.any((issue) => issue.path.endsWith('shadow')),
        isTrue,
      );
    });

    test('hoverBackground / pressedBackground hex 与非法值', () {
      final ok = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'hoverBackground': '#11223344',
          'pressedBackground': 'aabbcc',
        }),
      );
      expect(ok.ok, isTrue, reason: ok.issues.join('\n'));

      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'column', 'hoverBackground': 'red'}),
      );
      expect(bad.hasErrors, isTrue);
      expect(
        bad.errors.any((issue) => issue.path.endsWith('hoverBackground')),
        isTrue,
      );
    });
  });

  group('P1-10 row shrink', () {
    test('shrink true / false / 绑定通过', () {
      for (final value in const <Object>[true, false]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'row',
            'shrink': value,
            'children': <Object?>[],
          }),
        );
        expect(result.ok, isTrue, reason: '$value: ${result.issues.join('\n')}');
      }
      final bound = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'row',
          'shrink': <String, Object?>{'bind': 'state.shrink'},
          'children': <Object?>[],
        }),
      );
      expect(bound.ok, isTrue, reason: bound.issues.join('\n'));
    });

    test('shrink 非 bool / 非绑定报错', () {
      final bad = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'row',
          'shrink': 'yes',
          'children': <Object?>[],
        }),
      );
      expect(bad.hasErrors, isTrue);
      expect(
        bad.errors.any((issue) => issue.path.endsWith('shrink')),
        isTrue,
      );
    });
  });

  group('P1-16 local 节点本地状态', () {
    test('textField bind local.q 通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'textField', 'bind': 'local.q'}),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('text 展示属性绑定 local.* 通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'local.title'},
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('tabs / section / dialog / list 写回绑定 local.* 通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'column',
          'children': <Object?>[
            <String, Object?>{
              'type': 'tabs',
              'bind': 'local.tab',
              'children': <Object?>[
                <String, Object?>{
                  'type': 'tab',
                  'label': '一',
                  'children': <Object?>[],
                },
              ],
            },
            <String, Object?>{
              'type': 'section',
              'title': '高级',
              'collapsible': true,
              'collapsedBind': 'local.open',
            },
            <String, Object?>{
              'type': 'dialog',
              'bind': 'local.open',
              'title': '编辑',
            },
            <String, Object?>{
              'type': 'list',
              'items': <String, Object?>{'bind': 'state.rows'},
              'searchBind': 'local.q',
              'item': <String, Object?>{'type': 'text', 'text': 'x'},
            },
          ],
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('非法根 state 写 input 仍报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{'type': 'textField', 'bind': 'state.name'}),
      );
      expect(result.hasErrors, isTrue);
      expect(result.errors.single.path, 'ui.root.bind');
    });
  });

  group('P0-13 扩展格式化器', () {
    test('新增格式化器全部通过', () {
      for (final format in const <String>[
        'number',
        'currency',
        'relativeTime',
        'date',
        'truncate',
      ]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': <String, Object?>{'bind': 'state.value', 'format': format},
          }),
        );
        expect(result.ok, isTrue, reason: '$format: ${result.issues.join('\n')}');
      }
    });

    test('未知格式化器仍报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'text',
          'text': <String, Object?>{'bind': 'state.value', 'format': 'eval'},
        }),
      );
      expect(result.hasErrors, isTrue);
      expect(
        result.errors.any((issue) => issue.path.endsWith('format')),
        isTrue,
      );
    });
  });

  group('P1-18 动作 then 链', () {
    test('then 数组合法解析到 ActionRef.then', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{
            'action': 'motto.load',
            'then': <Object?>[
              <String, Object?>{'action': 'motto.save'},
              <String, Object?>{
                'action': 'motto.load',
                'params': <String, Object?>{'page': 2},
              },
            ],
          },
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final action = result.value!.onLoad!;
      expect(action.then.length, 2);
      expect(action.then[0].action, 'motto.save');
      expect(action.then[1].params['page'], 2);
      final json = action.toJson();
      expect(json['then'], isA<List<Object?>>());
      expect((json['then']! as List<Object?>).length, 2);
    });

    test('then 空数组报错', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{
            'action': 'motto.load',
            'then': <Object?>[],
          },
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('then'));
    });

    test('then 元素非对象报错', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{
            'action': 'motto.load',
            'then': <Object?>['motto.save'],
          },
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('then'));
    });

    test('then 超过 8 项报错', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{
            'action': 'motto.load',
            'then': <Object?>[
              for (var i = 0; i < 9; i++)
                <String, Object?>{'action': 'motto.save'},
            ],
          },
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('最多只能有 8 个动作'));
    });

    test('嵌套 then 报错', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{
            'action': 'motto.load',
            'then': <Object?>[
              <String, Object?>{
                'action': 'motto.save',
                'then': <Object?>[
                  <String, Object?>{'action': 'motto.load'},
                ],
              },
            ],
          },
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('嵌套 then'));
    });

    test('旧动作仍通过且 toJson 不输出 then', () {
      final result = parsePluginUiDocument(
        _doc(
          <String, Object?>{'type': 'text', 'text': 'x'},
          onLoad: <String, Object?>{'action': 'motto.load'},
        ),
        allowedActions: mottoActions,
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
      final action = result.value!.onLoad!;
      expect(action.then, isEmpty);
      expect(action.toJson().containsKey('then'), isFalse);
    });
  });

  group('P1-4 chips 与 numberField stepper', () {
    test('chips 合法通过', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'chips',
          'bind': 'form.tags',
          'label': '标签',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
            <String, Object?>{'value': 'b', 'label': 'B'},
          ],
          'onChange': <String, Object?>{'action': 'test.page'},
        }),
      );
      expect(result.ok, isTrue, reason: result.issues.join('\n'));
    });

    test('chips bind 非可写根报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'chips',
          'bind': 'state.tags',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
          ],
        }),
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('bind'));
    });

    test('chips options 非数组或绑定报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'chips',
          'bind': 'form.tags',
          'options': 'yes',
        }),
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('options'));
    });

    test('chips onChange 非法报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'chips',
          'bind': 'form.tags',
          'options': <Object?>[
            <String, Object?>{'value': 'a', 'label': 'A'},
          ],
          'onChange': 'nope',
        }),
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('onChange'));
    });

    test('numberField stepper true 与绑定通过', () {
      for (final stepper in <Object?>[
        true,
        <String, Object?>{'bind': 'state.stepper'},
      ]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'numberField',
            'bind': 'form.count',
            'stepper': stepper,
          }),
        );
        expect(result.ok, isTrue, reason: result.issues.join('\n'));
      }
    });

    test('numberField stepper 非法值报错', () {
      final result = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'numberField',
          'bind': 'form.count',
          'stepper': 'yes',
        }),
      );
      expect(result.ok, isFalse);
      expect(result.issues.join('\n'), contains('stepper'));
    });
  });

  group('P1-6 text 行高字距', () {
    test('lineHeight 1.5 与绑定通过', () {
      for (final value in <Object?>[
        1.5,
        <String, Object?>{'bind': 'state.lineHeight'},
      ]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': 'x',
            'lineHeight': value,
          }),
        );
        expect(result.ok, isTrue, reason: result.issues.join('\n'));
      }
    });

    test('lineHeight 越界报错', () {
      for (final value in <Object?>[0.2, 5]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': 'x',
            'lineHeight': value,
          }),
        );
        expect(result.ok, isFalse);
        expect(result.issues.join('\n'), contains('lineHeight'));
      }
    });

    test('letterSpacing -1 与绑定通过', () {
      for (final value in <Object?>[
        -1,
        <String, Object?>{'bind': 'state.spacing'},
      ]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': 'x',
            'letterSpacing': value,
          }),
        );
        expect(result.ok, isTrue, reason: result.issues.join('\n'));
      }
    });

    test('letterSpacing 越界报错', () {
      for (final value in <Object?>[-6, 25]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'text',
            'text': 'x',
            'letterSpacing': value,
          }),
        );
        expect(result.ok, isFalse);
        expect(result.issues.join('\n'), contains('letterSpacing'));
      }
    });
  });

  group('P1-7 image width 档位', () {
    test('sm 与 120 通过', () {
      for (final width in <Object?>['sm', 120]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'image',
            'src': 'icon.png',
            'width': width,
          }),
        );
        expect(result.ok, isTrue, reason: result.issues.join('\n'));
      }
    });

    test('huge 与 5000 报错', () {
      for (final width in <Object?>['huge', 5000]) {
        final result = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'image',
            'src': 'icon.png',
            'width': width,
          }),
        );
        expect(result.ok, isFalse);
        expect(result.issues.join('\n'), contains('width'));
      }
    });
  });

  group('P1-13 progress / keyValue 动画', () {
    test('animate true 与绑定通过', () {
      for (final animate in <Object?>[
        true,
        <String, Object?>{'bind': 'state.animate'},
      ]) {
        final progress = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'progress',
            'value': 0.5,
            'animate': animate,
          }),
        );
        expect(progress.ok, isTrue, reason: progress.issues.join('\n'));
        final keyValue = parsePluginUiDocument(
          _doc(<String, Object?>{
            'type': 'keyValue',
            'items': <Object?>[
              <String, Object?>{'label': 'a', 'value': 'b'},
            ],
            'animate': animate,
          }),
        );
        expect(keyValue.ok, isTrue, reason: keyValue.issues.join('\n'));
      }
    });

    test('animate 非法值报错', () {
      final progress = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'progress',
          'value': 0.5,
          'animate': 'yes',
        }),
      );
      expect(progress.ok, isFalse);
      expect(progress.issues.join('\n'), contains('animate'));
      final keyValue = parsePluginUiDocument(
        _doc(<String, Object?>{
          'type': 'keyValue',
          'items': <Object?>[
            <String, Object?>{'label': 'a', 'value': 'b'},
          ],
          'animate': 1,
        }),
      );
      expect(keyValue.ok, isFalse);
      expect(keyValue.issues.join('\n'), contains('animate'));
    });
  });
}
