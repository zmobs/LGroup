/// 插件 SDK 静态资产生成（纯 Dart，不做 IO）。
///
/// 生成内容与宿主解析器共用同一份常量：
///
/// - `manifest.schema.json`：manifest 结构、枚举与路径规则；
/// - `ui.schema.json`：`ui.json` 组件白名单与字段类型；
/// - `plugin.d.ts`：`plugin` 全局、动作返回结构与 Host API 参数类型；
/// - `host-actions.json` / `host-actions.md`：Host API 目录。
///
/// IO 由 `pluginctl sdk` 或仓库根目录的 `tool/generate_plugin_sdk.dart` 负责。
library;

import 'dart:convert';

import 'host_api.dart';
import 'manifest.dart';
import 'plugin_access.dart';
import 'ui_schema.dart';

const int kPluginSdkSchemaVersion = 1;

const String _jsonSchemaDialect =
    'https://json-schema.org/draft/2020-12/schema';

Map<String, Object?> _objectSchema({
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
  bool additionalProperties = false,
  String? description,
}) {
  return <String, Object?>{
    'type': 'object',
    if (description != null) 'description': description,
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
    'additionalProperties': additionalProperties,
  };
}

Map<String, Object?> _stringSchema({
  String? pattern,
  int? minLength,
  int? maxLength,
  List<String>? values,
  String? description,
}) {
  return <String, Object?>{
    'type': 'string',
    if (values != null) 'enum': values,
    if (pattern != null) 'pattern': pattern,
    if (minLength != null) 'minLength': minLength,
    if (maxLength != null) 'maxLength': maxLength,
    if (description != null) 'description': description,
  };
}

Map<String, Object?> _arraySchema(
  Map<String, Object?> items, {
  int? maxItems,
  String? description,
}) {
  return <String, Object?>{
    'type': 'array',
    'items': items,
    if (maxItems != null) 'maxItems': maxItems,
    if (description != null) 'description': description,
  };
}

