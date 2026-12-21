/// 测试用的插件声明 fixture：与 doc/plugin-ui-spec.md 的 motto 示例保持一致。
Map<String, Object?> mottoManifest() => <String, Object?>{
  'schemaVersion': 1,
  'apiVersion': 1,
  'id': 'com.dobuilder.motto',
  'name': '座右铭',
  'version': '1.0.0',
  'description': '在首页卡片轮播多条座右铭。',
  'icon': 'icon.png',
  'minAppVersion': '1.2.0',
  'compatibility': <String, Object?>{
    'roles': <Object?>['primary'],
    'platforms': <Object?>[],
  },
  'ui': 'ui.json',
  'uses': <Object?>['motto.load', 'motto.save', 'ui.close'],
  'dashboard': <String, Object?>{'contributionId': 'motto'},
};

Map<String, Object?> mottoUi() => <String, Object?>{
  'schemaVersion': 1,
  'title': '座右铭',
  'onLoad': <String, Object?>{'action': 'motto.load'},
  'root': <String, Object?>{
    'type': 'column',
    'gap': 'lg',
    'children': <Object?>[
      <String, Object?>{
        'type': 'text',
        'text': '可以写下多条座右铭，卡片会按设定的间隔自动滚动切换。',
        'tone': 'secondary',
        'size': 'body',
      },
      <String, Object?>{
        'type': 'section',
        'title': '内容',
        'children': <Object?>[
          <String, Object?>{
            'type': 'repeater',
            'bind': 'form.mottos',
            'minItems': 1,
            'maxItems': 10,
            'itemMaxLength': 120,
            'addLabel': '添加一条',
            'removeLabel': '删除这条',
            'item': <String, Object?>{
              'type': 'textField',
              'bind': 'item',
              'maxLength': 120,
              'multiline': true,
            },
          },
        ],
      },
      <String, Object?>{
        'type': 'row',
        'gap': 'md',
        'children': <Object?>[
          <String, Object?>{
            'type': 'numberField',
            'bind': 'form.intervalSeconds',
            'label': '滚动间隔',
            'min': 1,
            'max': 3600,
            'suffix': '秒',
          },
          <String, Object?>{
            'type': 'select',
            'bind': 'form.fontFamily',
            'label': '字体',
            'options': <Object?>[
              <String, Object?>{'value': '', 'label': '跟随应用默认'},
              <String, Object?>{'value': 'SimSun', 'label': '宋体'},
            ],
          },
          <String, Object?>{
            'type': 'select',
            'bind': 'form.fontSize',
            'label': '字号',
            'options': <Object?>[
              <String, Object?>{'value': 12, 'label': '12 px'},
              <String, Object?>{'value': 14, 'label': '14 px'},
            ],
          },
        ],
      },
      <String, Object?>{
        'type': 'section',
        'title': '预览',
        'children': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{
              'bind': 'form.mottos',
              'format': 'firstNonEmpty',
            },
            'fontFamily': <String, Object?>{'bind': 'form.fontFamily'},
            'fontSize': <String, Object?>{'bind': 'form.fontSize'},
            'align': 'center',
            'maxLines': 2,
          },
        ],
      },
      <String, Object?>{
        'type': 'row',
        'justify': 'end',
        'gap': 'sm',
        'children': <Object?>[
          <String, Object?>{
            'type': 'button',
            'label': '取消',
            'variant': 'text',
            'onTap': <String, Object?>{'action': 'ui.close'},
          },
          <String, Object?>{
            'type': 'button',
            'label': '保存',
            'variant': 'primary',
            'onTap': <String, Object?>{
              'action': 'motto.save',
              'params': <String, Object?>{
                'mottos': '{{form.mottos}}',
                'intervalSeconds': '{{form.intervalSeconds}}',
                'fontFamily': '{{form.fontFamily}}',
                'fontSize': '{{form.fontSize}}',
              },
            },
          },
        ],
      },
    ],
  },
};

const Set<String> mottoActions = <String>{
  'motto.load',
  'motto.save',
  'ui.close',
};
