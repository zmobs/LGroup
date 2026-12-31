/// UI 组件白名单与样式 token。
///
/// 这里只声明「允许哪些组件、每个组件允许哪些属性」，具体渲染在 Flutter 宿主；
/// 插件核心包保持纯 Dart，渲染器按 `type` 分派。
library;

/// 插件页面 `env` 的字段目录（契约唯一表，宿主注入与文档/校验共用）。
///
/// `viewportClass` / `pane` 是新代码的推荐入口；`layoutClass` / `compact`
/// 仅为兼容旧插件保留。`sizeClass` 只出现在卡片宿主。
const List<String> kPluginPageEnvFields = <String>[
  'viewportClass',
  'pane',
  'width',
  'height',
  'textScale',
  'minWidth',
  'minHeight',
  'compact',
  'layoutClass',
];

/// 仪表盘卡片 `env` 的字段目录。
const List<String> kPluginCardEnvFields = <String>[
  'sizeClass',
  'compact',
  'pane',
  'layoutClass',
  'width',
  'height',
  'textScale',
  'minWidth',
  'minHeight',
];

/// 宿主已知的全部 `env.*` 字段（页面与卡片并集）。
const List<String> kPluginUiEnvFields = <String>[
  'viewportClass',
  'sizeClass',
  'pane',
  'width',
  'height',
  'textScale',
  'minWidth',
  'minHeight',
  'compact',
  'layoutClass',
];

/// 已降级为兼容保留的 `env` 字段：新插件不应继续用于布局分支。
const List<String> kPluginDeprecatedEnvFields = <String>['layoutClass'];

/// 一个组件的声明：允许的属性、是否接受 children、必填属性。
final class PluginComponentSpec {
  const PluginComponentSpec({
    required this.props,
    this.children = false,
    this.requiredProps = const <String>{},
  });

  final Set<String> props;
  final bool children;
  final Set<String> requiredProps;
}