/// `manifest.json` 的 JSON Schema。
Map<String, Object?> buildManifestSchema() {
  return <String, Object?>{
    r'$schema': _jsonSchemaDialect,
    r'$id': 'https://dobuilder.local/schema/manifest.schema.json',
    'title': 'LGroup plugin manifest',
    'description': 'LGroup 插件 manifest（schemaVersion / apiVersion = 1）。',
    'type': 'object',
    'required': <String>[
      'schemaVersion',
      'apiVersion',
      'id',
      'name',
      'version',
      'uses',
    ],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'schemaVersion': <String, Object?>{
        'type': 'integer',
        'const': 1,
        'description': 'manifest 结构版本，目前只接受 1',
      },
      'apiVersion': <String, Object?>{
        'type': 'integer',
        'minimum': PluginManifest.minSupportedApiVersion,
        'maximum': PluginManifest.supportedApiVersion,
        'description': 'Host API 兼容版本',
      },
      'hostApiVersion': <String, Object?>{
        'type': 'integer',
        'description': '市场索引字段；插件包里可省略',
      },
      'uiSchemaVersion': <String, Object?>{
        'type': 'integer',
        'description': '市场索引字段；插件包里可省略',
      },
      'id': _stringSchema(
        pattern: r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9_-]*)+$',
        minLength: 3,
        maxLength: 64,
        description: '小写反向域名，如 com.example.demo',
      ),
      'name': _stringSchema(minLength: 1, maxLength: 40),
      'version': _stringSchema(
        pattern: r'^\d+\.\d+\.\d+$',
        description: 'major.minor.patch',
      ),
      'description': _stringSchema(maxLength: 200),
      'changelog': _stringSchema(
        maxLength: 4000,
        description: '当前版本的更新日志；纯文本，可按行分条，展示在插件市场与更新确认框',
      ),
      'icon': _stringSchema(
        pattern: r'^(?!.*\.\.)[^\\:]+\.png$',
        maxLength: 160,
        description: '包内 .png 相对路径',
      ),
      'minAppVersion': _stringSchema(pattern: r'^\d+\.\d+\.\d+$'),
      'kind': _stringSchema(
        values: <String>['ui', 'capability'],
        description: '插件类型：ui 有界面，capability 无界面只提供动作（可用 runtime+actions 实现动作或 provides 提供能力）；缺省 ui',
      ),
      'render': _stringSchema(
        values: <String>['declarative', 'script'],
        description: 'kind=ui 时的渲染后端；缺省 declarative',
      ),
      'uiKind': _stringSchema(
        values: <String>['declarative', 'script'],
        description: '已废弃：等价于 render，过渡期与 kind/render 同时写出',
      ),
      'compatibility': _objectSchema(
        description:
            '插件只在桌面主终端承载；空集合表示在宿主允许的平台上不额外限制。'
            'satellite 与非桌面平台仅兼容读取旧清单，新发布不得声明。',
        properties: <String, Object?>{
          'roles': _arraySchema(
            _stringSchema(
              values: <String>['primary'],
              description: '仅 primary 有效；satellite 已废弃',
            ),
          ),
          'platforms': _arraySchema(
            _stringSchema(
              values: <String>['windows', 'macos', 'linux'],
              description: '桌面主终端平台',
            ),
          ),
        },
      ),
      'ui': _stringSchema(
        pattern: r'^(?!.*\.\.)[^\\:]+\.json$',
        maxLength: 160,
        description: '声明式界面的包内 ui.json；kind=capability 或 render=script 时不能声明',
      ),
      'cleanup': _stringSchema(
        pattern: r'^(?!.*\.\.)[^\\:]+\.json$',
        maxLength: 160,
      ),
      'runtime': <String, Object?>{
        'oneOf': <Object?>[
          _stringSchema(pattern: r'^(?!.*\.\.)[^\\:]+\.js$'),
          _objectSchema(
            properties: <String, Object?>{
              'entry': _stringSchema(
                pattern: r'^(?!.*\.\.)[^\\:]+\.js$',
                maxLength: 160,
              ),
            },
            required: <String>['entry'],
          ),
        ],
      },
      'actions': _arraySchema(
        _stringSchema(
          pattern: r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$',
          maxLength: 64,
        ),
        description: 'main.js 实现的动作名；ui. 前缀保留给宿主',
      ),
      'uses': _arraySchema(
        _stringSchema(
          pattern: r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$',
          maxLength: 64,
        ),
        description: '宿主动作白名单；必须全部已注册',
      ),
      'provides': _arraySchema(
        _stringSchema(
          values: kPluginProvidedActions.toList()..sort(),
          maxLength: 64,
        ),
        description: '本插件作为能力提供者实现的宿主动作；同名动作必须在 actions 里实现，不能同时出现在 uses',
      ),
      'requiresComponents': _arraySchema(
        _stringSchema(pattern: r'^[a-z][a-z0-9_-]*$', maxLength: 64),
        description: '插件运行前依赖的可选系统组件 id（如 cef）；缺少组件或当前平台无制品时插件不可用，宿主会提示先安装组件',
      ),
      'requires': _objectSchema(
        description: '宿主能力协商声明；要求宿主具备声明中的 DSL / 运行时特性',
        properties: <String, Object?>{
          'hostFeatures': _arraySchema(
            _stringSchema(
              pattern: r'^[a-z][A-Za-z0-9._-]*$',
              maxLength: 64,
              values: kSupportedHostFeatures.toList()..sort(),
            ),
            maxItems: 32,
            description: '宿主必须具备的特性 id；宿主不支持时拒绝加载并提示升级宿主或移除声明',
          ),
          'capabilities': _arraySchema(
            _stringSchema(
              pattern: r'^[a-z][A-Za-z0-9._-]*$',
              maxLength: 128,
            ),
            maxItems: 16,
            description: '插件正常运行所需的能力 id（如 calendar.workday）；缺少可用提供者时插件不可用',
          ),
        },
      ),
      'permissions': _arraySchema(
        _stringSchema(values: kPluginPermissions.toList()..sort()),
      ),
      'networkHosts': _arraySchema(
        _stringSchema(
          pattern: r'^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$',
        ),
        description: 'network 权限可访问的主机白名单，支持 *.example.com',
      ),
      'dashboard': _objectSchema(
        properties: <String, Object?>{
          'contributionId': _stringSchema(maxLength: 64),
          'panels': _arraySchema(_dashboardPanelSchema(), maxItems: 12),
        },
      ),
      'fileOpeners': _arraySchema(_fileOpenerSchema(), maxItems: 12),
      'native': _objectSchema(
        required: <String>['kind', 'abiVersion', 'artifacts'],
        properties: <String, Object?>{
          'kind': _stringSchema(
            values: <String>['sidecar'],
            description: 'v1 只支持进程外 sidecar',
          ),
          'abiVersion': <String, Object?>{'type': 'integer', 'const': 1},
          'artifacts': _arraySchema(
            _objectSchema(
              required: <String>['platform', 'arch', 'entry'],
              properties: <String, Object?>{
                'platform': _stringSchema(
                  values: <String>['windows', 'macos', 'linux'],
                ),
                'arch': _stringSchema(values: <String>['x64', 'arm64']),
                'entry': _stringSchema(
                  pattern: r'^(?!.*\.\.)[^\\:]+$',
                  maxLength: 160,
                ),
                'sha256': _stringSchema(pattern: r'^[0-9a-f]{64}$'),
              },
            ),
            maxItems: 4,
          ),
          'capabilities': _arraySchema(
            _stringSchema(values: kPluginPermissions.toList()..sort()),
          ),
        },
      ),
    },
  };
}

