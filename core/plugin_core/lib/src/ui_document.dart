import 'ui_schema.dart';
import 'validation.dart';

/// DSL 颜色字面量：`RRGGBB` / `#RRGGBB`，或带透明度的 `RRGGBBAA` / `#RRGGBBAA`。
final RegExp _hexColorPattern = RegExp(
  r'^#?(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$',
);

/// 一个动作调用：`action` 是宿主注册的动作 id，`params` 里可以放绑定。
final class PluginUiActionRef {
  const PluginUiActionRef({
    required this.action,
    this.params = const <String, Object?>{},
    this.timeoutMs,
    this.debounceMs,
    this.retry,
    this.then = const <PluginUiActionRef>[],
  });

  final String action;
  final Map<String, Object?> params;
  final int? timeoutMs;
  final int? debounceMs;
  final int? retry;
  final List<PluginUiActionRef> then;

  Map<String, Object?> toJson() => <String, Object?>{
    'action': action,
    if (params.isNotEmpty) 'params': params,
    if (timeoutMs != null) 'timeoutMs': timeoutMs,
    if (debounceMs != null) 'debounceMs': debounceMs,
    if (retry != null) 'retry': retry,
    if (then.isNotEmpty)
      'then': <Object?>[for (final item in then) item.toJson()],
  };
}

/// 页面级定时刷新声明：每隔 [intervalSeconds] 秒触发一次 [action]。
final class PluginUiRefresh {
  const PluginUiRefresh({
    required this.intervalSeconds,
    required this.action,
  });

  final int intervalSeconds;
  final PluginUiActionRef action;

  Map<String, Object?> toJson() => <String, Object?>{
    'intervalSeconds': intervalSeconds,
    'action': action.toJson(),
  };
}

/// 条件操作符。
///
/// 叶子条件比较一个绑定路径；`all` / `any` / `not` 是组合条件，子条件放在
/// [PluginUiCondition.children] 里。仍然不是通用表达式语言，只覆盖
/// 「多处状态同时成立」这类常见判断。
enum PluginUiConditionOp {
  equals('equals'),
  notEquals('notEquals'),
  inList('in'),
  exists('exists'),
  empty('empty'),
  gt('gt'),
  gte('gte'),
  lt('lt'),
  lte('lte'),
  contains('contains'),
  all('all'),
  any('any'),
  not('not');

  const PluginUiConditionOp(this.id);

  final String id;

  /// 组合条件：不绑定路径，只由子条件求值。
  bool get isComposite => this == all || this == any || this == not;

  static PluginUiConditionOp? fromId(String value) {
    for (final op in values) {
      if (op.id == value) {
        return op;
      }
    }
    return null;
  }
}

final class PluginUiCondition {
  const PluginUiCondition({
    this.path = '',
    required this.op,
    this.value,
    this.children = const <PluginUiCondition>[],
  });

  final String path;
  final PluginUiConditionOp op;
  final Object? value;

  /// `all` / `any` / `not` 的子条件；叶子条件为空。
  final List<PluginUiCondition> children;
}

/// 事件订阅声明：页面打开时向宿主登记一个事件源，之后由**宿主主动**把事件
/// 推给页面，不需要插件发起任何动作调用。
///
/// 事件到达时落到页面 `state.events.<id>`（信封格式），并按 [onEvent] 调用
/// 处理动作（handler），把信封放进动作参数的 `event` 字段。
final class PluginUiSubscription {
  const PluginUiSubscription({
    required this.id,
    required this.source,
    this.channel,
    this.onEvent,
  });

  /// 页面内唯一的订阅标识；事件负载落在 `state.events.<id>`。
  final String id;

  /// 事件源 id（如 `reminder.due` / `plugin.event`）。
  final String source;

  /// 可选频道：同一个事件源按频道分流，只有频道相同的事件才会送达。
  final String? channel;

  /// 事件到达时宿主调用的处理动作；不声明时只更新页面状态。
  final PluginUiActionRef? onEvent;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'source': source,
    if (channel != null) 'channel': channel,
    if (onEvent != null) 'onEvent': onEvent!.toJson(),
  };
}

/// UI 节点：`type` + 原始 `props` + children。
///
/// 未知组件会保留为 `unknown: true`，由宿主渲染错误占位而不是让整页失败。
final class PluginUiNode {
  const PluginUiNode({
    required this.type,
    this.id,
    this.key,
    this.children = const <PluginUiNode>[],
    this.props = const <String, Object?>{},
    this.visibleIf,
    this.testKey,
    this.unknown = false,
  });

  final String type;
  final String? id;

  /// 同一父节点下稳定的渲染身份；有它时宿主按 key 复用 Element，
  /// 增删/重排兄弟节点不会串状态（列表项必须给）。
  final String? key;
  final List<PluginUiNode> children;
  final Map<String, Object?> props;
  final PluginUiCondition? visibleIf;
  final String? testKey;
  final bool unknown;
}

/// 插件页生命周期动作；由宿主在对应时机调用。
///
/// 只声明动作，不要求插件一定有实现；宿主调用失败只记日志，不阻塞页面。
final class PluginUiLifecycle {
  const PluginUiLifecycle({
    this.show,
    this.hide,
    this.dispose,
    this.suspend,
    this.resume,
  });

  final PluginUiActionRef? show;
  final PluginUiActionRef? hide;
  final PluginUiActionRef? dispose;
  final PluginUiActionRef? suspend;
  final PluginUiActionRef? resume;

  bool get isEmpty =>
      show == null &&
      hide == null &&
      dispose == null &&
      suspend == null &&
      resume == null;
}

final class PluginUiDocument {
  const PluginUiDocument({
    required this.schemaVersion,
    required this.root,
    this.title,
    this.onLoad,
    this.lifecycle = const PluginUiLifecycle(),
    this.subscriptions = const <PluginUiSubscription>[],
    this.refresh,
  });

  static const int supportedSchemaVersion = 1;

  final int schemaVersion;
  final String? title;
  final PluginUiActionRef? onLoad;
  final PluginUiLifecycle lifecycle;
  final PluginUiNode root;

  /// 页面声明的事件订阅；宿主在页面打开时建立订阅并主动推送事件。
  final List<PluginUiSubscription> subscriptions;

  /// 页面级定时刷新；为 null 表示不启用。
  final PluginUiRefresh? refresh;
}

/// 解析 UI 文档。
///
/// [allowedActions] 不为 null 时，文档里出现的动作必须都在里面（通常是
/// `manifest.uses + manifest.actions`）；宿主用它防止插件调用未声明的动作。
PluginDeserializeResult<PluginUiDocument> parsePluginUiDocument(
  Object? json, {
  Set<String>? allowedActions,
}) {
  const root = 'ui';
  final issues = <PluginIssue>[];
  final map = asJsonMap(json);
  if (map == null) {
    issues.add(const PluginIssue(root, 'ui.json 根节点必须是对象'));
    return PluginDeserializeResult<PluginUiDocument>(issues: issues);
  }

  final schemaVersion = readInt(
    map,
    'schemaVersion',
    path: root,
    issues: issues,
    required: true,
  );
  if (schemaVersion != null &&
      schemaVersion != PluginUiDocument.supportedSchemaVersion) {
    issues.add(
      const PluginIssue('ui.schemaVersion', '不支持的 UI schemaVersion，只接受 1'),
    );
  }

  final title = readString(
    map,
    'title',
    path: root,
    issues: issues,
    maxRunes: 40,
  );

  final parser = _UiParser(issues: issues, allowedActions: allowedActions);
  final onLoad = parser.parseAction(map['onLoad'], 'ui.onLoad');
  final lifecycle = parser.parseLifecycle(map['lifecycle'], 'ui.lifecycle');
  final subscriptions = parser.parseSubscriptions(
    map['subscriptions'],
    'ui.subscriptions',
  );
  final refresh = parser.parseRefresh(map['refresh'], 'ui.refresh');
  final node = parser.parseNode(map['root'], 'ui.root');

  _warnUnknownKeys(
    map,
    const <String>{
      'schemaVersion',
      'title',
      'onLoad',
      'lifecycle',
      'subscriptions',
      'refresh',
      'root',
    },
    root,
    issues,
  );

  if (node == null) {
    issues.add(const PluginIssue('ui.root', '缺少可用的根节点'));
    return PluginDeserializeResult<PluginUiDocument>(issues: issues);
  }

  if (schemaVersion != PluginUiDocument.supportedSchemaVersion) {
    // 不支持的文档版本不给 value：宿主不能拿未知语义的节点去渲染。
    return PluginDeserializeResult<PluginUiDocument>(issues: issues);
  }

  return PluginDeserializeResult<PluginUiDocument>(
    value: PluginUiDocument(
      schemaVersion: schemaVersion ?? 0,
      title: title,
      onLoad: onLoad,
      lifecycle: lifecycle,
      subscriptions: subscriptions,
      refresh: refresh,
      root: node,
    ),
    issues: issues,
  );
}

final class _UiParser {
  _UiParser({required this.issues, this.allowedActions});

  final List<PluginIssue> issues;
  final Set<String>? allowedActions;

  static const Set<String> _commonKeys = <String>{
    'type',
    'id',
    'key',
    'children',
    'visibleIf',
    'testKey',
  };