/// v1 组件白名单。`type` 不在表里的节点会保留为 unknown，由宿主渲染错误占位。
const Map<String, PluginComponentSpec> kPluginComponents =
    <String, PluginComponentSpec>{
      'column': PluginComponentSpec(
        props: <String>{'gap', 'align', 'justify', 'background'},
        children: true,
      ),
      'row': PluginComponentSpec(
        props: <String>{
          'gap',
          'align',
          'justify',
          'wrap',
          'shrink',
          'background',
        },
        children: true,
      ),
      'section': PluginComponentSpec(
        props: <String>{
          'title',
          'description',
          'gap',
          'background',
          'collapsible',
          'collapsedBind',
          'actions',
        },
        children: true,
        requiredProps: <String>{'title'},
      ),
      'divider': PluginComponentSpec(props: <String>{}),
      'spacer': PluginComponentSpec(props: <String>{'size'}),
      'text': PluginComponentSpec(
        props: <String>{
          'text',
          'tone',
          'size',
          'weight',
          'align',
          'maxLines',
          'fontFamily',
          'fontSize',
          'autoFit',
          'color',
          'selectable',
          'overflow',
          'lineHeight',
          'letterSpacing',
          'href',
        },
        requiredProps: <String>{'text'},
      ),
      'status': PluginComponentSpec(
        props: <String>{'text', 'tone', 'icon', 'color'},
        requiredProps: <String>{'text'},
      ),
      'progress': PluginComponentSpec(
        props: <String>{
          'value',
          'label',
          'tone',
          'thickness',
          'color',
          'animate',
        },
      ),
      'slider': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'min',
          'max',
          'step',
          'format',
          'enabled',
          'onChange',
        },
        requiredProps: <String>{'bind'},
      ),
      'keyValue': PluginComponentSpec(
        props: <String>{'items', 'animate'},
        requiredProps: <String>{'items'},
      ),
      'image': PluginComponentSpec(
        props: <String>{
          'src',
          'width',
          'height',
          'fit',
          'placeholder',
          'errorText',
          'aspectRatio',
          'radius',
        },
        requiredProps: <String>{'src'},
      ),
      'list': PluginComponentSpec(
        props: <String>{
          'items',
          'source',
          'pageSize',
          'itemsKey',
          'item',
          'emptyText',
          'keyField',
          'loadingBind',
          'sortBy',
          'sortOrder',
          'searchBind',
          'searchFields',
        },
        requiredProps: <String>{'item'},
      ),
      'tabs': PluginComponentSpec(
        props: <String>{'bind', 'gap'},
        children: true,
      ),
      'tab': PluginComponentSpec(
        props: <String>{'label', 'icon', 'badge'},
        children: true,
        requiredProps: <String>{'label'},
      ),
      'textField': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'placeholder',
          'maxLength',
          'minLength',
          'pattern',
          'multiline',
          'enabled',
          'required',
          'secret',
          'autofocus',
          'onChange',
        },
        requiredProps: <String>{'bind'},
      ),
      'codeEditor': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'placeholder',
          'enabled',
          'required',
          'minLines',
          'maxLines',
          'minLength',
          'maxLength',
          'pattern',
        },
        requiredProps: <String>{'bind'},
      ),
      'dataGrid': PluginComponentSpec(
        props: <String>{
          'rows',
          'columns',
          'columnsBind',
          'emptyText',
          'selectBind',
          'rowActions',
          'pageSize',
          'onRowTap',
          'sortBy',
          'sortOrder',
          'stickyHeader',
        },
        requiredProps: <String>{'rows'},
      ),
      'keyGrid': PluginComponentSpec(
        props: <String>{
          'keys',
          'active',
          'columns',
          'rows',
          'emptyText',
          'onPress',
        },
        requiredProps: <String>{'keys'},
      ),
      'dynamicForm': PluginComponentSpec(
        props: <String>{'fields', 'bind', 'emptyText', 'gap'},
        requiredProps: <String>{'fields', 'bind'},
      ),
      'numberField': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'min',
          'max',
          'step',
          'suffix',
          'required',
          'stepper',
        },
        requiredProps: <String>{'bind'},
      ),
      'chips': PluginComponentSpec(
        props: <String>{'bind', 'label', 'options', 'onChange'},
        requiredProps: <String>{'bind'},
      ),
      'select': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'options',
          'placeholder',
          'required',
          'onChange',
        },
        requiredProps: <String>{'bind', 'options'},
      ),
      'switch': PluginComponentSpec(
        props: <String>{'bind', 'label', 'description', 'onChange'},
        requiredProps: <String>{'bind'},
      ),
      'checkbox': PluginComponentSpec(
        props: <String>{'bind', 'label', 'description', 'onChange', 'required'},
        requiredProps: <String>{'bind'},
      ),
      'segmented': PluginComponentSpec(
        props: <String>{'bind', 'label', 'options'},
        requiredProps: <String>{'bind', 'options'},
      ),
      'dialog': PluginComponentSpec(
        props: <String>{
          'bind',
          'title',
          'description',
          'closeLabel',
          'gap',
          'size',
          'actions',
        },
        children: true,
        requiredProps: <String>{'bind', 'title'},
      ),
      'repeater': PluginComponentSpec(
        props: <String>{
          'bind',
          'item',
          'minItems',
          'maxItems',
          'itemMaxLength',
          'addLabel',
          'removeLabel',
        },
        requiredProps: <String>{'bind', 'item'},
      ),
      'radioGroup': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'options',
          'required',
          'onChange',
        },
        requiredProps: <String>{'bind', 'options'},
      ),
      'badge': PluginComponentSpec(
        props: <String>{'label', 'tone'},
        requiredProps: <String>{'label'},
      ),
      'datePicker': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'placeholder',
          'required',
          'onChange',
        },
        requiredProps: <String>{'bind'},
      ),
      'timePicker': PluginComponentSpec(
        props: <String>{
          'bind',
          'label',
          'placeholder',
          'required',
          'onChange',
        },
        requiredProps: <String>{'bind'},
      ),
      'grid': PluginComponentSpec(
        props: <String>{'columns', 'gap'},
        children: true,
        requiredProps: <String>{'columns'},
      ),
      'button': PluginComponentSpec(
        props: <String>{
          'label',
          'variant',
          'onTap',
          'confirm',
          'disabledIf',
          'icon',
          'tooltip',
          'compact',
          'size',
          'busyLabel',
          'validate',
        },
        requiredProps: <String>{'label', 'onTap'},
      ),
    };