Map<String, Object?> _fileOpenerSchema() {
  return _objectSchema(
    required: <String>['id', 'label', 'extensions', 'action'],
    properties: <String, Object?>{
      'id': _stringSchema(pattern: r'^[a-z][a-z0-9_.]{0,63}$', maxLength: 64),
      'label': _stringSchema(maxLength: 40),
      'extensions': _arraySchema(
        _stringSchema(
          pattern: r'^[a-z0-9][a-z0-9+_-]{0,15}$',
          description: '小写、不带点的文件后缀',
        ),
        maxItems: 64,
      ),
      'action': _stringSchema(maxLength: 64),
    },
  );
}

Map<String, Object?> _dashboardPanelSchema() {
  return _objectSchema(
    required: <String>['id', 'title'],
    properties: <String, Object?>{
      'id': _stringSchema(pattern: r'^[a-z][a-z0-9_.]{0,63}$'),
      'title': _stringSchema(maxLength: 40),
      'description': _stringSchema(maxLength: 200),
      'icon': _stringSchema(maxLength: 32),
      'group': _stringSchema(maxLength: 40),
      'priority': <String, Object?>{
        'type': 'integer',
        'minimum': 0,
        'maximum': 1000,
      },
      'display': _stringSchema(
        values: <String>['number', 'progress', 'status', 'text', 'dsl'],
      ),
      'card': _stringSchema(pattern: r'^(?!.*\.\.)[^\\:]+\.json$'),
      'settings': _stringSchema(pattern: r'^(?!.*\.\.)[^\\:]+\.json$'),
      'metrics': _arraySchema(_stringSchema()),
      'dataSource': _stringSchema(
        pattern: r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$',
      ),
      'tick': _objectSchema(
        required: <String>['action'],
        properties: <String, Object?>{
          'action': _stringSchema(maxLength: 64),
          'intervalSeconds': <String, Object?>{
            'type': 'integer',
            'minimum': 5,
            'maximum': 86400,
          },
        },
      ),
    },
  );
}