  PluginUiNode? parseNode(
    Object? value,
    String path, {
    bool itemTemplate = false,
    String? parentType,
  }) {
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, '节点必须是对象'));
      return null;
    }

    final type = readString(
      map,
      'type',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 40,
    );
    if (type == null) {
      return null;
    }

    final id = readString(map, 'id', path: path, issues: issues, maxRunes: 40);
    if (id != null && !RegExp(r'^[a-z0-9_-]{1,40}$').hasMatch(id)) {
      issues.add(
        PluginIssue(childPath(path, 'id'), '节点 id 只能是小写字母/数字/-/_，最长 40'),
      );
    }

    final testKey = readString(
      map,
      'testKey',
      path: path,
      issues: issues,
      maxRunes: 64,
    );
    final key = readString(
      map,
      'key',
      path: path,
      issues: issues,
      maxRunes: 64,
    );
    if (key != null && key.trim().isEmpty) {
      issues.add(PluginIssue(childPath(path, 'key'), '节点 key 不能是空白字符串'));
    }
    final visibleIf = parseCondition(
      map['visibleIf'],
      childPath(path, 'visibleIf'),
    );

    if (type == 'tab' && parentType != 'tabs') {
      issues.add(
        PluginIssue(childPath(path, 'type'), 'tab 只能作为 tabs 的直接子节点'),
      );
    }

    final spec = kPluginComponents[type];
    if (spec == null) {
      issues.add(
        PluginIssue(
          childPath(path, 'type'),
          '未知组件「$type」；v1 白名单：${kPluginComponents.keys.join(' / ')}',
        ),
      );
      return PluginUiNode(
        type: type,
        id: id,
        key: key,
        props: map,
        visibleIf: visibleIf,
        testKey: testKey,
        unknown: true,
      );
    }

    final children = <PluginUiNode>[];
    final rawChildren = map['children'];
    if (spec.children) {
      if (rawChildren != null) {
        final list = asJsonList(rawChildren);
        if (list == null) {
          issues.add(
            PluginIssue(childPath(path, 'children'), 'children 必须是数组'),
          );
        } else {
          for (var index = 0; index < list.length; index++) {
            final child = parseNode(
              list[index],
              indexPath(childPath(path, 'children'), index),
              parentType: type,
              // 列表项模板内的所有后代仍然是「当前项」作用域：`item.*`
              // 绑定（例如站点图标）在任意层容器里都要能用。
              itemTemplate: itemTemplate,
            );
            if (child != null) {
              children.add(child);
            }
          }
        }
      }
    } else if (rawChildren != null) {
      issues.add(
        PluginIssue(childPath(path, 'children'), '组件「$type」不接受 children'),
      );
    }

    if (type == 'tabs') {
      final childrenPath = childPath(path, 'children');
      final list = rawChildren == null ? null : asJsonList(rawChildren);
      if (rawChildren == null) {
        issues.add(PluginIssue(childrenPath, 'tabs 至少需要一个 tab 子节点'));
      } else if (list != null) {
        var tabCount = 0;
        for (var index = 0; index < list.length; index++) {
          final itemPath = indexPath(childrenPath, index);
          final childMap = asJsonMap(list[index]);
          if (childMap == null) {
            continue;
          }
          final rawType = childMap['type'];
          final childType = rawType is String ? rawType.trim() : null;
          if (childType == 'tab') {
            tabCount++;
          } else {
            issues.add(
              PluginIssue(
                childPath(itemPath, 'type'),
                'tabs 的直接子节点必须是 tab',
              ),
            );
          }
        }
        if (tabCount == 0) {
          issues.add(PluginIssue(childrenPath, 'tabs 至少需要一个 tab 子节点'));
        }
      }
    }

    final seenKeys = <String, int>{};
    for (var index = 0; index < children.length; index++) {
      final childKey = children[index].key;
      if (childKey == null) {
        continue;
      }
      final firstIndex = seenKeys[childKey];
      if (firstIndex == null) {
        seenKeys[childKey] = index;
        continue;
      }
      issues.add(
        PluginIssue(
          indexPath(childPath(path, 'children'), index),
          '兄弟节点 key「$childKey」重复（与第 ${firstIndex + 1} 个相同）',
        ),
      );
    }

    final props = <String, Object?>{};
    for (final entry in map.entries) {
      if (_commonKeys.contains(entry.key)) {
        continue;
      }
      if (!spec.props.contains(entry.key) &&
          !kLayoutProps.contains(entry.key)) {
        issues.add(
          PluginIssue(
            childPath(path, entry.key),
            '组件「$type」不支持属性「${entry.key}」，已忽略',
            severity: PluginIssueSeverity.warning,
          ),
        );
        continue;
      }
      props[entry.key] = entry.value;
    }

    for (final required in spec.requiredProps) {
      if (!map.containsKey(required) || map[required] == null) {
        issues.add(
          PluginIssue(childPath(path, required), '组件「$type」缺少必填属性「$required」'),
        );
      }
    }

    if (parentType == 'column' && map.containsKey('flex')) {
      issues.add(
        PluginIssue(
          childPath(path, 'flex'),
          'column 里的「flex」按纵向伸展解释，只在高度有界的容器里生效；'
          '要控制宽度请把子节点放进 row，并在 row 的子节点上写 flex',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }

    _validateProps(type, map, path, itemTemplate: itemTemplate);

    // 通用交互属性：任意节点都能点击（列表行、图片、卡片），`button` 的
    // `onTap` 也走这里统一校验，避免两套规则。
    _checkActions(map, 'onTap', path);
    _checkActions(map, 'onLongPress', path);
    parseCondition(map['disabledIf'], childPath(path, 'disabledIf'));

    return PluginUiNode(
      type: type,
      id: id,
      key: key,
      children: children,
      props: props,
      visibleIf: visibleIf,
      testKey: testKey,
    );
  }

  /// 布局属性对所有组件生效：数值样式子集，不接受 CSS 字符串。
  void _checkLayout(
    Map<String, Object?> map,
    String path,
    String type, {
    bool itemTemplate = false,
  }) {
    final owned = kPluginComponents[type]?.props ?? const <String>{};
    if (!owned.contains('flex')) {
      _checkInt(map, 'flex', path, min: 1, max: 24);
    }
    for (final key in const <String>['width', 'height']) {
      if (owned.contains(key)) {
        continue;
      }
      final value = readNumber(map, key, path: path, issues: issues);
      if (value != null && (value < 0 || value > 4096)) {
        issues.add(PluginIssue(childPath(path, key), '「$key」必须在 0–4096 之间'));
      }
    }
    for (final key in const <String>[
      'minWidth',
      'maxWidth',
      'minHeight',
      'maxHeight',
    ]) {
      if (owned.contains(key)) {
        continue;
      }
      final raw = map[key];
      if (raw == null) {
        continue;
      }
      if (raw is Map) {
        _checkBinding(
          raw,
          childPath(path, key),
          roots: _propBindRoots(itemTemplate),
        );
        continue;
      }
      if (raw is! num) {
        issues.add(
          PluginIssue(
            childPath(path, key),
            '「$key」必须是 0–4096 的数值或 state/form 绑定',
          ),
        );
        continue;
      }
      if (raw < 0 || raw > 4096) {
        issues.add(PluginIssue(childPath(path, key), '「$key」必须在 0–4096 之间'));
      }
    }
    if (!owned.contains('border')) {
      _checkBorder(map, path);
    }
    if (!owned.contains('shadow')) {
      _checkEnumOrBinding(
        map,
        'shadow',
        kShadowTokens,
        path,
        itemTemplate: itemTemplate,
      );
    }
    if (!owned.contains('hoverBackground')) {
      _checkHexOrBinding(map, 'hoverBackground', path);
    }
    if (!owned.contains('pressedBackground')) {
      _checkHexOrBinding(map, 'pressedBackground', path);
    }
    _checkTransition(map['transition'], childPath(path, 'transition'));
    // 通用悬停提示：任意节点都可声明（卡片根节点常用来展示动态详情），
    // button 自己的 tooltip 由组件规则单独校验。
    if (!owned.contains('tooltip')) {
      _checkStringOrBinding(
        map,
        'tooltip',
        path,
        maxRunes: 200,
        itemTemplate: itemTemplate,
      );
    }
    if (!owned.contains('semanticsLabel')) {
      _checkStringOrBinding(
        map,
        'semanticsLabel',
        path,
        maxRunes: 100,
        itemTemplate: itemTemplate,
      );
    }
    if (!owned.contains('heroTag')) {
      _checkStringOrBinding(
        map,
        'heroTag',
        path,
        maxRunes: 64,
        itemTemplate: itemTemplate,
      );
    }
    if (owned.contains('padding')) {
      return;
    }
    final padding = map['padding'];
    if (padding == null) {
      return;
    }
    if (padding is Map) {
      if (padding.containsKey('bind')) {
        _checkBinding(
          padding,
          childPath(path, 'padding'),
          roots: _propBindRoots(itemTemplate),
        );
        return;
      }
      final paddingMap = asJsonMap(padding);
      if (paddingMap == null) {
        issues.add(PluginIssue(childPath(path, 'padding'), '「padding」对象不合法'));
        return;
      }
      for (final edge in paddingMap.entries) {
        final edgePath = childPath(childPath(path, 'padding'), edge.key);
        if (!const <String>{'top', 'right', 'bottom', 'left'}.contains(
          edge.key,
        )) {
          issues.add(
            PluginIssue(
              edgePath,
              'padding 不支持字段「${edge.key}」，只允许 top/right/bottom/left',
            ),
          );
          continue;
        }
        final edgeValue = edge.value;
        if (edgeValue == null) {
          continue;
        }
        if (edgeValue is num) {
          if (edgeValue < 0 || edgeValue > 96) {
            issues.add(PluginIssue(edgePath, 'padding.${edge.key} 数值必须在 0–96 之间'));
          }
          continue;
        }
        if (edgeValue is String && kPaddingTokens.contains(edgeValue)) {
          continue;
        }
        issues.add(
          PluginIssue(
            edgePath,
            'padding.${edge.key} 只能是 ${kPaddingTokens.join('/')} 或 0–96 的数值',
          ),
        );
      }
      return;
    }
    if (padding is num) {
      if (padding < 0 || padding > 96) {
        issues.add(
          PluginIssue(childPath(path, 'padding'), '「padding」数值必须在 0–96 之间'),
        );
      }
      return;
    }
    if (padding is String && kPaddingTokens.contains(padding)) {
      return;
    }
    issues.add(
      PluginIssue(
        childPath(path, 'padding'),
        '「padding」只能是 ${kPaddingTokens.join('/')}、0–96 的数值、边对象或绑定',
      ),
    );
  }

  /// `border` 是静态样式对象：`{width?, color?, radius?}`，不接受绑定简写。
  void _checkBorder(Map<String, Object?> map, String path) {
    final raw = map['border'];
    if (raw == null) {
      return;
    }
    final borderPath = childPath(path, 'border');
    final borderMap = asJsonMap(raw);
    if (borderMap == null) {
      issues.add(
        PluginIssue(borderPath, 'border 必须是 {width?, color?, radius?} 对象'),
      );
      return;
    }
    for (final entry in borderMap.entries) {
      final keyPath = childPath(borderPath, entry.key);
      final value = entry.value;
      if (value == null) {
        continue;
      }
      switch (entry.key) {
        case 'width':
          if (value is! num || !value.isFinite || value < 1 || value > 8) {
            issues.add(PluginIssue(keyPath, 'border.width 必须是 1–8 的数值'));
          }
        case 'color':
          if (value is! String || !_hexColorPattern.hasMatch(value.trim())) {
            issues.add(
              PluginIssue(
                keyPath,
                'border.color 必须是 #RRGGBB / #RRGGBBAA 颜色',
              ),
            );
          }
        case 'radius':
          if (value is! String || !kBorderRadiusTokens.contains(value)) {
            issues.add(
              PluginIssue(
                keyPath,
                'border.radius 只能是 ${kBorderRadiusTokens.join(' / ')}',
              ),
            );
          }
        default:
          issues.add(
            PluginIssue(
              keyPath,
              'border 不支持字段「${entry.key}」，只允许 width/color/radius',
            ),
          );
      }
    }
  }

  /// `gap` 支持 token 字符串、0–96 的数值，或展示类绑定。
  void _checkGap(
    Map<String, Object?> map,
    String path, {
    bool itemTemplate = false,
  }) {
    final raw = map['gap'];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, 'gap'),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }
    if (raw is num) {
      if (raw < 0 || raw > 96) {
        issues.add(
          PluginIssue(childPath(path, 'gap'), '「gap」数值必须在 0–96 之间'),
        );
      }
      return;
    }
    if (raw is String && kGapTokens.contains(raw)) {
      return;
    }
    issues.add(
      PluginIssue(
        childPath(path, 'gap'),
        '「gap」只能是 ${kGapTokens.join('/')}、0–96 的数值或绑定',
      ),
    );
  }

  /// 通用点击动作：单个动作对象，或串行执行的动作数组（最多 8 个）。
  void _checkActions(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    final actionPath = childPath(path, key);
    if (raw is! List) {
      parseAction(raw, actionPath);
      return;
    }
    if (raw.isEmpty) {
      issues.add(PluginIssue(actionPath, '「$key」动作数组不能为空'));
      return;
    }
    if (raw.length > 8) {
      issues.add(PluginIssue(actionPath, '「$key」最多只能有 8 个动作'));
    }
    for (var index = 0; index < raw.length; index++) {
      final itemPath = indexPath(actionPath, index);
      if (asJsonMap(raw[index]) == null) {
        issues.add(PluginIssue(itemPath, '动作数组的每一项必须是动作对象'));
        continue;
      }
      parseAction(raw[index], itemPath);
    }
  }

  void _checkDialogActions(Object? value, String path) {
    if (value == null) {
      return;
    }
    if (value is! List) {
      issues.add(PluginIssue(path, 'dialog.actions 必须是数组'));
      return;
    }
    if (value.isEmpty) {
      issues.add(PluginIssue(path, 'dialog.actions 不能为空数组'));
      return;
    }
    for (var index = 0; index < value.length; index++) {
      final itemPath = indexPath(path, index);
      final item = asJsonMap(value[index]);
      if (item == null) {
        issues.add(PluginIssue(itemPath, 'dialog.actions 的每一项必须是节点对象'));
        continue;
      }
      final rawType = item['type'];
      if (rawType == null) {
        issues.add(PluginIssue(childPath(itemPath, 'type'), 'dialog.actions 节点缺少 type'));
        continue;
      }
      final type = rawType is String ? rawType.trim() : null;
      if (type != null && type == 'dialog') {
        issues.add(PluginIssue(childPath(itemPath, 'type'), 'dialog.actions 不允许嵌套 dialog'));
        continue;
      }
      final spec = type == null ? null : kPluginComponents[type];
      if (spec != null && spec.children) {
        issues.add(
          PluginIssue(
            childPath(itemPath, 'type'),
            'dialog.actions 只支持叶子组件，不能使用容器组件「$type」',
          ),
        );
        continue;
      }
      parseNode(item, itemPath, itemTemplate: false);
    }
  }

  void _checkSectionActions(
    Object? value,
    String path, {
    required bool itemTemplate,
  }) {
    if (value == null) {
      return;
    }
    if (value is! List) {
      issues.add(PluginIssue(path, 'section.actions 必须是数组'));
      return;
    }
    if (value.isEmpty) {
      issues.add(PluginIssue(path, 'section.actions 至少需要 1 项'));
      return;
    }
    if (value.length > 4) {
      issues.add(PluginIssue(path, 'section.actions 最多只能有 4 项'));
    }
    for (var index = 0; index < value.length; index++) {
      final itemPath = indexPath(path, index);
      final item = asJsonMap(value[index]);
      if (item == null) {
        issues.add(PluginIssue(itemPath, 'section.actions 的每一项必须是节点对象'));
        continue;
      }
      final rawType = item['type'];
      if (rawType == null) {
        issues.add(
          PluginIssue(childPath(itemPath, 'type'), 'section.actions 节点缺少 type'),
        );
        continue;
      }
      final type = rawType is String ? rawType.trim() : null;
      if (type == 'dialog') {
        issues.add(
          PluginIssue(childPath(itemPath, 'type'), 'section.actions 不允许嵌套 dialog'),
        );
        continue;
      }
      final spec = type == null ? null : kPluginComponents[type];
      if (spec != null && spec.children) {
        issues.add(
          PluginIssue(
            childPath(itemPath, 'type'),
            'section.actions 只支持叶子组件，不能使用容器组件「$type」',
          ),
        );
        continue;
      }
      parseNode(item, itemPath, itemTemplate: itemTemplate);
    }
  }

  void _validateProps(
    String type,
    Map<String, Object?> map,
    String path, {
    required bool itemTemplate,
  }) {
    _checkLayout(map, path, type, itemTemplate: itemTemplate);
    switch (type) {
      case 'column':
        _checkGap(map, path, itemTemplate: itemTemplate);
        _checkEnum(map, 'align', kAlignTokens, path);
        _checkEnum(map, 'justify', kJustifyTokens, path);
        _checkHexOrBinding(map, 'background', path);
      case 'row':
        _checkGap(map, path, itemTemplate: itemTemplate);
        _checkEnum(map, 'align', kAlignTokens, path);
        _checkEnum(map, 'justify', kJustifyTokens, path);
        _checkBool(map, 'wrap', path);
        _checkBoolOrBinding(map, 'shrink', path, itemTemplate: itemTemplate);
        _checkHexOrBinding(map, 'background', path);
      case 'section':
        _checkStringOrBinding(
          map,
          'title',
          path,
          required: true,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'description',
          path,
          maxRunes: 200,
          itemTemplate: itemTemplate,
        );
        _checkGap(map, path, itemTemplate: itemTemplate);
        _checkHexOrBinding(map, 'background', path);
        _checkBoolOrBinding(
          map,
          'collapsible',
          path,
          itemTemplate: itemTemplate,
        );
        final collapsedBind = map['collapsedBind'];
        if (collapsedBind != null) {
          if (collapsedBind is! String ||
              !isValidBindingPath(
                collapsedBind.trim(),
                roots: const <String>{'form', 'local'},
              )) {
            issues.add(
              PluginIssue(
                childPath(path, 'collapsedBind'),
                'section.collapsedBind 必须是 form.* / local.* 绑定',
              ),
            );
          }
        }
        _checkSectionActions(
          map['actions'],
          childPath(path, 'actions'),
          itemTemplate: itemTemplate,
        );
      case 'tabs':
        final rawBind = map['bind'];
        if (rawBind != null) {
          if (rawBind is! String ||
              !isValidBindingPath(
                rawBind.trim(),
                roots: const <String>{'form', 'local'},
              )) {
            issues.add(
              PluginIssue(
                childPath(path, 'bind'),
                'tabs.bind 必须是 form.* / local.* 绑定（用于持久化选中下标）',
              ),
            );
          }
        }
        _checkGap(map, path, itemTemplate: itemTemplate);
      case 'tab':
        _checkStringOrBinding(
          map,
          'label',
          path,
          required: true,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'icon',
          kActionIcons,
          path,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'badge',
          path,
          maxRunes: 20,
          itemTemplate: itemTemplate,
        );
      case 'divider':
        break;
      case 'spacer':
        _checkEnumOrBinding(
          map,
          'size',
          kSpacerSizes,
          path,
          itemTemplate: itemTemplate,
        );
      case 'text':
        _checkValue(map['text'], childPath(path, 'text'), allowLiteral: true);
        _checkEnumOrBinding(
          map,
          'tone',
          kToneTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkHexOrBinding(map, 'color', path);
        _checkEnumOrBinding(
          map,
          'size',
          kSizeTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'weight',
          kWeightTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'align',
          kAlignTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkIntOrBinding(
          map,
          'maxLines',
          path,
          min: 1,
          max: 10,
          itemTemplate: itemTemplate,
        );
        _checkBinding(
          map['fontFamily'],
          childPath(path, 'fontFamily'),
          roots: _propBindRoots(itemTemplate),
        );
        _checkBinding(
          map['fontSize'],
          childPath(path, 'fontSize'),
          roots: _propBindRoots(itemTemplate),
        );
        _checkBoolOrBinding(map, 'autoFit', path, itemTemplate: itemTemplate);
        _checkBoolOrBinding(map, 'selectable', path, itemTemplate: itemTemplate);
        _checkNumberOrBinding(
          map,
          'lineHeight',
          path,
          min: 0.5,
          max: 4.0,
          itemTemplate: itemTemplate,
        );
        _checkNumberOrBinding(
          map,
          'letterSpacing',
          path,
          min: -5,
          max: 20,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'href',
          path,
          maxRunes: 500,
          itemTemplate: itemTemplate,
        );
        final rawHref = map['href'];
        if (rawHref is String) {
          final href = rawHref.trim();
          if (href.isEmpty ||
              (!href.startsWith('http://') && !href.startsWith('https://'))) {
            issues.add(
              PluginIssue(
                childPath(path, 'href'),
                'href 只允许以 http:// 或 https:// 开头的地址',
              ),
            );
          }
        }
        _checkEnumOrBinding(
          map,
          'overflow',
          const <String>{'ellipsis', 'clip', 'fade', 'visible'},
          path,
          itemTemplate: itemTemplate,
        );
      case 'status':
        _checkValue(map['text'], childPath(path, 'text'), allowLiteral: true);
        _checkEnumOrBinding(
          map,
          'tone',
          kToneTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'icon',
          kStatusIcons,
          path,
          itemTemplate: itemTemplate,
        );
        _checkHexOrBinding(map, 'color', path);
      case 'progress':
        final raw = map['value'];
        if (raw != null && raw is! num) {
          _checkBinding(
            raw,
            childPath(path, 'value'),
            roots: const <String>{'state', 'form', 'ui'},
          );
        } else if (raw is num && (raw < 0 || raw > 1)) {
          issues.add(
            PluginIssue(childPath(path, 'value'), 'progress.value 必须在 0~1'),
          );
        }
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'tone',
          kToneTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkHexOrBinding(map, 'color', path);
        _checkNumberOrBinding(
          map,
          'thickness',
          path,
          min: 1,
          max: 24,
          itemTemplate: itemTemplate,
        );
        _checkBoolOrBinding(map, 'animate', path, itemTemplate: itemTemplate);
      case 'keyValue':
        _checkKeyValueItems(map['items'], childPath(path, 'items'));
        _checkBoolOrBinding(map, 'animate', path, itemTemplate: itemTemplate);
      case 'image':
        final src = map['src'];
        if (src is String) {
          if (!isValidRelativePath(src)) {
            issues.add(
              PluginIssue(childPath(path, 'src'), 'image.src 必须是包内相对路径'),
            );
          }
        } else if (src != null) {
          // 允许绑定宿主生成的数据 URL（例如二维码 PNG 的 data:image/...）；
          // 列表项里还可以绑定 `item.*`（站点图标等）。
          _checkBinding(
            src,
            childPath(path, 'src'),
            roots: _propBindRoots(itemTemplate),
          );
        }
        _checkEnumOrBinding(
          map,
          'height',
          kSpacerSizes,
          path,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'fit',
          kImageFits,
          path,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'errorText',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        final aspectRatio = map['aspectRatio'];
        if (aspectRatio != null) {
          final aspectPath = childPath(path, 'aspectRatio');
          if (aspectRatio is Map) {
            _checkBinding(
              aspectRatio,
              aspectPath,
              roots: _propBindRoots(itemTemplate),
            );
          } else if (aspectRatio is! num) {
            issues.add(
              PluginIssue(
                aspectPath,
                'image.aspectRatio 必须是 0.1–10 的数值或 state/form 绑定',
              ),
            );
          } else if (aspectRatio < 0.1 || aspectRatio > 10) {
            issues.add(
              PluginIssue(aspectPath, 'image.aspectRatio 必须在 0.1–10 之间'),
            );
          }
        }
        _checkEnum(
          map,
          'radius',
          const <String>{'none', 'xs', 'sm', 'md', 'lg'},
          path,
        );
        final width = map['width'];
        if (width != null) {
          final widthPath = childPath(path, 'width');
          if (width is String) {
            if (!kImageWidthTokens.contains(width)) {
              issues.add(
                PluginIssue(
                  widthPath,
                  'image.width 只能是 ${kImageWidthTokens.join(' / ')} 或 0–4096 的数值',
                ),
              );
            }
          } else if (width is num) {
            if (width < 0 || width > 4096) {
              issues.add(PluginIssue(widthPath, 'image.width 数值必须在 0–4096 之间'));
            }
          } else {
            issues.add(
              PluginIssue(
                widthPath,
                'image.width 只能是 ${kImageWidthTokens.join(' / ')} 或 0–4096 的数值',
              ),
            );
          }
        }
      case 'list':
        _checkBinding(
          map['items'],
          childPath(path, 'items'),
          roots: const <String>{'state', 'env', 'form'},
        );
        final item = map['item'];
        if (item != null) {
          final node = parseNode(
            item,
            childPath(path, 'item'),
            itemTemplate: true,
          );
          if (node == null) {
            issues.add(PluginIssue(childPath(path, 'item'), 'list.item 必须是节点'));
          }
        }
        _checkStringOrBinding(
          map,
          'emptyText',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkString(map, 'keyField', path, maxRunes: 40);
        _checkString(map, 'itemsKey', path, maxRunes: 40);
        _checkBinding(
          map['loadingBind'],
          childPath(path, 'loadingBind'),
          roots: const <String>{'state', 'form', 'ui', 'env'},
        );
        _checkInt(map, 'pageSize', path, min: 1, max: 200);
        _checkString(map, 'sortBy', path, maxRunes: 64, required: true);
        _checkEnum(
          map,
          'sortOrder',
          const <String>{'asc', 'desc'},
          path,
        );
        final searchBind = map['searchBind'];
        if (searchBind != null) {
          if (searchBind is! String ||
              !isValidBindingPath(
                searchBind.trim(),
                roots: const <String>{'form', 'local'},
              )) {
            issues.add(
              PluginIssue(
                childPath(path, 'searchBind'),
                'list.searchBind 必须是 form.* / local.* 绑定',
              ),
            );
          }
        }
        final searchFields = map['searchFields'];
        if (searchFields != null) {
          final fieldsPath = childPath(path, 'searchFields');
          final fieldList = asJsonList(searchFields);
          if (fieldList == null) {
            issues.add(PluginIssue(fieldsPath, 'searchFields 必须是数组'));
          } else {
            if (fieldList.length > 16) {
              issues.add(PluginIssue(fieldsPath, 'searchFields 最多 16 项'));
            }
            for (var index = 0; index < fieldList.length; index++) {
              final fieldPath = indexPath(fieldsPath, index);
              final field = fieldList[index];
              if (field is! String || field.trim().isEmpty) {
                issues.add(
                  PluginIssue(fieldPath, 'searchFields 每项必须是非空字符串'),
                );
                continue;
              }
              if (field.trim().runes.length > 64) {
                issues.add(
                  PluginIssue(fieldPath, 'searchFields 每项最多 64 个字符'),
                );
              }
            }
          }
        }
        final source = map['source'];
        if (source != null) {
          parseAction(source, childPath(path, 'source'));
          if (map['items'] != null) {
            issues.add(
              PluginIssue(
                childPath(path, 'source'),
                'list.source 与 list.items 不能同时使用',
              ),
            );
          }
        } else if (map['items'] == null) {
          issues.add(PluginIssue(path, 'list 需要 items 或 source 之一'));
        }
      case 'textField':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 120,
          itemTemplate: itemTemplate,
        );
        _checkInt(map, 'maxLength', path, min: 1, max: 4000);
        _checkInt(map, 'minLength', path, min: 0, max: 4000);
        _checkPattern(map, path);
        _checkBool(map, 'multiline', path);
        _checkBool(map, 'enabled', path);
        _checkBool(map, 'required', path);
        _checkBool(map, 'secret', path);
        _checkBoolOrBinding(map, 'autofocus', path, itemTemplate: itemTemplate);
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'codeEditor':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 120,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'enabled', path);
        _checkBool(map, 'required', path);
        _checkInt(map, 'minLines', path, min: 3, max: 200);
        _checkInt(map, 'maxLines', path, min: 3, max: 200);
        _checkInt(map, 'minLength', path, min: 0, max: 4000);
        _checkInt(map, 'maxLength', path, min: 1, max: 4000);
        _checkPattern(map, path);
      case 'dataGrid':
        _checkBinding(
          map['rows'],
          childPath(path, 'rows'),
          roots: const <String>{'state', 'env', 'form'},
        );
        final columns = map['columns'];
        final columnsBind = map['columnsBind'];
        if (columns == null && columnsBind == null) {
          issues.add(
            PluginIssue(path, 'dataGrid 需要 columns 或 columnsBind 至少一个'),
          );
        }
        if (columns != null) {
          _checkDataGridColumns(columns, childPath(path, 'columns'));
        }
        _checkBinding(
          columnsBind,
          childPath(path, 'columnsBind'),
          roots: const <String>{'state', 'env'},
        );
        _checkStringOrBinding(
          map,
          'emptyText',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        final selectBind = map['selectBind'];
        if (selectBind != null) {
          if (selectBind is! String ||
              !isValidBindingPath(
                selectBind.trim(),
                roots: const <String>{'form', 'local'},
              )) {
            issues.add(
              PluginIssue(
                childPath(path, 'selectBind'),
                'dataGrid.selectBind 必须是 form.* / local.* 绑定',
              ),
            );
          }
        }
        _checkDataGridActions(map['rowActions'], childPath(path, 'rowActions'));
        _checkInt(map, 'pageSize', path, min: 1, max: 200);
        parseAction(map['onRowTap'], childPath(path, 'onRowTap'));
        _checkString(map, 'sortBy', path, maxRunes: 64, required: true);
        _checkEnum(
          map,
          'sortOrder',
          const <String>{'asc', 'desc'},
          path,
        );
        _checkBoolOrBinding(
          map,
          'stickyHeader',
          path,
          itemTemplate: itemTemplate,
        );
      case 'keyGrid':
        _checkKeyGrid(map, path);
      case 'dynamicForm':
        if (itemTemplate) {
          issues.add(
            PluginIssue(
              path,
              'dynamicForm 不能出现在 list.item / repeater.item 模板里',
            ),
          );
        }
        _checkBinding(
          map['fields'],
          childPath(path, 'fields'),
          roots: const <String>{'state', 'env', 'form'},
        );
        final rawBind = map['bind'];
        if (rawBind is! String ||
            !isValidBindingPath(
              rawBind.trim(),
              roots: const <String>{'form', 'local'},
            )) {
          issues.add(
            PluginIssue(
              childPath(path, 'bind'),
              'dynamicForm.bind 必须是 form.* / local.* 绑定（字段值写到 bind.<key>）',
            ),
          );
        }
        _checkStringOrBinding(
          map,
          'emptyText',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkGap(map, path, itemTemplate: itemTemplate);
      case 'numberField':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkNumber(map, 'min', path);
        _checkNumber(map, 'max', path);
        _checkNumber(map, 'step', path);
        _checkStringOrBinding(
          map,
          'suffix',
          path,
          maxRunes: 20,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        _checkBoolOrBinding(map, 'stepper', path, itemTemplate: itemTemplate);
      case 'chips':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkOptions(
          map['options'],
          childPath(path, 'options'),
          itemTemplate: itemTemplate,
        );
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'select':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        _checkOptions(
          map['options'],
          childPath(path, 'options'),
          itemTemplate: itemTemplate,
        );
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'switch':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'description',
          path,
          maxRunes: 120,
          itemTemplate: itemTemplate,
        );
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'checkbox':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'description',
          path,
          maxRunes: 120,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'segmented':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkOptions(
          map['options'],
          childPath(path, 'options'),
          itemTemplate: itemTemplate,
        );
      case 'radioGroup':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        _checkOptions(
          map['options'],
          childPath(path, 'options'),
          itemTemplate: itemTemplate,
        );
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'badge':
        _checkStringOrBinding(
          map,
          'label',
          path,
          required: true,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'tone',
          const <String>{
            'neutral',
            'primary',
            'success',
            'warning',
            'error',
          },
          path,
          itemTemplate: itemTemplate,
        );
      case 'datePicker':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'timePicker':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'placeholder',
          path,
          maxRunes: 80,
          itemTemplate: itemTemplate,
        );
        _checkBool(map, 'required', path);
        parseAction(map['onChange'], childPath(path, 'onChange'));
      case 'grid':
        final rawColumns = map['columns'];
        if (rawColumns != null) {
          final columnsPath = childPath(path, 'columns');
          if (rawColumns is Map) {
            _checkBinding(
              rawColumns,
              columnsPath,
              roots: _propBindRoots(itemTemplate),
            );
          } else if (rawColumns is! num ||
              rawColumns != rawColumns.roundToDouble() ||
              rawColumns < 1 ||
              rawColumns > 12) {
            issues.add(
              PluginIssue(columnsPath, 'grid.columns 必须是 1–12 的整数或 state/form 绑定'),
            );
          }
        }
        _checkGap(map, path, itemTemplate: itemTemplate);
      case 'dialog':
        if (itemTemplate) {
          issues.add(
            PluginIssue(path, 'dialog 不能出现在 list.item / repeater.item 模板里'),
          );
        }
        final rawBind = map['bind'];
        if (rawBind is! String ||
            !isValidBindingPath(
              rawBind.trim(),
              roots: const <String>{'form', 'local'},
            )) {
          issues.add(
            PluginIssue(
              childPath(path, 'bind'),
              'dialog.bind 必须是 form.* / local.* 绑定（关闭时写回 false）',
            ),
          );
        }
        _checkStringOrBinding(
          map,
          'title',
          path,
          required: true,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'description',
          path,
          maxRunes: 200,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'closeLabel',
          path,
          maxRunes: 20,
          itemTemplate: itemTemplate,
        );
        _checkGap(map, path, itemTemplate: itemTemplate);
        _checkEnumOrBinding(
          map,
          'size',
          kDialogSizeTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkDialogActions(map['actions'], childPath(path, 'actions'));
      case 'repeater':
        _checkBind(map, path, itemTemplate: itemTemplate);
        _checkInt(map, 'minItems', path, min: 1, max: 100);
        _checkInt(map, 'maxItems', path, min: 1, max: 100);
        _checkInt(map, 'itemMaxLength', path, min: 1, max: 4000);
        _checkStringOrBinding(
          map,
          'addLabel',
          path,
          maxRunes: 20,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'removeLabel',
          path,
          maxRunes: 20,
          itemTemplate: itemTemplate,
        );
        final item = map['item'];
        if (item != null) {
          final node = parseNode(
            item,
            childPath(path, 'item'),
            itemTemplate: true,
          );
          if (node == null) {
            issues.add(
              PluginIssue(childPath(path, 'item'), 'repeater.item 必须是节点'),
            );
          } else {
            if (!kRepeaterItemComponents.contains(node.type)) {
              issues.add(
                PluginIssue(
                  childPath(path, 'item'),
                  'repeater.item 只支持 ${kRepeaterItemComponents.join(' / ')}',
                ),
              );
            }
            final bind = node.props['bind'];
            if (bind != 'item') {
              issues.add(
                PluginIssue(
                  childPath(path, 'item.bind'),
                  'repeater.item 的 bind 必须是「item」',
                ),
              );
            }
          }
        }
      case 'button':
        _checkStringOrBinding(
          map,
          'label',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'variant',
          kVariantTokens,
          path,
          itemTemplate: itemTemplate,
        );
        _checkEnumOrBinding(
          map,
          'icon',
          kActionIcons,
          path,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'tooltip',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkStringOrBinding(
          map,
          'busyLabel',
          path,
          maxRunes: 40,
          itemTemplate: itemTemplate,
        );
        _checkBoolOrBinding(map, 'compact', path, itemTemplate: itemTemplate);
        _checkBoolOrBinding(map, 'validate', path, itemTemplate: itemTemplate);
        _checkEnumOrBinding(
          map,
          'size',
          kButtonSizeTokens,
          path,
          itemTemplate: itemTemplate,
        );
        final hasLabel =
            map['label'] is Map ||
            (map['label'] is String &&
                (map['label'] as String).trim().isNotEmpty);
        if (!hasLabel && map['icon'] == null) {
          issues.add(
            PluginIssue(childPath(path, 'label'), '按钮需要 label，或至少提供 icon'),
          );
        }
        final confirm = map['confirm'];
        if (confirm != null) {
          _checkConfirm(confirm, childPath(path, 'confirm'));
        }
      default:
        break;
    }
  }

  void _checkKeyGrid(Map<String, Object?> map, String path) {
    final keys = map['keys'];
    if (keys is Map) {
      _checkBinding(
        keys,
        childPath(path, 'keys'),
        roots: const <String>{'state', 'env', 'form'},
      );
    } else if (keys is! List) {
      issues.add(PluginIssue(childPath(path, 'keys'), 'keyGrid.keys 必须是数组或绑定'));
    } else {
      for (var index = 0; index < keys.length; index++) {
        final item = asJsonMap(keys[index]);
        final itemPath = indexPath(childPath(path, 'keys'), index);
        if (item == null) {
          issues.add(PluginIssue(itemPath, 'keyGrid.keys 的每一项必须是对象'));
          continue;
        }
        _warnUnknownKeys(
          item,
          const <String>{'id', 'label', 'x', 'y', 'w', 'h', 'kind'},
          itemPath,
          issues,
        );
        _checkString(item, 'id', itemPath, required: true, maxRunes: 40);
        _checkString(item, 'label', itemPath, maxRunes: 16);
        for (final key in const <String>['x', 'y', 'w', 'h']) {
          final value = item[key];
          if (value != null && (value is! num || value < 0 || value > 1000)) {
            issues.add(
              PluginIssue(
                childPath(itemPath, key),
                'keyGrid.$key 必须是 0~1000 的数值',
              ),
            );
          }
        }
        _checkString(item, 'kind', itemPath, maxRunes: 16);
      }
    }
    final columns = map['columns'];
    if (columns != null && (columns is! int || columns < 1 || columns > 200)) {
      issues.add(
        PluginIssue(
          childPath(path, 'columns'),
          'keyGrid.columns 必须是 1~200 的整数',
        ),
      );
    }
    final rows = map['rows'];
    if (rows != null && (rows is! num || rows <= 0 || rows > 40)) {
      issues.add(
        PluginIssue(childPath(path, 'rows'), 'keyGrid.rows 必须是 0~40 的数值'),
      );
    }
    _checkString(map, 'emptyText', path, maxRunes: 80);
    final active = map['active'];
    if (active != null) {
      final activeMap = asJsonMap(active);
      if (activeMap == null) {
        issues.add(
          PluginIssue(childPath(path, 'active'), 'keyGrid.active 必须是对象'),
        );
      } else {
        _warnUnknownKeys(
          activeMap,
          const <String>{'session', 'field', 'bind'},
          childPath(path, 'active'),
          issues,
        );
        final session = activeMap['session'];
        final bind = activeMap['bind'];
        if (session == null && bind == null) {
          issues.add(
            PluginIssue(
              childPath(path, 'active'),
              'keyGrid.active 需要 session 或 bind 之一',
            ),
          );
        }
        if (session != null) {
          final sessionPath = childPath(childPath(path, 'active'), 'session');
          if (session is Map) {
            _checkBinding(
              session,
              sessionPath,
              roots: const <String>{'state', 'form'},
            );
          } else {
            _checkValue(session, sessionPath, allowLiteral: true);
          }
        }
        if (bind != null) {
          final bindPath = childPath(childPath(path, 'active'), 'bind');
          if (bind is Map) {
            _checkBinding(
              bind,
              bindPath,
              roots: const <String>{'state', 'form'},
            );
          } else {
            _checkValue(bind, bindPath, allowLiteral: true);
          }
        }
        _checkString(
          activeMap,
          'field',
          childPath(path, 'active'),
          maxRunes: 40,
        );
      }
    }
    parseAction(map['onPress'], childPath(path, 'onPress'));
  }

  void _checkDataGridColumns(Object? value, String path) {
    final list = asJsonList(value);
    if (list == null) {
      issues.add(PluginIssue(path, 'columns 必须是数组'));
      return;
    }
    if (list.isEmpty) {
      issues.add(PluginIssue(path, 'columns 至少有一列'));
      return;
    }
    final seen = <String>{};
    for (var index = 0; index < list.length; index++) {
      final itemPath = indexPath(path, index);
      final item = asJsonMap(list[index]);
      if (item == null) {
        issues.add(PluginIssue(itemPath, '列定义必须是对象'));
        continue;
      }
      final key = readString(
        item,
        'key',
        path: itemPath,
        issues: issues,
        required: true,
        maxRunes: 40,
      );
      readString(
        item,
        'label',
        path: itemPath,
        issues: issues,
        required: true,
        maxRunes: 40,
      );
      _checkEnum(item, 'align', kAlignTokens, itemPath);
      _checkEnum(item, 'format', kBindingFormats, itemPath);
      final width = item['width'];
      if (width != null &&
          (width is! num || width < 40 || width > 1200)) {
        issues.add(
          PluginIssue(
            childPath(itemPath, 'width'),
            '列宽 width 必须是 40–1200 的数值',
          ),
        );
      }
      final sortable = item['sortable'];
      if (sortable != null && sortable is! bool) {
        issues.add(
          PluginIssue(
            childPath(itemPath, 'sortable'),
            '列 sortable 必须是布尔值',
          ),
        );
      }
      if (key != null && !seen.add(key)) {
        issues.add(
          PluginIssue(
            childPath(itemPath, 'key'),
            '列 key 重复',
            severity: PluginIssueSeverity.warning,
          ),
        );
      }
      _warnUnknownKeys(
        item,
        const <String>{'key', 'label', 'align', 'format', 'width', 'sortable'},
        itemPath,
        issues,
      );
    }
  }

  void _checkDataGridActions(Object? value, String path) {
    if (value == null) {
      return;
    }
    final list = asJsonList(value);
    if (list == null) {
      issues.add(PluginIssue(path, 'rowActions 必须是数组'));
      return;
    }
    for (var index = 0; index < list.length; index++) {
      final itemPath = indexPath(path, index);
      final item = asJsonMap(list[index]);
      if (item == null) {
        issues.add(PluginIssue(itemPath, '行操作必须是对象'));
        continue;
      }
      if (item.containsKey('type')) {
        final rawType = item['type'];
        final type = rawType is String ? rawType.trim() : null;
        final spec = type == null ? null : kPluginComponents[type];
        if (spec != null && spec.children) {
          issues.add(
            PluginIssue(
              childPath(itemPath, 'type'),
              'rowActions 只支持叶子组件，不能使用容器组件「$type」',
            ),
          );
        }
        parseNode(item, itemPath, itemTemplate: true);
        continue;
      }
      _checkString(item, 'label', itemPath, required: true, maxRunes: 20);
      _checkEnum(item, 'variant', kVariantTokens, itemPath);
      if (item['onTap'] == null) {
        issues.add(PluginIssue(childPath(itemPath, 'onTap'), '行操作缺少 onTap'));
      } else {
        parseAction(item['onTap'], childPath(itemPath, 'onTap'));
      }
      final confirm = item['confirm'];
      if (confirm != null) {
        _checkConfirm(confirm, childPath(itemPath, 'confirm'));
      }
      if (item['disabledIf'] != null) {
        parseCondition(item['disabledIf'], childPath(itemPath, 'disabledIf'));
      }
      _warnUnknownKeys(
        item,
        const <String>{'label', 'variant', 'onTap', 'confirm', 'disabledIf'},
        itemPath,
        issues,
      );
    }
  }

  void _checkPattern(Map<String, Object?> map, String path) {
    final raw = map['pattern'];
    if (raw == null) {
      return;
    }
    final pattern = readString(
      map,
      'pattern',
      path: path,
      issues: issues,
      maxRunes: 200,
    );
    if (pattern == null) {
      return;
    }
    try {
      RegExp(pattern);
    } catch (_) {
      issues.add(
        PluginIssue(
          childPath(path, 'pattern'),
          '「pattern」不是合法的正则表达式',
        ),
      );
    }
  }

  void _checkBind(
    Map<String, Object?> map,
    String path, {
    required bool itemTemplate,
  }) {
    final raw = map['bind'];
    if (raw == null) {
      return;
    }
    if (raw is! String) {
      issues.add(PluginIssue(childPath(path, 'bind'), 'bind 必须是字符串'));
      return;
    }
    final roots = itemTemplate
        ? const <String>{'form', 'local', 'item'}
        : const <String>{'form', 'local'};
    final normalized = raw.trim();
    // repeater 的模板叶子用 `bind: "item"` 表示「当前这一项」，只有一段路径。
    final valid =
        (itemTemplate && normalized == 'item') ||
        isValidBindingPath(normalized, roots: roots);
    if (!valid) {
      issues.add(
        PluginIssue(
          childPath(path, 'bind'),
          'bind「$raw」不合法；输入组件只能绑定 ${roots.join(' / ')}',
        ),
      );
    }
  }

  void _checkValue(Object? value, String path, {required bool allowLiteral}) {
    if (value == null) {
      return;
    }
    if (value is String) {
      if (!allowLiteral) {
        issues.add(PluginIssue(path, '这里只接受绑定对象'));
      }
      return;
    }
    if (value is num || value is bool) {
      issues.add(PluginIssue(path, '这里只接受字符串或绑定对象'));
      return;
    }
    _checkBinding(value, path);
  }

  void _checkBinding(Object? value, String path, {Set<String>? roots}) {
    if (value == null) {
      return;
    }
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, '绑定必须是 {bind, format?} 对象'));
      return;
    }
    final bind = readString(
      map,
      'bind',
      path: path,
      issues: issues,
      required: true,
    );
    if (bind != null &&
        !isValidBindingPath(bind, roots: roots ?? kBindingRoots)) {
      issues.add(PluginIssue(childPath(path, 'bind'), '绑定路径「$bind」不合法'));
    }
    final format = readString(
      map,
      'format',
      path: path,
      issues: issues,
      maxRunes: 20,
    );
    if (format != null && !kBindingFormats.contains(format)) {
      issues.add(
        PluginIssue(
          childPath(path, 'format'),
          '未知格式化器「$format」，可用：${kBindingFormats.join(' / ')}',
        ),
      );
    }
    _warnUnknownKeys(map, const <String>{'bind', 'format'}, path, issues);
  }

  void _checkKeyValueItems(Object? value, String path) {
    if (value == null) {
      return;
    }
    final list = asJsonList(value);
    if (list == null) {
      issues.add(PluginIssue(path, 'items 必须是数组'));
      return;
    }
    for (var index = 0; index < list.length; index++) {
      final item = asJsonMap(list[index]);
      if (item == null) {
        issues.add(PluginIssue(indexPath(path, index), '每一项必须是对象'));
        continue;
      }
      readString(
        item,
        'label',
        path: indexPath(path, index),
        issues: issues,
        required: true,
        maxRunes: 40,
      );
      final rawValue = item['value'];
      if (rawValue == null) {
        issues.add(
          PluginIssue(childPath(indexPath(path, index), 'value'), '缺少 value'),
        );
      } else if (rawValue is String) {
        // 字符串按字面量处理；需要绑定时用 {bind}。
      } else {
        _checkBinding(rawValue, childPath(indexPath(path, index), 'value'));
      }
      _warnUnknownKeys(
        item,
        const <String>{'label', 'value'},
        indexPath(path, index),
        issues,
      );
    }
  }

  void _checkOptions(Object? value, String path, {bool itemTemplate = false}) {
    if (value == null) {
      return;
    }
    if (value is Map) {
      // 选项可以来自 `state.*`（例如宿主返回的分组枚举），元素形状仍由
      // 渲染器按 `{value,label}` 解析。
      _checkBinding(value, path, roots: _propBindRoots(itemTemplate));
      return;
    }
    final list = asJsonList(value);
    if (list == null) {
      issues.add(PluginIssue(path, 'options 必须是数组或 state/form 绑定'));
      return;
    }
    if (list.isEmpty) {
      issues.add(PluginIssue(path, 'options 至少有一个选项'));
      return;
    }
    final seen = <String>{};
    for (var index = 0; index < list.length; index++) {
      final item = asJsonMap(list[index]);
      if (item == null) {
        issues.add(PluginIssue(indexPath(path, index), '选项必须是对象'));
        continue;
      }
      final label = readString(
        item,
        'label',
        path: indexPath(path, index),
        issues: issues,
        required: true,
        maxRunes: 40,
      );
      final rawValue = item['value'];
      if (rawValue == null) {
        issues.add(
          PluginIssue(childPath(indexPath(path, index), 'value'), '选项缺少 value'),
        );
      } else if (rawValue is! String && rawValue is! num && rawValue is! bool) {
        issues.add(
          PluginIssue(
            childPath(indexPath(path, index), 'value'),
            '选项 value 只能是字符串/数字/布尔',
          ),
        );
      } else {
        final key = '${rawValue.runtimeType}:$rawValue';
        if (!seen.add(key)) {
          issues.add(
            PluginIssue(
              childPath(indexPath(path, index), 'value'),
              '选项 value 重复',
              severity: PluginIssueSeverity.warning,
            ),
          );
        }
      }
      if (label == null) {
        continue;
      }
      _warnUnknownKeys(
        item,
        const <String>{'label', 'value'},
        indexPath(path, index),
        issues,
      );
    }
  }

  void _checkConfirm(Object? value, String path) {
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, 'confirm 必须是对象'));
      return;
    }
    readString(
      map,
      'title',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 40,
    );
    readString(map, 'message', path: path, issues: issues, maxRunes: 200);
    readString(map, 'actionLabel', path: path, issues: issues, maxRunes: 20);
    _warnUnknownKeys(
      map,
      const <String>{'title', 'message', 'actionLabel'},
      path,
      issues,
    );
  }

  PluginUiActionRef? parseAction(
    Object? value,
    String path, {
    bool allowThen = true,
  }) {
    if (value == null) {
      return null;
    }
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, '动作必须是 {action, params?} 对象'));
      return null;
    }
    final action = readString(
      map,
      'action',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 64,
    );
    if (action == null) {
      return null;
    }
    // UI 既可以触发 manifest.uses 里的宿主动作（multi.segment），也可以触发
    // manifest.actions 里的包内脚本动作（允许单段，如 generate）。
    if (!isValidActionId(action) && !isValidScriptActionId(action)) {
      issues.add(PluginIssue(childPath(path, 'action'), '动作 id「$action」不合法'));
    }
    if (allowedActions != null && !allowedActions!.contains(action)) {
      issues.add(
        PluginIssue(
          childPath(path, 'action'),
          '动作「$action」未在 manifest.uses / manifest.actions 中声明',
        ),
      );
    }
    final rawParams = map['params'];
    final params = <String, Object?>{};
    if (rawParams != null) {
      final parsed = asJsonMap(rawParams);
      if (parsed == null) {
        issues.add(PluginIssue(childPath(path, 'params'), 'params 必须是对象'));
      } else {
        params.addAll(parsed);
        _checkActionParams(parsed, childPath(path, 'params'));
      }
    }
    final timeoutMs = _readActionInt(
      map,
      'timeoutMs',
      path,
      min: 100,
      max: 600000,
    );
    final debounceMs = _readActionInt(
      map,
      'debounceMs',
      path,
      min: 0,
      max: 5000,
    );
    final retry = _readActionInt(
      map,
      'retry',
      path,
      min: 0,
      max: 3,
    );
    final thenActions = <PluginUiActionRef>[];
    final rawThen = map['then'];
    if (rawThen != null) {
      final thenPath = childPath(path, 'then');
      if (!allowThen) {
        issues.add(PluginIssue(thenPath, 'then 内不支持嵌套 then'));
      } else if (rawThen is! List) {
        issues.add(PluginIssue(thenPath, 'then 必须是动作数组'));
      } else if (rawThen.isEmpty) {
        issues.add(PluginIssue(thenPath, 'then 数组不能为空'));
      } else {
        if (rawThen.length > 8) {
          issues.add(PluginIssue(thenPath, 'then 最多只能有 8 个动作'));
        }
        for (var index = 0; index < rawThen.length; index++) {
          final itemPath = indexPath(thenPath, index);
          if (asJsonMap(rawThen[index]) == null) {
            issues.add(PluginIssue(itemPath, 'then 数组的每一项必须是动作对象'));
            continue;
          }
          final nested = parseAction(
            rawThen[index],
            itemPath,
            allowThen: false,
          );
          if (nested != null) {
            thenActions.add(nested);
          }
        }
      }
    }
    _warnUnknownKeys(
      map,
      const <String>{
        'action',
        'params',
        'timeoutMs',
        'debounceMs',
        'retry',
        'then',
      },
      path,
      issues,
    );
    return PluginUiActionRef(
      action: action,
      params: params,
      timeoutMs: timeoutMs,
      debounceMs: debounceMs,
      retry: retry,
      then: List<PluginUiActionRef>.unmodifiable(thenActions),
    );
  }

  int? _readActionInt(
    Map<String, Object?> map,
    String key,
    String path, {
    required int min,
    required int max,
  }) {
    final raw = map[key];
    if (raw == null) {
      return null;
    }
    final fieldPath = childPath(path, key);
    if (raw is! num ||
        !raw.isFinite ||
        raw != raw.roundToDouble() ||
        raw < min ||
        raw > max) {
      issues.add(
        PluginIssue(fieldPath, '$key 必须是 $min–$max 的整数'),
      );
      return null;
    }
    return raw.toInt();
  }

  PluginUiRefresh? parseRefresh(Object? value, String path) {
    if (value == null) {
      return null;
    }
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, 'refresh 必须是对象'));
      return null;
    }
    _warnUnknownKeys(
      map,
      const <String>{'intervalSeconds', 'action'},
      path,
      issues,
    );
    final interval = readInt(
      map,
      'intervalSeconds',
      path: path,
      issues: issues,
      required: true,
    );
    if (interval != null && (interval < 1 || interval > 3600)) {
      issues.add(
        PluginIssue(
          childPath(path, 'intervalSeconds'),
          'intervalSeconds 必须是 1–3600 的整数',
        ),
      );
    }
    if (map['action'] == null) {
      issues.add(PluginIssue(childPath(path, 'action'), '缺少必填字段「action」'));
      return null;
    }
    final action = parseAction(map['action'], childPath(path, 'action'));
    if (interval == null ||
        interval < 1 ||
        interval > 3600 ||
        action == null) {
      return null;
    }
    return PluginUiRefresh(intervalSeconds: interval, action: action);
  }

  PluginUiLifecycle parseLifecycle(Object? value, String path) {
    if (value == null) {
      return const PluginUiLifecycle();
    }
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, 'lifecycle 必须是对象'));
      return const PluginUiLifecycle();
    }
    _warnUnknownKeys(
      map,
      const <String>{'show', 'hide', 'dispose', 'suspend', 'resume'},
      path,
      issues,
    );
    return PluginUiLifecycle(
      show: parseAction(map['show'], childPath(path, 'show')),
      hide: parseAction(map['hide'], childPath(path, 'hide')),
      dispose: parseAction(map['dispose'], childPath(path, 'dispose')),
      suspend: parseAction(map['suspend'], childPath(path, 'suspend')),
      resume: parseAction(map['resume'], childPath(path, 'resume')),
    );
  }

  /// 解析事件订阅声明：`subscriptions` 是数组，每项一个订阅。
  ///
  /// 订阅 id 必须页面内唯一（事件负载按 id 落到 `state.events.<id>`）；
  /// `onEvent` 是处理动作，必须在 `manifest.uses` / `manifest.actions` 里声明。
  List<PluginUiSubscription> parseSubscriptions(Object? value, String path) {
    if (value == null) {
      return const <PluginUiSubscription>[];
    }
    final list = asJsonList(value);
    if (list == null) {
      issues.add(PluginIssue(path, 'subscriptions 必须是数组'));
      return const <PluginUiSubscription>[];
    }
    final result = <PluginUiSubscription>[];
    final seen = <String>{};
    for (var index = 0; index < list.length; index++) {
      final itemPath = indexPath(path, index);
      final map = asJsonMap(list[index]);
      if (map == null) {
        issues.add(PluginIssue(itemPath, '订阅必须是对象'));
        continue;
      }
      final id = readString(
        map,
        'id',
        path: itemPath,
        issues: issues,
        required: true,
        maxRunes: 40,
      );
      if (id != null && !RegExp(r'^[a-z0-9_-]{1,40}$').hasMatch(id)) {
        issues.add(
          PluginIssue(childPath(itemPath, 'id'), '订阅 id 只能是小写字母/数字/-/_，最长 40'),
        );
      }
      if (id != null && !seen.add(id)) {
        issues.add(PluginIssue(childPath(itemPath, 'id'), '订阅 id「$id」重复'));
      }
      final source = readString(
        map,
        'source',
        path: itemPath,
        issues: issues,
        required: true,
        maxRunes: 80,
      );
      final channel = readString(
        map,
        'channel',
        path: itemPath,
        issues: issues,
        maxRunes: 80,
      );
      final onEvent = parseAction(
        map['onEvent'],
        childPath(itemPath, 'onEvent'),
      );
      _warnUnknownKeys(
        map,
        const <String>{'id', 'source', 'channel', 'onEvent'},
        itemPath,
        issues,
      );
      if (id == null || source == null) {
        continue;
      }
      result.add(
        PluginUiSubscription(
          id: id,
          source: source.trim(),
          channel: channel?.trim().isEmpty ?? true ? null : channel!.trim(),
          onEvent: onEvent,
        ),
      );
    }
    return result;
  }

  void _checkActionParams(Object? value, String path) {
    if (value is String) {
      final matches = _templatePattern.allMatches(value).toList();
      if (matches.isEmpty) {
        if (value.contains('{{') || value.contains('}}')) {
          issues.add(PluginIssue(path, '字符串模板的 {{ }} 不匹配'));
        }
        return;
      }
      for (final match in matches) {
        _checkTemplateExpression(match.group(1)!.trim(), path);
      }
      final stripped = value.replaceAll(_templatePattern, '');
      if (stripped.contains('{{') || stripped.contains('}}')) {
        issues.add(PluginIssue(path, '字符串模板的 {{ }} 不匹配'));
      }
      return;
    }
    if (value is List) {
      for (var index = 0; index < value.length; index++) {
        _checkActionParams(value[index], indexPath(path, index));
      }
      return;
    }
    final map = asJsonMap(value);
    if (map != null) {
      for (final entry in map.entries) {
        _checkActionParams(entry.value, childPath(path, entry.key));
      }
    }
  }

  static final RegExp _templatePattern = RegExp(r'\{\{([^{}]*)\}\}');

  /// 模板表达式：`路径`，或 `路径 | 转换(参数)`。转换函数来自固定白名单。
  void _checkTemplateExpression(String expression, String path) {
    if (expression.isEmpty) {
      issues.add(PluginIssue(path, '字符串模板不能为空'));
      return;
    }
    final parts = expression.split('|');
    final bindingPath = parts.first.trim();
    if (!isValidBindingPath(bindingPath)) {
      issues.add(PluginIssue(path, '模板绑定路径「$bindingPath」不合法'));
    }
    for (final raw in parts.skip(1)) {
      final transform = raw.trim();
      if (transform.isEmpty) {
        issues.add(PluginIssue(path, '字符串模板里有空的转换'));
        continue;
      }
      final name = transform.contains('(')
          ? transform.substring(0, transform.indexOf('(')).trim()
          : transform;
      if (!RegExp(r'^[a-z]+$').hasMatch(name) ||
          !kTemplateTransforms.contains(name)) {
        issues.add(
          PluginIssue(
            path,
            '模板转换「$transform」不支持；可用 ${kTemplateTransforms.join(' / ')}',
          ),
        );
        continue;
      }
      if (transform.contains('(')) {
        if (!transform.endsWith(')')) {
          issues.add(PluginIssue(path, '模板转换「$transform」括号不匹配'));
          continue;
        }
        final argument = transform
            .substring(transform.indexOf('(') + 1, transform.length - 1)
            .trim();
        if (name == 'default' && argument.isEmpty) {
          issues.add(PluginIssue(path, 'default 需要一个参数'));
        }
      }
    }
  }

  PluginUiCondition? parseCondition(Object? value, String path) {
    return _parseCondition(value, path, 0, _ConditionBudget());
  }

  /// 条件递归解析：`all` / `any` / `not` 组合 + 叶子比较。
  ///
  /// 限制嵌套深度与节点总数，避免插件用组合条件写出指数级求值。
  PluginUiCondition? _parseCondition(
    Object? value,
    String path,
    int depth,
    _ConditionBudget budget,
  ) {
    if (value == null) {
      return null;
    }
    if (depth > 6) {
      issues.add(PluginIssue(path, '条件嵌套超过 6 层'));
      return null;
    }
    if (!budget.take()) {
      issues.add(PluginIssue(path, '条件节点过多（上限 32）'));
      return null;
    }
    final map = asJsonMap(value);
    if (map == null) {
      issues.add(PluginIssue(path, 'visibleIf 必须是对象'));
      return null;
    }
    final compositeKeys = <String>[
      for (final key in const <String>['all', 'any', 'not'])
        if (map.containsKey(key)) key,
    ];
    if (compositeKeys.isNotEmpty) {
      if (compositeKeys.length != 1) {
        issues.add(PluginIssue(path, '组合条件只能有一个 all / any / not'));
        return null;
      }
      final key = compositeKeys.single;
      _warnUnknownKeys(map, <String>{key}, path, issues);
      if (key == 'not') {
        final child = _parseCondition(
          map['not'],
          childPath(path, 'not'),
          depth + 1,
          budget,
        );
        if (child == null) {
          return null;
        }
        return PluginUiCondition(
          op: PluginUiConditionOp.not,
          children: <PluginUiCondition>[child],
        );
      }
      final raw = map[key];
      if (raw is! List || raw.isEmpty) {
        issues.add(PluginIssue(childPath(path, key), '$key 必须是非空数组'));
        return null;
      }
      if (raw.length > 12) {
        issues.add(PluginIssue(childPath(path, key), '$key 最多 12 个子条件'));
        return null;
      }
      final children = <PluginUiCondition>[];
      for (var index = 0; index < raw.length; index++) {
        final child = _parseCondition(
          raw[index],
          indexPath(childPath(path, key), index),
          depth + 1,
          budget,
        );
        if (child != null) {
          children.add(child);
        }
      }
      if (children.isEmpty) {
        return null;
      }
      return PluginUiCondition(
        op: key == 'all' ? PluginUiConditionOp.all : PluginUiConditionOp.any,
        children: children,
      );
    }

    final bindingPath = readString(
      map,
      'path',
      path: path,
      issues: issues,
      required: true,
      maxRunes: 120,
    );
    if (bindingPath != null && !isValidBindingPath(bindingPath)) {
      issues.add(PluginIssue(childPath(path, 'path'), '条件路径「$bindingPath」不合法'));
    } else if (bindingPath != null) {
      _checkEnvBindingPath(bindingPath, childPath(path, 'path'), issues);
    }
    const opKeys = <String>[
      'equals',
      'notEquals',
      'in',
      'exists',
      'empty',
      'gt',
      'gte',
      'lt',
      'lte',
      'contains',
    ];
    final present = <String>[
      for (final key in opKeys)
        if (map.containsKey(key)) key,
    ];
    if (present.length != 1) {
      issues.add(
        PluginIssue(
          path,
          '条件必须且只能有一个操作符（${opKeys.join(' / ')}）或组合 '
          'all / any / not',
        ),
      );
      return null;
    }
    final key = present.single;
    _warnUnknownKeys(map, <String>{'path', key}, path, issues);
    final raw = map[key];
    switch (key) {
      case 'equals':
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.equals,
          value: raw,
        );
      case 'notEquals':
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.notEquals,
          value: raw,
        );
      case 'in':
        if (raw is! List) {
          issues.add(PluginIssue(childPath(path, key), 'in 的值必须是数组'));
          return null;
        }
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.inList,
          value: raw.cast<Object?>(),
        );
      case 'exists':
        if (raw is! bool) {
          issues.add(PluginIssue(childPath(path, key), 'exists 的值必须是布尔'));
          return null;
        }
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.exists,
          value: raw,
        );
      case 'empty':
        if (raw is! bool) {
          issues.add(PluginIssue(childPath(path, key), 'empty 的值必须是布尔'));
          return null;
        }
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.empty,
          value: raw,
        );
      case 'gt':
      case 'gte':
      case 'lt':
      case 'lte':
        if (raw is! num) {
          issues.add(PluginIssue(childPath(path, key), '$key 的值必须是数值'));
          return null;
        }
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.fromId(key)!,
          value: raw,
        );
      case 'contains':
        if (raw is! String && raw is! List) {
          issues.add(PluginIssue(childPath(path, key), 'contains 的值必须是字符串或数组'));
          return null;
        }
        return PluginUiCondition(
          path: bindingPath ?? '',
          op: PluginUiConditionOp.contains,
          value: raw,
        );
      default:
        return null;
    }
  }

  /// 展示类属性允许绑定的数据域：列表项模板里额外允许 `item.*`。
  Set<String> _propBindRoots(bool itemTemplate) => <String>{
    'state',
    'form',
    'local',
    'env',
    if (itemTemplate) 'item',
  };

  /// `transition` 支持简写字符串，也支持
  /// `{type, durationMs, curve, offset, direction}` 对象形式。
  void _checkTransition(Object? raw, String path) {
    if (raw == null) {
      return;
    }
    if (raw is String) {
      if (!kTransitionTokens.contains(raw)) {
        issues.add(
          PluginIssue(path, 'transition 只能是 ${kTransitionTokens.join(' / ')}'),
        );
      }
      return;
    }
    final map = asJsonMap(raw);
    if (map == null) {
      issues.add(PluginIssue(path, 'transition 必须是字符串或对象'));
      return;
    }
    _warnUnknownKeys(
      map,
      const <String>{'type', 'durationMs', 'curve', 'offset', 'direction'},
      path,
      issues,
    );
    final type = map['type'];
    if (type != null &&
        (type is! String || !kTransitionTokens.contains(type))) {
      issues.add(
        PluginIssue(
          childPath(path, 'type'),
          'transition.type 只能是 ${kTransitionTokens.join(' / ')}',
        ),
      );
    }
    final duration = map['durationMs'];
    if (duration != null &&
        (duration is! int || duration < 80 || duration > 600)) {
      issues.add(
        PluginIssue(childPath(path, 'durationMs'), 'durationMs 必须是 80–600 的整数'),
      );
    }
    final curve = map['curve'];
    if (curve != null &&
        (curve is! String || !kTransitionCurves.contains(curve))) {
      issues.add(
        PluginIssue(
          childPath(path, 'curve'),
          'curve 只能是 ${kTransitionCurves.join(' / ')}',
        ),
      );
    }
    final offset = map['offset'];
    if (offset != null && (offset is! num || offset < 0 || offset > 0.5)) {
      issues.add(PluginIssue(childPath(path, 'offset'), 'offset 必须在 0–0.5 之间'));
    }
    final direction = map['direction'];
    if (direction != null &&
        (direction is! String ||
            !const <String>{
              'up',
              'down',
              'left',
              'right',
            }.contains(direction))) {
      issues.add(
        PluginIssue(
          childPath(path, 'direction'),
          'direction 只能是 up/down/left/right',
        ),
      );
    }
  }

  void _checkStringOrBinding(
    Map<String, Object?> map,
    String key,
    String path, {
    bool required = false,
    int? maxRunes,
    bool itemTemplate = false,
  }) {
    final raw = map[key];
    if (raw == null) {
      if (required) {
        issues.add(PluginIssue(childPath(path, key), '缺少必填字段「$key」'));
      }
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }
    if (raw is! String) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」必须是字符串或 state/form 绑定'),
      );
      return;
    }
    if (required && raw.trim().isEmpty) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能为空'));
    }
    if (maxRunes != null && raw.runes.length > maxRunes) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能超过 $maxRunes 个字符'));
    }
  }

  void _checkIntOrBinding(
    Map<String, Object?> map,
    String key,
    String path, {
    int? min,
    int? max,
    bool itemTemplate = false,
  }) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }
    if (raw is! num || raw != raw.roundToDouble()) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」必须是整数或 state/form 绑定'),
      );
      return;
    }
    if (min != null && raw < min) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能小于 $min'));
    }
    if (max != null && raw > max) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能大于 $max'));
    }
  }

  void _checkBoolOrBinding(
    Map<String, Object?> map,
    String key,
    String path, {
    bool itemTemplate = false,
  }) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }
    if (raw is! bool) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」必须是布尔或 state/form 绑定'),
      );
    }
  }

  void _checkNumberOrBinding(
    Map<String, Object?> map,
    String key,
    String path, {
    num? min,
    num? max,
    bool itemTemplate = false,
  }) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }
    if (raw is! num) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」必须是数值或 state/form 绑定'),
      );
      return;
    }
    if (min != null && raw < min) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能小于 $min'));
    }
    if (max != null && raw > max) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能大于 $max'));
    }
  }

  void _checkEnum(
    Map<String, Object?> map,
    String key,
    Set<String> allowed,
    String path,
  ) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is! String || !allowed.contains(raw)) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」只能是 ${allowed.join(' / ')}'),
      );
    }
  }

  /// 样式 token 既可以是字面量，也可以绑定 `state.*` / `form.*`。
  ///
  /// 绑定只允许取回白名单里的 token（例如 `state.tone` 返回 `warning`），
  /// 由宿主渲染器再做一次兜底。
  void _checkEnumOrBinding(
    Map<String, Object?> map,
    String key,
    Set<String> allowed,
    String path, {
    bool itemTemplate = false,
  }) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: _propBindRoots(itemTemplate),
      );
      return;
    }

    if (raw is! String || !allowed.contains(raw)) {
      issues.add(
        PluginIssue(childPath(path, key), '「$key」只能是 ${allowed.join(' / ')}'),
      );
    }
  }

  /// 颜色既可以是 `#RRGGBB` 字面量，也可以绑定 `state.*` / `form.*`。
  ///
  /// 允许六位 RGB 与八位 RGBA（`#RRGGBBAA`）：卡片底色常需要在宿主表面上
  /// 叠一层半透明强调色，只给不透明色时插件只能自己假定底色去混。
  void _checkHexOrBinding(Map<String, Object?> map, String key, String path) {
    final raw = map[key];
    if (raw == null) {
      return;
    }
    if (raw is Map) {
      _checkBinding(
        raw,
        childPath(path, key),
        roots: const <String>{'state', 'form'},
      );
      return;
    }
    if (raw is! String || !_hexColorPattern.hasMatch(raw.trim())) {
      issues.add(
        PluginIssue(
          childPath(path, key),
          '「$key」必须是 #RRGGBB / #RRGGBBAA 颜色或 state/form 绑定',
        ),
      );
    }
  }

  void _checkString(
    Map<String, Object?> map,
    String key,
    String path, {
    bool required = false,
    int? maxRunes,
  }) {
    final value = readString(
      map,
      key,
      path: path,
      issues: issues,
      maxRunes: maxRunes,
    );
    if (required && value != null && value.isEmpty) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能为空'));
    }
  }

  void _checkInt(
    Map<String, Object?> map,
    String key,
    String path, {
    int? min,
    int? max,
  }) {
    final value = readInt(map, key, path: path, issues: issues);
    if (value == null) {
      return;
    }
    if (min != null && value < min) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能小于 $min'));
    }
    if (max != null && value > max) {
      issues.add(PluginIssue(childPath(path, key), '「$key」不能大于 $max'));
    }
  }

  void _checkNumber(Map<String, Object?> map, String key, String path) {
    readNumber(map, key, path: path, issues: issues);
  }

  void _checkBool(Map<String, Object?> map, String key, String path) {
    readBool(map, key, path: path, issues: issues);
  }
}