/// 所有组件都可用的布局属性（数值样式子集，不接受 CSS 字符串）。
///
/// - `flex`：在 `row` / `column` 里占的弹性权重（1–24）
/// - `width` / `height`：dp，0–4096
/// - `padding`：token（none/xs/sm/md/lg/xl）、0–96 的数值、边对象或绑定
/// - `minWidth` / `maxWidth` / `minHeight` / `maxHeight`：dp，0–4096 或绑定
/// - `transition`：内容变化时的过渡（none/fade/slide，或对象形式）
/// - `onTap` / `onLongPress`：所有节点可点击（单动作或最多 8 个动作的数组）；
///   `button` 用自己的 `onTap`
/// - `disabledIf`：条件成立时点击不生效
/// - `tooltip`：任意节点都可声明悬停提示，支持绑定动态 state
const Set<String> kLayoutProps = <String>{
  'flex',
  'width',
  'height',
  'minWidth',
  'maxWidth',
  'minHeight',
  'maxHeight',
  'padding',
  'transition',
  'onTap',
  'onLongPress',
  'disabledIf',
  'tooltip',
  'semanticsLabel',
  'heroTag',
  'border',
  'shadow',
  'hoverBackground',
  'pressedBackground',
};

/// 会写入 `form.*` 的输入组件。
const Set<String> kFormComponents = <String>{
  'textField',
  'numberField',
  'select',
  'switch',
  'checkbox',
  'segmented',
  'chips',
  'slider',
  'codeEditor',
  'repeater',
  'radioGroup',
  'datePicker',
  'timePicker',
};

/// 会出现在 `repeater.item` 里的叶子输入组件。
const Set<String> kRepeaterItemComponents = <String>{
  'textField',
  'numberField',
  'select',
  'switch',
  'checkbox',
};

const Set<String> kGapTokens = <String>{'xs', 'sm', 'md', 'lg', 'xl'};
const Set<String> kImageWidthTokens = <String>{
  'xs',
  'sm',
  'md',
  'lg',
  'xl',
};
const Set<String> kPaddingTokens = <String>{
  'none',
  'xs',
  'sm',
  'md',
  'lg',
  'xl',
};
const Set<String> kAlignTokens = <String>{'start', 'center', 'end', 'stretch'};
const Set<String> kTransitionTokens = <String>{'none', 'fade', 'slide'};
const Set<String> kShadowTokens = <String>{'none', 'low', 'medium', 'high'};
const Set<String> kBorderRadiusTokens = <String>{'none', 'xs', 'sm', 'md', 'lg'};

/// `transition.curve` 白名单；宿主渲染器映射到固定几个 `Curves`。
const Set<String> kTransitionCurves = <String>{
  'linear',
  'ease',
  'easeIn',
  'easeOut',
  'easeInOut',
  'easeInCubic',
  'easeOutCubic',
  'easeInOutCubic',
  'fastOutSlowIn',
};

/// 动作参数字符串模板里允许的转换函数：`{{state.name | upper}}`。
const Set<String> kTemplateTransforms = <String>{
  'len',
  'upper',
  'lower',
  'trim',
  'join',
  'default',
  'int',
  'float',
};
const Set<String> kJustifyTokens = <String>{
  'start',
  'center',
  'end',
  'spaceBetween',
};
const Set<String> kToneTokens = <String>{
  'primary',
  'secondary',
  'error',
  'success',
  'warning',
};
const Set<String> kSizeTokens = <String>{'small', 'body', 'title', 'large'};

/// 按钮尺寸档位：xs（卡片角落的次要图标）/ sm（紧凑）/ md（默认）。
///
/// 与文本的 `kSizeTokens` 分开：文本用「small/body/title/large」描述字号，
/// 按钮用「xs/sm/md」描述控件本身的大小。
const Set<String> kButtonSizeTokens = <String>{'xs', 'sm', 'md'};
const Set<String> kWeightTokens = <String>{'normal', 'medium', 'bold'};
const Set<String> kVariantTokens = <String>{
  'primary',
  'secondary',
  'text',
  'danger',
};
const Set<String> kStatusIcons = <String>{
  'info',
  'success',
  'warning',
  'error',
};

/// 通用动作图标 token；按钮只允许这些语义名，不接受任意图标字体编码。
const Set<String> kActionIcons = <String>{
  'add',
  'check',
  'close',
  'delete',
  'edit',
  'more',
  'next',
  'open',
  'pause',
  'play',
  'previous',
  'refresh',
  'search',
  'settings',
  'stop',
};
const Set<String> kDialogSizeTokens = <String>{'sm', 'md', 'lg'};
const Set<String> kImageFits = <String>{'cover', 'contain', 'fill'};
const Set<String> kSpacerSizes = <String>{'xs', 'sm', 'md', 'lg', 'xl'};