/// `ui.json` 的 JSON Schema。
Map<String, Object?> buildUiSchema() {
  final node = <String, Object?>{r'$ref': r'#/$defs/node'};
  return <String, Object?>{
    r'$schema': _jsonSchemaDialect,
    r'$id': 'https://dobuilder.local/schema/ui.schema.json',
    'title': 'LGroup plugin ui.json',
    'type': 'object',
    'required': <String>['schemaVersion', 'root'],
    'additionalProperties': false,
    'properties': <String, Object?>{
      'schemaVersion': <String, Object?>{'type': 'integer', 'const': 1},
      'title': _stringSchema(maxLength: 40),
      'onLoad': <String, Object?>{r'$ref': r'#/$defs/action'},
      'subscriptions': _arraySchema(
        _objectSchema(
          required: <String>['id', 'source'],
          properties: <String, Object?>{
            'id': _stringSchema(pattern: r'^[a-z][a-z0-9_.]{0,63}$'),
            'source': _stringSchema(maxLength: 64),
            'channel': _stringSchema(maxLength: 64),
            'onEvent': <String, Object?>{r'$ref': r'#/$defs/action'},
          },
        ),
      ),
      'root': node,
    },
    r'$defs': <String, Object?>{
      'node': _buildNodeSchema(),
      'action': _objectSchema(
        required: <String>['action'],
        additionalProperties: true,
        properties: <String, Object?>{
          'action': _stringSchema(maxLength: 64),
          'params': <String, Object?>{
            'type': 'object',
            'additionalProperties': true,
          },
        },
      ),
      'condition': <String, Object?>{
        'oneOf': <Object?>[
          _objectSchema(
            required: <String>['path'],
            additionalProperties: false,
            properties: <String, Object?>{
              'path': _stringSchema(
                maxLength: 200,
                description:
                    '绑定路径（state.* / form.* / env.* 等）。env 可用字段：'
                    '${kPluginUiEnvFields.join(' / ')}；'
                    '页面主用 env.viewportClass，卡片主用 env.sizeClass，'
                    'env.pane 为主屏 main / 副屏 side / 单屏 single，'
                    'env.layoutClass 仅兼容保留',
              ),
              'equals': <String, Object?>{'description': '等于'},
              'notEquals': <String, Object?>{'description': '不等于'},
              'in': _arraySchema(<String, Object?>{'description': '枚举值'}),
              'exists': _boolSchema(),
              'empty': _boolSchema(),
              'gt': <String, Object?>{'type': 'number'},
              'gte': <String, Object?>{'type': 'number'},
              'lt': <String, Object?>{'type': 'number'},
              'lte': <String, Object?>{'type': 'number'},
              'contains': <String, Object?>{'description': '子串或数组包含'},
            },
          ),
          _objectSchema(
            required: <String>['all'],
            additionalProperties: false,
            properties: <String, Object?>{
              'all': _arraySchema(<String, Object?>{
                r'$ref': r'#/$defs/condition',
              }),
            },
          ),
          _objectSchema(
            required: <String>['any'],
            additionalProperties: false,
            properties: <String, Object?>{
              'any': _arraySchema(<String, Object?>{
                r'$ref': r'#/$defs/condition',
              }),
            },
          ),
          _objectSchema(
            required: <String>['not'],
            additionalProperties: false,
            properties: <String, Object?>{
              'not': <String, Object?>{r'$ref': r'#/$defs/condition'},
            },
          ),
        ],
      },
      'transition': <String, Object?>{
        'oneOf': <Object?>[
          _stringSchema(values: kTransitionTokens.toList()..sort()),
          _objectSchema(
            additionalProperties: false,
            properties: <String, Object?>{
              'type': _stringSchema(values: kTransitionTokens.toList()..sort()),
              'durationMs': <String, Object?>{
                'type': 'integer',
                'minimum': 80,
                'maximum': 600,
              },
              'curve': _stringSchema(
                values: kTransitionCurves.toList()..sort(),
              ),
              'offset': <String, Object?>{
                'type': 'number',
                'minimum': 0,
                'maximum': 0.5,
              },
              'direction': _stringSchema(
                values: <String>['up', 'down', 'left', 'right'],
              ),
            },
          ),
        ],
      },
      'confirm': _objectSchema(
        required: <String>['title', 'message'],
        additionalProperties: false,
        properties: <String, Object?>{
          'title': _stringSchema(maxLength: 60),
          'message': _stringSchema(maxLength: 300),
          'actionLabel': _stringSchema(maxLength: 20),
        },
      ),
    },
  };
}

Map<String, Object?> _boolSchema() => <String, Object?>{'type': 'boolean'};

Map<String, Object?> _buildNodeSchema() {
  final variants = <Object?>[];
  final entries = kPluginComponents.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  for (final entry in entries) {
    final type = entry.key;
    final spec = entry.value;
    final properties = <String, Object?>{
      'type': <String, Object?>{'const': type},
      'id': _stringSchema(maxLength: 64),
      'key': _stringSchema(maxLength: 64),
      'flex': <String, Object?>{'type': 'integer', 'minimum': 1, 'maximum': 24},
      'width': <String, Object?>{
        'type': 'number',
        'minimum': 0,
        'maximum': 4096,
      },
      'height': <String, Object?>{
        'type': 'number',
        'minimum': 0,
        'maximum': 4096,
      },
      'padding': <String, Object?>{
        'anyOf': <Object?>[
          _stringSchema(values: kGapTokens.toList()..sort()),
          <String, Object?>{'type': 'number', 'minimum': 0, 'maximum': 96},
        ],
      },
      'visibleIf': <String, Object?>{r'$ref': r'#/$defs/condition'},
      'disabledIf': <String, Object?>{r'$ref': r'#/$defs/condition'},
      'onTap': <String, Object?>{r'$ref': r'#/$defs/action'},
      'onLongPress': <String, Object?>{r'$ref': r'#/$defs/action'},
      'transition': <String, Object?>{r'$ref': r'#/$defs/transition'},
      'testKey': _stringSchema(maxLength: 64),
      if (spec.children)
        'children': _arraySchema(<String, Object?>{r'$ref': r'#/$defs/node'}),
    };
    final propNames = spec.props.toList()..sort();
    for (final prop in propNames) {
      properties[prop] = _uiPropSchema(prop, type);
    }
    variants.add(
      _objectSchema(
        required: <String>['type', ...spec.requiredProps],
        additionalProperties: true,
        properties: properties,
      ),
    );
  }
  return <String, Object?>{'oneOf': variants};
}