/// 校验 `env.*` 条件路径：未知字段与已降级字段都给出警告（不阻塞旧包加载）。
void _checkEnvBindingPath(
  String bindingPath,
  String path,
  List<PluginIssue> issues,
) {
  final segments = bindingPath.split('.');
  if (segments.length < 2 || segments.first != 'env') {
    return;
  }
  final field = segments[1];
  if (kPluginDeprecatedEnvFields.contains(field)) {
    issues.add(
      PluginIssue(
        path,
        'env.$field 已降级为兼容字段，新插件请改用 env.viewportClass（页面）或 env.sizeClass（卡片）',
        severity: PluginIssueSeverity.warning,
      ),
    );
    return;
  }
  if (!kPluginUiEnvFields.contains(field)) {
    issues.add(
      PluginIssue(
        path,
        '未知的 env 字段「$field」；可用字段见 ui.schema.json 与插件模板文档',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
}

void _warnUnknownKeys(
  Map<String, Object?> map,
  Set<String> known,
  String path,
  List<PluginIssue> issues,
) {
  for (final key in map.keys) {
    if (!known.contains(key)) {
      issues.add(
        PluginIssue(
          childPath(path, key),
          '未知字段「$key」，将被忽略',
          severity: PluginIssueSeverity.warning,
        ),
      );
    }
  }
}

/// 组合条件的节点预算：一次解析最多 32 个条件节点，避免指数级求值。
final class _ConditionBudget {
  int _remaining = 32;

  bool take() {
    if (_remaining <= 0) {
      return false;
    }
    _remaining--;
    return true;
  }
}

/// 把节点树描述成可读文本，供调试工具 / 日志检查结构、绑定与子节点。
///
/// 输出只包含节点类型、id/key、可见性与标量/绑定属性摘要；不执行任何求值。
String describePluginUiTree(PluginUiNode node, {int maxDepth = 12}) {
  final buffer = StringBuffer();
  void walk(PluginUiNode current, int depth) {
    final pad = '  ' * depth;
    final id = current.id == null ? '' : '#${current.id}';
    final key = current.key == null ? '' : ' key=${current.key}';
    final unknown = current.unknown ? ' [unknown]' : '';
    buffer.writeln('$pad${current.type}$id$key$unknown');
    if (depth >= maxDepth) {
      buffer.writeln('$pad  ...');
      return;
    }
    for (final entry in current.props.entries) {
      final raw = entry.value;
      late String summary;
      if (raw is Map && raw['bind'] is String) {
        summary = '{bind: ${raw['bind']}}';
      } else if (raw is String || raw is num || raw is bool) {
        summary = raw.toString();
      } else if (raw is List) {
        summary = '[${raw.length} items]';
      } else if (raw is Map) {
        summary = '{...}';
      } else if (raw == null) {
        summary = 'null';
      } else {
        summary = raw.toString();
      }
      if (summary.length > 120) {
        summary = '${summary.substring(0, 120)}...';
      }
      buffer.writeln('$pad  ${entry.key}=$summary');
    }
    for (final child in current.children) {
      walk(child, depth + 1);
    }
  }

  walk(node, 0);
  return buffer.toString();
}