Map<String, Object?> _uiPropSchema(String prop, String type) {
  switch (prop) {
    case 'multiline':
    case 'enabled':
    case 'required':
    case 'secret':
    case 'wrap':
      return _boolSchema();
    case 'maxLength':
    case 'minLines':
    case 'maxLines':
    case 'minItems':
    case 'maxItems':
    case 'itemMaxLength':
    case 'pageSize':
      return <String, Object?>{'type': 'integer'};
    case 'min':
    case 'max':
    case 'step':
      return <String, Object?>{'type': 'number'};
    case 'items':
      // keyValue 是结构化数组；list 允许 `{ bind: 'state.items' }`，
      // 运行时只接受绑定对象，不能写成数组字面量。
      if (type == 'list') {
        return <String, Object?>{
          'type': 'object',
          'description': 'state/form/env 绑定（元素为结构化对象）',
        };
      }
      return _arraySchema(<String, Object?>{'description': '结构化数组'});
    case 'columns':
      // dataGrid 是列定义数组；keyGrid 是"最多几列"的整数格宽。
      if (type == 'keyGrid') {
        return <String, Object?>{
          'type': 'integer',
          'minimum': 1,
          'maximum': 200,
        };
      }
      return _arraySchema(<String, Object?>{'description': '列定义数组'});
    case 'columnsBind':
      return <String, Object?>{
        'type': 'object',
        'description': 'state/env 绑定（列定义数组）',
      };
    case 'loadingBind':
      return <String, Object?>{
        'type': 'object',
        'description': 'state/form/ui/env 布尔绑定（为真时列表显示骨架屏）',
      };
    case 'rows':
      // dataGrid 行数据只接受绑定；keyGrid 的 rows 是行数。
      if (type == 'dataGrid') {
        return <String, Object?>{
          'type': 'object',
          'description': 'state/form/env 绑定（行为数组）',
        };
      }
      if (type == 'keyGrid') {
        return <String, Object?>{'type': 'number', 'minimum': 0, 'maximum': 40};
      }
      return _arraySchema(<String, Object?>{'description': '结构化数组'});
    case 'fields':
      return <String, Object?>{
        'type': 'object',
        'description': 'state/form/env 绑定（字段定义数组）',
      };
    case 'rowActions':
      return _arraySchema(<String, Object?>{'description': '结构化数组'});
    case 'options':
      return <String, Object?>{
        'anyOf': <Object?>[
          _arraySchema(<String, Object?>{'description': '结构化数组'}),
          <String, Object?>{
            'type': 'object',
            'description': 'state/form 绑定（元素为 {value,label}）',
          },
        ],
      };
    case 'onTap':
    case 'onChange':
    case 'source':
      return <String, Object?>{r'$ref': r'#/$defs/action'};
    case 'confirm':
      return <String, Object?>{r'$ref': r'#/$defs/confirm'};
    case 'visibleIf':
    case 'disabledIf':
      return <String, Object?>{r'$ref': r'#/$defs/condition'};
    case 'gap':
      return _stringSchema(values: kGapTokens.toList()..sort());
    case 'align':
      return _stringSchema(values: kAlignTokens.toList()..sort());
    case 'justify':
      return _stringSchema(values: kJustifyTokens.toList()..sort());
    case 'tone':
      return _stringSchema(values: kToneTokens.toList()..sort());
    case 'size':
      // `size` 在不同组件上不是同一套 token：文本描述字号、按钮描述控件
      // 尺寸、spacer 描述留白档位。
      return _stringSchema(
        values: switch (type) {
          'button' => kButtonSizeTokens.toList()..sort(),
          'spacer' => kSpacerSizes.toList()..sort(),
          _ => kSizeTokens.toList()..sort(),
        },
      );
    case 'weight':
      return _stringSchema(values: kWeightTokens.toList()..sort());
    case 'variant':
      return _stringSchema(values: kVariantTokens.toList()..sort());
    case 'icon':
      // status 用状态图标；button 只接受动作图标。
      return _stringSchema(
        values: (type == 'status' ? kStatusIcons : kActionIcons).toList()
          ..sort(),
      );
    case 'fit':
      return _stringSchema(values: kImageFits.toList()..sort());
    case 'value':
      // progress.value：0~1 的数字，或 state/form/ui 绑定。
      return <String, Object?>{
        'anyOf': <Object?>[
          <String, Object?>{'type': 'number', 'minimum': 0, 'maximum': 1},
          <String, Object?>{
            'type': 'object',
            'description': 'state/form/ui 绑定',
          },
        ],
      };
    case 'thickness':
      return <String, Object?>{
        'anyOf': <Object?>[
          <String, Object?>{'type': 'number', 'minimum': 1, 'maximum': 24},
          <String, Object?>{
            'type': 'object',
            'description': 'state/form/env 绑定',
          },
        ],
      };
    case 'fontFamily':
    case 'fontSize':
      // 运行时只接受绑定对象，字面量要么走 token，要么由宿主解析。
      return <String, Object?>{
        'type': 'object',
        'description': 'state/form/env 绑定',
      };
    case 'height':
      // image 的 height 是留白档位 token；其余节点的 height 是通用 dp。
      if (type == 'image') {
        return <String, Object?>{
          'anyOf': <Object?>[
            _stringSchema(values: kSpacerSizes.toList()..sort()),
            <String, Object?>{
              'type': 'object',
              'description': 'state/form/env 绑定',
            },
          ],
        };
      }
      return <String, Object?>{'type': 'number', 'minimum': 0, 'maximum': 4096};
    case 'src':
    case 'bind':
    case 'text':
    case 'label':
    case 'busyLabel':
    case 'emptyText':
    case 'placeholder':
    case 'title':
    case 'description':
    case 'closeLabel':
    case 'addLabel':
    case 'removeLabel':
    case 'suffix':
    case 'color':
    case 'background':
      return <String, Object?>{'description': '字符串或绑定对象'};
    default:
      return <String, Object?>{};
  }
}

/// Host API 目录的机器可读 JSON。
Map<String, Object?> buildHostApiCatalog() {
  return <String, Object?>{
    'schemaVersion': kPluginSdkSchemaVersion,
    'apiVersion': PluginManifest.supportedApiVersion,
    'actions': <Object?>[for (final spec in kPluginHostActions) spec.toJson()],
  };
}

/// Host API 目录的 Markdown 文档。
///
/// [filter] 非空时只保留分组名或动作 id 包含该子串的动作。
String buildHostApiMarkdown({String? filter}) {
  final query = filter?.trim().toLowerCase() ?? '';
  final actions = <PluginHostActionSpec>[
    for (final spec in kPluginHostActions)
      if (query.isEmpty ||
          spec.id.toLowerCase().contains(query) ||
          spec.group.toLowerCase() == query)
        spec,
  ];
  final buffer = StringBuffer()
    ..writeln('# LGroup 插件 Host API')
    ..writeln()
    ..writeln(
      '> 由 `packages/plugin_core` 的 `kPluginHostActions` 生成，请勿手改。'
      ' 重新生成：`dart run tool/generate_plugin_sdk.dart`。',
    )
    ..writeln();
  if (actions.isEmpty) {
    buffer
      ..writeln('没有匹配的 Host API。')
      ..writeln();
    return buffer.toString();
  }
  String? currentGroup;
  for (final spec in actions) {
    if (spec.group != currentGroup) {
      if (currentGroup != null) {
        buffer.writeln();
      }
      currentGroup = spec.group;
      buffer
        ..writeln('## $currentGroup')
        ..writeln()
        ..writeln('| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |')
        ..writeln('| --- | --- | --- | --- | --- | --- |');
    }
    final restrictions = <String>[
      if (spec.access.publishers.isNotEmpty)
        '仅发布者 ${(spec.access.publishers.toList()..sort()).join('、')}',
      if (spec.access.pluginIds.isNotEmpty)
        '仅 ${(spec.access.pluginIds.toList()..sort()).join('、')}',
      if (spec.access.minTrust != PluginTrust.local)
        '需 ${spec.access.minTrust.name} 及以上安装来源',
      if (spec.access.requiresConfirmation) '需二次确认',
      if (spec.timeoutSeconds != null) '超时 ${spec.timeoutSeconds}s',
    ];
    final permissions = spec.permissions.toList()..sort();
    final rawProperties = spec.params['properties'];
    final params = rawProperties is Map && rawProperties.isNotEmpty
        ? rawProperties.keys.map((key) => '`$key`').join('<br>')
        : '—';
    final returns = spec.returns.isEmpty
        ? '—'
        : spec.returns.entries
              .map((entry) => '`${entry.key}`：${_md(entry.value)}')
              .join('<br>');
    buffer.writeln(
      '| `${spec.id}` | ${_md(spec.summary)} | $params | $returns | '
      '${permissions.isEmpty ? '—' : permissions.join('、')} | '
      '${restrictions.isEmpty ? '—' : restrictions.join('；')} |',
    );
  }
  return buffer.toString();
}

String _md(String value) => value.replaceAll('|', r'\|').replaceAll('\n', ' ');

String _dartJsonString(Object? value) => jsonEncode(value);

String _tsType(Object? schema) {
  if (schema is! Map) {
    return 'unknown';
  }
  final properties = schema['properties'];
  if (properties is Map && properties.isNotEmpty) {
    final required = (schema['required'] as List?)?.cast<String>() ?? const [];
    final fields = <String>[];
    for (final entry in properties.entries) {
      final key = '${entry.key}';
      final optional = required.contains(key) ? '' : '?';
      final safeKey = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(key)
          ? key
          : _dartJsonString(key);
      fields.add('    $safeKey$optional: ${_tsType(entry.value)};');
    }
    return '{\n${fields.join('\n')}\n  }';
  }
  switch (schema['type']) {
    case 'string':
      final values = schema['enum'];
      if (values is List && values.isNotEmpty) {
        return values.map((value) => _dartJsonString(value)).join(' | ');
      }
      return 'string';
    case 'integer':
    case 'number':
      return 'number';
    case 'boolean':
      return 'boolean';
    case 'array':
      final items = schema['items'];
      return items == null ? 'unknown[]' : '${_tsType(items)}[]';
    case 'object':
      return 'Record<string, unknown>';
    default:
      return 'unknown';
  }
}

/// `plugin.d.ts`：`plugin` 全局与 Host API 参数类型。
String buildPluginDts() {
  final permissionUnion = (kPluginPermissions.toList()..sort())
      .map((permission) => _dartJsonString(permission))
      .join(' | ');
  final buffer = StringBuffer()
    ..writeln('// 由 packages/plugin_core 生成，请勿手改。')
    ..writeln('// 重新生成：dart run tool/generate_plugin_sdk.dart')
    ..writeln()
    ..writeln('export {};')
    ..writeln()
    ..writeln('export type PluginPermission = $permissionUnion;')
    ..writeln()
    ..writeln('export interface PluginActionResult {')
    ..writeln('  ok?: boolean;')
    ..writeln('  state?: Record<string, unknown>;')
    ..writeln('  form?: Record<string, unknown>;')
    ..writeln('  toast?: string;')
    ..writeln('  close?: boolean;')
    ..writeln('  rerender?: boolean;')
    ..writeln('  code?: string;')
    ..writeln('  message?: string;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginNetworkResponse {')
    ..writeln('  ok: boolean;')
    ..writeln('  status: number;')
    ..writeln('  headers: Record<string, string>;')
    ..writeln('  body: string;')
    ..writeln('}')
    ..writeln()
    ..writeln('export type PluginHostActionId =')
    ..writeln(
      kPluginHostActions
          .map((spec) => '  | ${_dartJsonString(spec.id)}')
          .join('\n')
          .replaceFirst('  | ', '  '),
    )
    ..writeln(';')
    ..writeln()
    ..writeln('export interface PluginHostActionParams {');
  for (final spec in kPluginHostActions) {
    buffer.writeln('  ${_dartJsonString(spec.id)}: ${_tsType(spec.params)};');
  }
  buffer
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginHostApi {')
    ..writeln('  call<K extends PluginHostActionId>(')
    ..writeln('    action: K,')
    ..writeln('    params?: PluginHostActionParams[K],')
    ..writeln('  ): Promise<PluginActionResult>;')
    ..writeln('  storage: {')
    ..writeln('    get(key: string): Promise<unknown>;')
    ..writeln('    set(key: string, value: unknown): Promise<boolean>;')
    ..writeln('    remove(key: string): Promise<boolean>;')
    ..writeln('  };')
    ..writeln('  network: {')
    ..writeln('    get(url: string, headers?: Record<string, string>):')
    ..writeln('      Promise<PluginNetworkResponse>;')
    ..writeln(
      '    post(url: string, body: string, headers?: Record<string, string>):',
    )
    ..writeln('      Promise<PluginNetworkResponse>;')
    ..writeln('  };')
    ..writeln('  notify(title: string, body: string): Promise<boolean>;')
    ..writeln(
      '  log(level: \'debug\' | \'info\' | \'warn\' | \'error\', message: string): Promise<boolean>;',
    )
    ..writeln('  report(progress: {')
    ..writeln('    state?: Record<string, unknown>;')
    ..writeln('    form?: Record<string, unknown>;')
    ..writeln('    toast?: string;')
    ..writeln('  }): Promise<boolean>;')
    ..writeln('  cancelled(): Promise<boolean>;')
    ..writeln('}')
    ..writeln()
    ..writeln('export type PluginActionHandler = (')
    ..writeln('  params: Record<string, unknown>,')
    ..writeln(') => PluginActionResult | Promise<PluginActionResult>;')
    ..writeln()
    ..writeln('export type PluginUiProps = Record<string, unknown>;')
    ..writeln()
    ..writeln('export interface PluginUiCondition {')
    ..writeln('  path?: string;')
    ..writeln('  equals?: unknown;')
    ..writeln('  notEquals?: unknown;')
    ..writeln('  in?: unknown[];')
    ..writeln('  exists?: boolean;')
    ..writeln('  empty?: boolean;')
    ..writeln('  gt?: number;')
    ..writeln('  gte?: number;')
    ..writeln('  lt?: number;')
    ..writeln('  lte?: number;')
    ..writeln('  contains?: string | unknown[];')
    ..writeln('  all?: PluginUiCondition[];')
    ..writeln('  any?: PluginUiCondition[];')
    ..writeln('  not?: PluginUiCondition;')
    ..writeln('}')
    ..writeln()
    ..writeln('export type PluginUiTransition = {')
    ..writeln("  type?: 'none' | 'fade' | 'slide';")
    ..writeln('  durationMs?: number;')
    ..writeln('  curve?: string;')
    ..writeln('  offset?: number;')
    ..writeln("  direction?: 'up' | 'down' | 'left' | 'right';")
    ..writeln('};')
    ..writeln()
    ..writeln('export interface PluginUiAction {')
    ..writeln('  action: string;')
    ..writeln('  params?: Record<string, unknown>;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginUiNode {')
    ..writeln('  type: string;')
    ..writeln('  id?: string;')
    ..writeln('  key?: string;')
    ..writeln('  flex?: number;')
    ..writeln('  width?: number;')
    ..writeln('  height?: number;')
    ..writeln("  padding?: number | 'xs' | 'sm' | 'md' | 'lg' | 'xl';")
    ..writeln('  testKey?: string;')
    ..writeln('  visibleIf?: PluginUiCondition;')
    ..writeln('  disabledIf?: PluginUiCondition;')
    ..writeln('  onTap?: PluginUiAction;')
    ..writeln('  onLongPress?: PluginUiAction;')
    ..writeln("  transition?: 'none' | 'fade' | 'slide' | PluginUiTransition;")
    ..writeln('  children?: PluginUiNode[];')
    ..writeln('  [prop: string]: unknown;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginUiEnv {')
    ..writeln("  pane: 'main' | 'side' | 'single';")
    ..writeln("  viewportClass?: 'xs' | 'sm' | 'md' | 'lg';")
    ..writeln("  sizeClass?: 'xs' | 'sm' | 'md' | 'lg';")
    ..writeln('  width?: number;')
    ..writeln('  height?: number;')
    ..writeln('  textScale?: number;')
    ..writeln('  minWidth?: number;')
    ..writeln('  minHeight?: number;')
    ..writeln('  /** 槽位类型（顶部紧凑槽 / 页面大卡）；不是宽度档位 */')
    ..writeln('  compact?: boolean;')
    ..writeln('  /** @deprecated 请改用 viewportClass（页面）或 sizeClass（卡片） */')
    ..writeln("  layoutClass?: 'compact' | 'medium' | 'expanded';")
    ..writeln('  brightness?: string;')
    ..writeln('  [key: string]: unknown;')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginUiRenderContext {')
    ..writeln('  state: Record<string, unknown>;')
    ..writeln('  form: Record<string, unknown>;')
    ..writeln('  env: PluginUiEnv;')
    ..writeln('  meta: { pluginId: string; [key: string]: unknown };')
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginUiApi {')
    ..writeln(
      '  node(type: string, props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;',
    )
    ..writeln(
      '  action(action: string, params?: Record<string, unknown>): PluginUiAction;',
    );
  for (final name in kPluginComponents.keys) {
    buffer.writeln(
      '  ${_tsPropertyName(name)}(props?: PluginUiProps, children?: PluginUiNode[]): PluginUiNode;',
    );
  }
  buffer
    ..writeln('}')
    ..writeln()
    ..writeln('export interface PluginUiDefinition {')
    ..writeln('  title?: string;')
    ..writeln('  onLoad?(')
    ..writeln('    ctx: PluginUiRenderContext,')
    ..writeln(
      '  ): PluginActionResult | null | Promise<PluginActionResult | null>;',
    )
    ..writeln(
      '  render(ctx: PluginUiRenderContext): PluginUiNode | Promise<PluginUiNode>;',
    )
    ..writeln('}')
    ..writeln()
    ..writeln('declare global {')
    ..writeln('  const plugin: PluginHostApi;')
    ..writeln('  var pluginActions: Record<string, PluginActionHandler>;')
    ..writeln('  const ui: PluginUiApi;')
    ..writeln('  var pluginUi: PluginUiDefinition;')
    ..writeln('}');
  return buffer.toString();
}

String _tsPropertyName(String name) {
  const reserved = <String>{'switch', 'delete', 'new', 'class', 'function'};
  if (!reserved.contains(name) &&
      RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(name)) {
    return name;
  }
  return _dartJsonString(name);
}
