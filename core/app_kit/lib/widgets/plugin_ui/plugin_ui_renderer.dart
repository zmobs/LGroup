import 'dart:async';
import 'dart:convert';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_confirm.dart';
import '../../core/design_tokens.dart';
import '../app_loading.dart';
import '../app_skeleton.dart';
import '../code_editor.dart';
import 'plugin_key_grid.dart';
import 'plugin_ui_controller.dart';
import 'plugin_ui_tokens.dart';

/// 把包内相对路径解析成图片；S3 由插件包加载器提供，S2 可以为空。
typedef PluginImageResolver = ImageProvider? Function(String relativePath);

/// 渲染器 `_buildNode` switch 支持的全部组件类型；用于与
/// `kPluginComponents` 做一致性门禁。
const Set<String> kPluginUiRendererComponentTypes = <String>{
  'column',
  'row',
  'section',
  'divider',
  'spacer',
  'text',
  'status',
  'progress',
  'slider',
  'keyValue',
  'image',
  'list',
  'tabs',
  'tab',
  'textField',
  'codeEditor',
  'numberField',
  'select',
  'switch',
  'checkbox',
  'segmented',
  'chips',
  'radioGroup',
  'badge',
  'datePicker',
  'timePicker',
  'grid',
  'dataGrid',
  'keyGrid',
  'dynamicForm',
  'dialog',
  'repeater',
  'button',
};

/// 声明式 UI 渲染器：按 `ui.json` 的节点树构建 Flutter Widget。
///
/// 只认白名单组件；未知组件渲染错误占位，不影响其他节点。
class PluginUiRenderer extends StatelessWidget {
  const PluginUiRenderer({
    super.key,
    required this.pluginId,
    required this.controller,
    required this.node,
    this.imageResolver,
    this.applyRootBackground = true,
  });

  final String pluginId;
  final PluginUiController controller;
  final PluginUiNode node;
  final PluginImageResolver? imageResolver;

  /// 卡片宿主已用 root 的 `background` 铺满整块面板时置 false，
  /// 避免同一底色被画两遍（并产生一层多余圆角裁切）。
  final bool applyRootBackground;

  @override
  Widget build(BuildContext context) {
    if (!controller.isVisible(node.visibleIf)) {
      return const SizedBox.shrink();
    }
    Widget child = _buildNode(context);
    final padding = _paddingValue();
    if (padding != EdgeInsets.zero) {
      child = Padding(padding: padding, child: child);
    }
    final containerDecoration = _containerDecoration(context);
    final hoverBackground = pluginHexColor(_propValue('hoverBackground'));
    final pressedBackground = pluginHexColor(_propValue('pressedBackground'));
    final hasStateBackground =
        hoverBackground != null || pressedBackground != null;
    if (containerDecoration != null && !hasStateBackground) {
      child = DecoratedBox(decoration: containerDecoration, child: child);
    }
    final minWidth = _propNum('minWidth');
    final maxWidth = _propNum('maxWidth');
    final minHeight = _propNum('minHeight');
    final maxHeight = _propNum('maxHeight');
    if (minWidth != null ||
        maxWidth != null ||
        minHeight != null ||
        maxHeight != null) {
      child = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: (minWidth ?? 0).toDouble(),
          maxWidth: (maxWidth ?? double.infinity).toDouble(),
          minHeight: (minHeight ?? 0).toDouble(),
          maxHeight: (maxHeight ?? double.infinity).toDouble(),
        ),
        child: child,
      );
    }
    final width = _num(_props['width']);
    final height = _num(_props['height']);
    if (width != null || height != null) {
      child = SizedBox(
        width: width?.toDouble(),
        height: height?.toDouble(),
        child: child,
      );
    }
    // 通用点击：任意容器/文本/图片都能挂 onTap / onLongPress（button 用自己的）。
    final tapActions = _actionRefs(_props['onTap']);
    final longPressActions = _actionRefs(_props['onLongPress']);
    final tapEnabled =
        node.type != 'button' &&
        (tapActions.isNotEmpty || longPressActions.isNotEmpty);
    if (tapEnabled || hasStateBackground) {
      final disabled = controller.isDisabledBy(
        _conditionFromRaw(_props['disabledIf']),
      );
      final onTap = !tapEnabled || tapActions.isEmpty || disabled
          ? null
          : () => unawaited(_runAction(context, tapActions));
      final onLongPress = !tapEnabled || longPressActions.isEmpty || disabled
          ? null
          : () => unawaited(_runAction(context, longPressActions));
      if (onTap != null || onLongPress != null || hasStateBackground) {
        child = _PluginTappable(
          onTap: onTap,
          onLongPress: onLongPress,
          decoration: hasStateBackground ? containerDecoration : null,
          borderRadius: BorderRadius.circular(_borderRadiusValue()),
          hoverBackground: hoverBackground,
          pressedBackground: pressedBackground,
          child: child,
        );
      }
    }
    final semanticsLabel = _propString('semanticsLabel')?.trim();
    if (semanticsLabel != null && semanticsLabel.isNotEmpty) {
      final tappable =
          node.type == 'button' ||
          tapActions.isNotEmpty ||
          longPressActions.isNotEmpty;
      child = Semantics(
        label: semanticsLabel,
        button: tappable,
        container: true,
        excludeSemantics: true,
        child: child,
      );
    }
    final heroTag = _propString('heroTag')?.trim();
    if (heroTag != null && heroTag.isNotEmpty) {
      child = Hero(tag: heroTag, child: child);
    }
    final transition = _props['transition'];
    final transitionConfig = _TransitionConfig.parse(transition);
    if (transitionConfig != null) {
      return AnimatedSwitcher(
        duration: transitionConfig.duration,
        switchInCurve: transitionConfig.inCurve,
        switchOutCurve: transitionConfig.outCurve,
        transitionBuilder: (switchChild, animation) {
          final faded = FadeTransition(opacity: animation, child: switchChild);
          if (transitionConfig.type != 'slide') {
            return faded;
          }
          final offset = transitionConfig.offset;
          final begin = switch (transitionConfig.direction) {
            'up' => Offset(0, -offset),
            'left' => Offset(-offset, 0),
            'right' => Offset(offset, 0),
            _ => Offset(0, offset),
          };
          return SlideTransition(
            position: Tween<Offset>(begin: begin, end: Offset.zero).animate(
              CurvedAnimation(
                parent: animation,
                curve: transitionConfig.inCurve,
              ),
            ),
            child: faded,
          );
        },
        child: KeyedSubtree(
          key: ValueKey<Object>(_transitionKey()),
          child: child,
        ),
      );
    }
    final key = _nodeKey();
    if (key == null) {
      return child;
    }
    return KeyedSubtree(key: ValueKey<String>(key), child: child);
  }

  /// 过渡动画的切换键：绑定值变化时换 key 才会触发 AnimatedSwitcher。
  Object _transitionKey() {
    for (final name in const <String>[
      'text',
      'label',
      'value',
      'background',
      'color',
    ]) {
      final raw = _props[name];
      if (raw == null) {
        continue;
      }
      final resolved = controller.resolveNodeValue(raw);
      if (resolved != null) {
        return '$name:$resolved';
      }
    }
    return _nodeKey() ?? node.type;
  }

  /// 节点身份优先级：显式 `key`（同层唯一，由 `plugin_core` 协议校验）>
  /// `testKey`（测试钩子）> `id`。
  String? _nodeKey() {
    final explicit = node.key?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return 'plugin:$pluginId:key:$explicit';
    }
    final testKey = node.testKey;
    if (testKey != null) {
      return 'plugin:$pluginId:$testKey';
    }
    final nodeId = node.id;
    return nodeId == null ? null : 'plugin:$pluginId:id:$nodeId';
  }

  Map<String, Object?> get _props => node.props;

  Widget _buildNode(BuildContext context) {
    return switch (node.type) {
      'column' => _buildColumn(context),
      'row' => _buildRow(context),
      'section' => _buildSection(context),
      'divider' => const Divider(height: 1),
      'spacer' => SizedBox(height: pluginGapValue(_propValue('size'))),
      'text' => _buildText(context),
      'status' => _buildStatus(context),
      'progress' => _buildProgress(context),
      'slider' => _buildSlider(context),
      'keyValue' => _buildKeyValue(context),
      'image' => _buildImage(context),
      'list' => _buildList(context),
      'tabs' => _buildTabs(context),
      'tab' => _buildTab(context),
      'textField' => _buildTextField(context),
      'codeEditor' => _buildCodeEditor(context),
      'numberField' => _buildNumberField(context),
      'select' => _buildSelect(context),
      'switch' => _buildSwitch(context),
      'checkbox' => _buildCheckbox(context),
      'segmented' => _buildSegmented(context),
      'chips' => _buildChips(context),
      'radioGroup' => _buildRadioGroup(context),
      'badge' => _buildBadge(context),
      'datePicker' => _buildDatePicker(context),
      'timePicker' => _buildTimePicker(context),
      'grid' => _buildGrid(context),
      'dataGrid' => _buildDataGrid(context),
      'keyGrid' => _buildKeyGrid(context),
      'dynamicForm' => _buildDynamicForm(context),
      'dialog' => _buildDialog(context),
      'repeater' => _buildRepeater(context),
      'button' => _buildButton(context),
      _ => _buildUnknown(context),
    };
  }

  /// 子节点包装：
  ///
  /// - `row` 里写了 `flex` 的子节点按权重瓜分剩余空间；没写 `flex` 的，
  ///   固定尺寸组件（按钮 / 状态 / 图片 / 占位）按自然宽度排布，其余仍按
  ///   弹性处理（文本与表单控件需要能收缩、能换行）。
  /// - `column` 里写了 `flex` 的子节点纵向伸展，仅在高度有界时成立。
  ///
  /// 固定尺寸组件此前一律被包进 `Flexible(fit: loose)`（默认 flex=1），于是
  /// 尾部图标按钮被塞进右半区的左端、落在卡片正中，正文只剩一半宽度。
  List<Widget> _visibleChildren(
    BuildContext context, {
    bool elasticRow = false,
    bool elasticColumn = false,
    bool shrinkNatural = false,
  }) {
    final result = <Widget>[];
    for (final child in node.children) {
      if (!controller.isVisible(child.visibleIf)) {
        continue;
      }
      final renderer = PluginUiRenderer(
        pluginId: pluginId,
        controller: controller,
        node: child,
        imageResolver: imageResolver,
      );
      final flex = _int(child.props['flex']);
      if (flex != null && (elasticRow || elasticColumn)) {
        result.add(Expanded(flex: flex, child: renderer));
        continue;
      }
      if (elasticRow) {
        if (kPluginNaturalWidthComponents.contains(child.type)) {
          result.add(
            shrinkNatural
                ? Flexible(fit: FlexFit.loose, child: renderer)
                : renderer,
          );
          continue;
        }
        result.add(Flexible(fit: FlexFit.loose, child: renderer));
        continue;
      }
      result.add(renderer);
    }
    return result;
  }

  /// 容器可选的背景色（`background` 支持字面量或绑定）；圆角跟随卡片外框。
  Widget _withBackground(Widget child) {
    if (!applyRootBackground) {
      return child;
    }
    final background = pluginHexColor(
      controller.resolveBoundValue(_props['background']),
    );
    if (background == null) {
      return child;
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: child,
    );
  }

  Widget _buildColumn(BuildContext context) {
    final gap = pluginGapValue(_propValue('gap'));
    return LayoutBuilder(
      builder: (context, constraints) {
        // column 里的 flex 是纵向伸展：只有高度有界时才成立。无界高度
        // （滚动页面）下按普通子节点处理，否则 RenderFlex 会直接断言失败。
        final bounded = constraints.maxHeight.isFinite;
        final children = _visibleChildren(context, elasticColumn: bounded);
        return _withBackground(
          Column(
            mainAxisAlignment: pluginMainAlign(_string(_props['justify'])),
            crossAxisAlignment: pluginCrossAlign(_string(_props['align'])),
            children: _withVerticalGaps(children, gap),
          ),
        );
      },
    );
  }

  Widget _buildRow(BuildContext context) {
    final gap = pluginGapValue(_propValue('gap'));
    final shrink = _propBool('shrink');
    return LayoutBuilder(
      builder: (context, constraints) {
        // 宽度无界时不能出现 flex 子节点（Row 的断言），整行按自然宽度排布。
        final bounded = constraints.maxWidth.isFinite;
        final children = _visibleChildren(
          context,
          elasticRow: bounded,
          shrinkNatural: shrink,
        );
        if (_bool(_props['wrap'])) {
          return _withBackground(
            Wrap(
              spacing: gap,
              runSpacing: gap,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            ),
          );
        }
        final spaced = <Widget>[];
        for (var index = 0; index < children.length; index++) {
          if (index > 0) {
            spaced.add(SizedBox(width: gap));
          }
          spaced.add(children[index]);
        }
        final align = _propString('align');
        return _withBackground(
          Row(
            mainAxisAlignment: pluginMainAlign(_string(_props['justify'])),
            // 未显式声明时按交叉轴居中：按钮组里不同 variant 的高度/字号不同，
            // 默认的顶部对齐会让底边和文字中线同时错开。
            crossAxisAlignment: align == null
                ? CrossAxisAlignment.center
                : pluginCrossAlign(align),
            children: spaced,
          ),
        );
      },
    );
  }

  Widget _buildSection(BuildContext context) {
    final title = _propString('title') ?? '';
    final description = _propString('description');
    final gap = pluginGapValue(_propValue('gap'));
    final children = _visibleChildren(context);
    final background = pluginHexColor(
      controller.resolveBoundValue(_props['background']),
    );
    final rawActions = _list(_props['actions']);
    final actions = <Widget>[];
    for (var index = 0; index < rawActions.length && index < 4; index++) {
      final actionNode = _node(rawActions[index]);
      if (actionNode == null || !controller.isVisible(actionNode.visibleIf)) {
        continue;
      }
      actions.add(
        PluginUiRenderer(
          pluginId: pluginId,
          controller: controller,
          node: actionNode,
          imageResolver: imageResolver,
        ),
      );
    }
    final collapsible = _propBool('collapsible');
    final rawCollapsedBind = _props['collapsedBind'];
    final collapsedBind =
        rawCollapsedBind is String &&
            (rawCollapsedBind.startsWith('form.') ||
                rawCollapsedBind.startsWith('local.'))
        ? rawCollapsedBind
        : null;
    // section 用 Material 承载背景：内部可能放 CheckboxListTile / SwitchListTile，
    // 需要最近的 Material 祖先来绘制水波纹；Container/DecoratedBox 会触发断言
    // 并让点击反馈失效。
    return _PluginSection(
      controller: controller,
      title: title,
      description: description,
      background: background,
      gap: gap,
      actions: actions,
      collapsible: collapsible,
      collapsedBind: collapsedBind,
      children: children,
    );
  }

  Widget _buildRadioGroup(BuildContext context) {
    final bind = _string(_props['bind']) ?? '';
    final options = <_SelectOption>[];
    final rawOptions = _propValue('options');
    for (final raw in _list(rawOptions)) {
      final map = _map(raw);
      if (map == null) {
        continue;
      }
      final value = map['value'];
      final label = _string(map['label']);
      if (value != null && label != null) {
        options.add(_SelectOption(value: value, label: label));
      }
    }
    final current = controller.resolvePath(bind);
    String? selectedKey;
    final keyByOption = <String, Object?>{};
    for (var index = 0; index < options.length; index++) {
      final option = options[index];
      final key = '$index';
      keyByOption[key] = option.value;
      if (selectedKey == null &&
          (option.value == current ||
              option.value.toString() == current?.toString())) {
        selectedKey = key;
      }
    }
    final label = _propString('label');
    final action = _actionRef(_props['onChange']);
    final group = RadioGroup<String>(
      groupValue: selectedKey,
      onChanged: (key) {
        if (key == null) {
          return;
        }
        final value = keyByOption[key];
        controller.setFormValue(bind, value);
        if (action != null) {
          unawaited(controller.dispatchEvent(action, value: value));
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var index = 0; index < options.length; index++)
            RadioListTile<String>(
              value: '$index',
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(options[index].label),
            ),
        ],
      ),
    );
    final content = label == null || label.isEmpty
        ? group
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              group,
            ],
          );
    return _withFieldError(context, content);
  }

  Widget _buildBadge(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label =
        controller.resolveNodeValue(_props['label'])?.toString() ?? '';
    final toneRaw = _propValue('tone');
    final tone = toneRaw is String ? toneRaw : 'neutral';
    final Color foreground;
    final Color background;
    switch (tone) {
      case 'primary':
        foreground = scheme.primary;
        background = foreground.withValues(alpha: 0.12);
        break;
      case 'success':
        foreground = pluginToneColor(context, 'success');
        background = foreground.withValues(alpha: 0.14);
        break;
      case 'warning':
        foreground = pluginToneColor(context, 'warning');
        background = foreground.withValues(alpha: 0.16);
        break;
      case 'error':
        foreground = pluginToneColor(context, 'error');
        background = foreground.withValues(alpha: 0.14);
        break;
      default:
        foreground = scheme.onSurfaceVariant;
        background = scheme.onSurfaceVariant.withValues(alpha: 0.12);
        break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          fontWeight: FontWeight.w500,
          height: 1.2,
          color: foreground,
        ),
      ),
    );
  }

  Widget _buildDatePicker(BuildContext context) {
    final bind = _string(_props['bind']) ?? '';
    final label = _propString('label');
    final placeholder = _propString('placeholder');
    final rawCurrent = controller.resolvePath(bind);
    final current = rawCurrent is String ? rawCurrent.trim() : '';
    final display = current.isNotEmpty ? current : (placeholder ?? '');
    final action = _actionRef(_props['onChange']);
    final scheme = Theme.of(context).colorScheme;
    Future<void> pick() async {
      final now = DateTime.now();
      final parsed = DateTime.tryParse(current);
      var initial = parsed ?? DateTime(now.year, now.month, now.day);
      final first = DateTime(1900);
      final last = DateTime(2100, 12, 31);
      if (initial.isBefore(first)) {
        initial = first;
      } else if (initial.isAfter(last)) {
        initial = last;
      }
      final picked = await showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: first,
        lastDate: last,
      );
      if (picked == null) {
        return;
      }
      final formatted =
          '${picked.year.toString().padLeft(4, '0')}-'
          '${picked.month.toString().padLeft(2, '0')}-'
          '${picked.day.toString().padLeft(2, '0')}';
      controller.setFormValue(bind, formatted);
      if (action != null) {
        unawaited(controller.dispatchEvent(action, value: formatted));
      }
    }

    final button = OutlinedButton(
      onPressed: () => unawaited(pick()),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        alignment: Alignment.centerLeft,
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.calendar_today_outlined, size: 18, color: scheme.primary),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              display,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: current.isNotEmpty
                    ? scheme.onSurface
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
    final content = label == null || label.isEmpty
        ? button
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              button,
            ],
          );
    return _withFieldError(context, content);
  }

  Widget _buildTimePicker(BuildContext context) {
    final bind = _string(_props['bind']) ?? '';
    final label = _propString('label');
    final placeholder = _propString('placeholder');
    final rawCurrent = controller.resolvePath(bind);
    final current = rawCurrent is String ? rawCurrent.trim() : '';
    final display = current.isNotEmpty ? current : (placeholder ?? '');
    final action = _actionRef(_props['onChange']);
    final scheme = Theme.of(context).colorScheme;
    Future<void> pick() async {
      final parsed = _parseTimeOfDay(current);
      final picked = await showTimePicker(
        context: context,
        initialTime: parsed ?? const TimeOfDay(hour: 9, minute: 0),
      );
      if (picked == null) {
        return;
      }
      final formatted =
          '${picked.hour.toString().padLeft(2, '0')}:'
          '${picked.minute.toString().padLeft(2, '0')}';
      controller.setFormValue(bind, formatted);
      if (action != null) {
        unawaited(controller.dispatchEvent(action, value: formatted));
      }
    }

    final button = OutlinedButton(
      onPressed: () => unawaited(pick()),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        alignment: Alignment.centerLeft,
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.access_time_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              display,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: current.isNotEmpty
                    ? scheme.onSurface
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
    final content = label == null || label.isEmpty
        ? button
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              button,
            ],
          );
    return _withFieldError(context, content);
  }

  TimeOfDay? _parseTimeOfDay(String text) {
    final parts = text.split(':');
    if (parts.length != 2) {
      return null;
    }
    final hour = int.tryParse(parts[0].trim());
    final minute = int.tryParse(parts[1].trim());
    if (hour == null || minute == null) {
      return null;
    }
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
      return null;
    }
    return TimeOfDay(hour: hour, minute: minute);
  }

  Widget _buildGrid(BuildContext context) {
    final cols = (_int(_propValue('columns')) ?? 1).clamp(1, 12).toInt();
    final gap = pluginGapValue(_propValue('gap'));
    final visibleChildren = <PluginUiNode>[];
    for (final child in node.children) {
      if (!controller.isVisible(child.visibleIf)) {
        continue;
      }
      visibleChildren.add(child);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final double cellWidth;
        if (constraints.maxWidth.isFinite) {
          final available = constraints.maxWidth - gap * (cols - 1);
          cellWidth = available > 0 ? available / cols : 0;
        } else {
          cellWidth = 200;
        }
        return _withBackground(
          Wrap(
            spacing: gap,
            runSpacing: gap,
            children: <Widget>[
              for (final child in visibleChildren)
                SizedBox(
                  width: cellWidth,
                  child: PluginUiRenderer(
                    pluginId: pluginId,
                    controller: controller,
                    node: child,
                    imageResolver: imageResolver,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTabs(BuildContext context) {
    final rawBind = _props['bind'];
    final bind =
        rawBind is String &&
            (rawBind.startsWith('form.') || rawBind.startsWith('local.'))
        ? rawBind
        : null;
    final gap = pluginGapValue(_propValue('gap'));
    return _PluginTabs(
      pluginId: pluginId,
      controller: controller,
      node: node,
      bind: bind,
      gap: gap,
      imageResolver: imageResolver,
    );
  }

  Widget _buildTab(BuildContext context) {
    final children = _visibleChildren(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _withVerticalGaps(children, AppSpacing.sm),
    );
  }

  Widget _buildText(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = controller.resolveNodeValue(_props['text'])?.toString() ?? '';
    final tone = _propValue('tone');
    final family = _propValue('fontFamily');
    final size = _propValue('fontSize');
    final custom = pluginHexColor(_propValue('color'));
    final maxLines = _propInt('maxLines');
    final lineHeight = _propNum('lineHeight')
        ?.toDouble()
        .clamp(0.5, 4.0)
        .toDouble();
    final letterSpacing = _propNum('letterSpacing')
        ?.toDouble()
        .clamp(-5, 20)
        .toDouble();
    final href = _propString('href')?.trim() ?? '';
    final hasHref = href.isNotEmpty;
    final style = TextStyle(
      fontSize: size is num
          ? size.toDouble()
          : pluginTextSize(_propString('size')),
      fontWeight: pluginWeight(_propString('weight')),
      color: hasHref
          ? (custom ??
                (tone is! String
                    ? scheme.primary
                    : pluginToneColor(context, tone)))
          : (custom ??
                (tone is! String
                    ? scheme.onSurface
                    : pluginToneColor(context, tone))),
      fontFamily: family is String && family.trim().isNotEmpty ? family : null,
      height: lineHeight,
      letterSpacing: letterSpacing,
      decoration: hasHref ? TextDecoration.underline : null,
    );
    final overflowToken = _propString('overflow');
    final overflow = switch (overflowToken) {
      'ellipsis' => TextOverflow.ellipsis,
      'clip' => TextOverflow.clip,
      'fade' => TextOverflow.fade,
      'visible' => TextOverflow.visible,
      _ => maxLines == null ? null : TextOverflow.ellipsis,
    };
    Widget buildText() {
      final align = _textAlign(_propString('align'));
      if (_propBool('selectable')) {
        return SelectableText(
          text,
          maxLines: maxLines,
          textAlign: align,
          style: style,
        );
      }
      return Text(
        text,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: align,
        style: style,
      );
    }

    Widget content = buildText();
    if (_propBool('autoFit')) {
      // 自适应字号：按可用宽度换行排版，空间不够时只缩小字号，不溢出。
      content = LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          if (!width.isFinite || width <= 0) {
            return buildText();
          }
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.center,
            child: SizedBox(width: width, child: buildText()),
          );
        },
      );
    }
    if (hasHref) {
      content = _PluginTappable(
        onTap: () => unawaited(
          controller.dispatch(
            PluginUiActionRef(
              action: 'browser.open',
              params: <String, Object?>{'url': href},
            ),
          ),
        ),
        child: content,
      );
    }
    return content;
  }

  Widget _buildStatus(BuildContext context) {
    final tone = _propValue('tone');
    final rawIcon = _propValue('icon');
    final text = controller.resolveNodeValue(_props['text'])?.toString() ?? '';
    final color =
        pluginHexColor(_propValue('color')) ??
        pluginToneColor(context, tone is String ? tone : 'primary');
    final icon = Icon(
      pluginStatusIcon(rawIcon is String ? rawIcon : null),
      size: 16,
      color: color,
    );
    final label = Text(
      text,
      style: TextStyle(fontSize: AppTextSizes.body, color: color),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.maxWidth.isFinite) {
          // 无界宽度（status 作为 row 里的自然宽度组件）：按内容排布。
          // 这里不能用 Expanded/Flexible —— 无界宽度下 flex 子节点会断言失败。
          return Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              icon,
              const SizedBox(width: AppSpacing.xs),
              label,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            icon,
            const SizedBox(width: AppSpacing.xs),
            Flexible(child: label),
          ],
        );
      },
    );
  }

  Widget _buildProgress(BuildContext context) {
    final value = controller.resolveBoundValue(_props['value']);
    final normalized = value is num ? value.clamp(0, 1).toDouble() : null;
    final label = _propString('label');
    final rawTone = _propValue('tone');
    final tone = rawTone is String && rawTone.isNotEmpty ? rawTone : 'primary';
    final custom = pluginHexColor(_propValue('color'));
    final thickness = _propNum('thickness')?.toDouble() ?? 6.0;
    final animate = _propBool('animate');
    final barColor = custom ?? pluginToneColor(context, tone);
    final barHeight = thickness.clamp(1, 24).toDouble();
    final Widget bar;
    if (animate && normalized != null) {
      bar = TweenAnimationBuilder<double>(
        tween: Tween<double>(end: normalized),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        builder: (context, animated, _) {
          return AppLinearProgress(
            value: animated,
            minHeight: barHeight,
            color: barColor,
          );
        },
      );
    } else {
      bar = AppLinearProgress(
        value: normalized,
        minHeight: barHeight,
        color: barColor,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (label != null && label.isNotEmpty) ...<Widget>[
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
        ],
        bar,
      ],
    );
  }

  Widget _buildSlider(BuildContext context) {
    return _PluginSliderField(
      controller: controller,
      bind: _string(_props['bind']) ?? '',
      label: _propString('label'),
      min: (_num(_props['min']) ?? 0).toDouble(),
      max: (_num(_props['max']) ?? 1).toDouble(),
      step: _num(_props['step'])?.toDouble(),
      format: _propString('format'),
      enabled: _props['enabled'] != false,
      onChange: _actionRef(_props['onChange']),
      testKey: node.testKey,
    );
  }

  Widget _buildKeyValue(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _list(_props['items']);
    final animate = _propBool('animate');
    final valueStyle = TextStyle(
      fontSize: AppTextSizes.body,
      color: scheme.onSurface,
    );
    Widget valueWidget(Object? rawValue) {
      if (animate) {
        final bound = controller.resolveBoundValue(rawValue);
        if (bound is num) {
          final format = rawValue is Map && rawValue['format'] is String
              ? rawValue['format'] as String
              : null;
          return TweenAnimationBuilder<double>(
            tween: Tween<double>(end: bound.toDouble()),
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            builder: (context, animated, _) {
              final text = format != null
                  ? controller.formatValue(animated, format)
                  : (animated == animated.roundToDouble()
                        ? animated.toInt().toString()
                        : animated.toString());
              return Text(text, style: valueStyle);
            },
          );
        }
      }
      return Text(
        controller.resolveNodeValue(rawValue)?.toString() ?? '',
        style: valueStyle,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final raw in items)
          if (_map(raw) != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 108,
                    child: Text(
                      _string(_map(raw)!['label']) ?? '',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Expanded(child: valueWidget(_map(raw)!['value'])),
                ],
              ),
            ),
      ],
    );
  }

  Widget _buildImage(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rawSrc = _props['src'];
    final resolved = rawSrc is Map
        ? controller.resolveBoundValue(rawSrc)
        : rawSrc;
    final src = resolved is String ? resolved : null;
    final heightToken = _propString('height');
    final hasHeight = _props['height'] != null;
    final height = switch (heightToken) {
      // xs 用于列表行里的小图标（站点图标 20px）。
      'xs' => 20.0,
      'sm' => 80.0,
      'lg' => 180.0,
      _ => 120.0,
    };
    final widthToken = _propString('width');
    final numericWidth = _propNum('width');
    final double? width = switch (widthToken) {
      'xs' => 20.0,
      'sm' => 80.0,
      'md' => 120.0,
      'lg' => 180.0,
      'xl' => 240.0,
      _ => numericWidth?.toDouble().clamp(0, 4096).toDouble(),
    };
    final fit = switch (_propString('fit')) {
      'contain' => BoxFit.contain,
      'fill' => BoxFit.fill,
      _ => BoxFit.cover,
    };
    final isSmallIcon = height == 20.0;
    final placeholder = _propString('placeholder')?.trim();
    final errorText = _propString('errorText')?.trim();
    final aspectRatio = _propNum('aspectRatio')
        ?.toDouble()
        .clamp(0.1, 10)
        .toDouble();
    final radius = switch (_propString('radius')) {
      'none' => 0.0,
      'xs' => AppRadii.xs,
      'sm' => AppRadii.sm,
      'md' => AppRadii.md,
      'lg' => AppRadii.lg,
      _ => isSmallIcon ? AppRadii.xs : AppRadii.md,
    };
    final useFixedHeight = aspectRatio == null || hasHeight;
    Widget placeholderBox() {
      return Container(
        width: width,
        height: useFixedHeight ? height : null,
        alignment: Alignment.center,
        padding: placeholder != null && placeholder.isNotEmpty
            ? const EdgeInsets.all(AppSpacing.xs)
            : null,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(radius),
        ),
        child: placeholder != null && placeholder.isNotEmpty
            ? Text(
                placeholder,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              )
            : Icon(Icons.image_outlined, color: scheme.onSurfaceVariant),
      );
    }

    final provider = _resolveImageProvider(src);
    Widget content;
    if (provider == null) {
      content = placeholderBox();
    } else {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image(
          image: provider,
          width: width ?? (isSmallIcon && useFixedHeight ? height : null),
          height: useFixedHeight ? height : null,
          fit: fit,
          errorBuilder: (context, error, stackTrace) {
            return Container(
              width: width,
              alignment: Alignment.center,
              padding: errorText != null && errorText.isNotEmpty
                  ? const EdgeInsets.all(AppSpacing.xs)
                  : null,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(radius),
              ),
              child: errorText != null && errorText.isNotEmpty
                  ? Text(
                      errorText,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : Icon(
                      Icons.broken_image_outlined,
                      color: scheme.onSurfaceVariant,
                    ),
            );
          },
        ),
      );
    }
    if (aspectRatio == null) {
      return content;
    }
    final ratio = AspectRatio(aspectRatio: aspectRatio, child: content);
    if (hasHeight) {
      return width == null
          ? SizedBox(height: height, child: ratio)
          : SizedBox(width: width, height: height, child: ratio);
    }
    return width == null ? ratio : SizedBox(width: width, child: ratio);
  }

  /// 包内路径交给 [imageResolver]；`data:image/...;base64,...` 由宿主直接解码。
  ImageProvider? _resolveImageProvider(String? src) {
    if (src == null || src.isEmpty) {
      return null;
    }
    if (!src.startsWith('data:image/')) {
      return imageResolver?.call(src);
    }
    final comma = src.indexOf(',');
    if (comma <= 0) {
      return null;
    }
    final meta = src.substring(0, comma);
    final payload = src.substring(comma + 1);
    try {
      if (!meta.contains(';base64')) {
        return MemoryImage(
          Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload))),
        );
      }
      return MemoryImage(base64Decode(payload));
    } catch (_) {
      return null;
    }
  }

  Widget _buildList(BuildContext context) {
    final template = _node(_props['item']);
    if (template == null) {
      return const SizedBox.shrink();
    }
    if (controller.resolveBoundValue(_props['loadingBind']) == true) {
      return const AppSkeletonList(rows: 3, padding: EdgeInsets.zero);
    }
    final listEmptyText = _propString('emptyText') ?? '暂无内容';
    final listKeyField = _string(_props['keyField']) ?? 'id';
    final source = _props['source'];
    if (source is Map) {
      final action = _string(source['action']);
      if (action != null && action.isNotEmpty) {
        final rawParams = source['params'];
        return _PluginPagedList(
          pluginId: pluginId,
          controller: controller,
          node: template,
          action: action,
          baseParams: rawParams is Map
              ? <String, Object?>{
                  for (final entry in rawParams.entries)
                    if (entry.key is String) entry.key as String: entry.value,
                }
              : const <String, Object?>{},
          pageSize: _int(_props['pageSize']) ?? 50,
          itemsKey: _string(_props['itemsKey']) ?? 'items',
          keyField: listKeyField,
          emptyText: listEmptyText,
          imageResolver: imageResolver,
        );
      }
    }
    final rawItems = _props['items'];
    final resolved = rawItems is Map
        ? controller.resolveBoundValue(rawItems)
        : controller.listValue(_string(rawItems) ?? '');
    var items = resolved is List ? resolved.cast<Object?>() : const <Object?>[];
    final searchBind = _propString('searchBind')?.trim();
    if (searchBind != null && searchBind.isNotEmpty) {
      final rawQuery = controller.resolvePath(searchBind);
      final query = rawQuery == null ? '' : rawQuery.toString().trim();
      if (query.isNotEmpty) {
        final searchFields = <String>[
          for (final raw in _list(_propValue('searchFields')))
            if (raw is String && raw.trim().isNotEmpty) raw.trim(),
        ];
        items = <Object?>[
          for (final item in items)
            if (_matchesPluginSearch(item, query, searchFields)) item,
        ];
      }
    }
    items = _sortPluginItems(
      items,
      _propString('sortBy'),
      _propString('sortOrder'),
    );
    final itemTemplate = _node(_props['item']);
    final emptyText = _propString('emptyText') ?? '暂无内容';
    final keyField = _string(_props['keyField']) ?? 'id';
    if (itemTemplate == null) {
      return const SizedBox.shrink();
    }
    final identities = <String>[];
    final taken = <String>{};
    for (var index = 0; index < items.length; index++) {
      final identity = _itemIdentity(items[index], keyField) ?? 'index-$index';
      final rowKey = taken.add(identity) ? identity : 'index-$index';
      identities.add(rowKey);
    }
    _PluginAnimatedListBody animatedBody() {
      return _PluginAnimatedListBody(
        rows: <_PluginAnimatedListRow>[
          for (var index = 0; index < items.length; index++)
            _PluginAnimatedListRow(
              key: identities[index],
              node: itemTemplate,
              item: items[index],
              index: index,
              count: items.length,
              controller: controller,
              pluginId: pluginId,
              imageResolver: imageResolver,
            ),
        ],
        emptyText: emptyText,
      );
    }

    if (items.length > 50) {
      return LayoutBuilder(
        builder: (context, constraints) {
          if (!constraints.maxHeight.isFinite) {
            return animatedBody();
          }
          return ListView.builder(
            itemCount: items.length,
            itemBuilder: (context, index) {
              return KeyedSubtree(
                key: ValueKey<String>(
                  'plugin:$pluginId:list:${identities[index]}',
                ),
                child: PluginUiRenderer(
                  pluginId: pluginId,
                  controller: _ItemControllerView(
                    base: controller,
                    item: items[index],
                    index: index,
                    count: items.length,
                  ),
                  node: itemTemplate,
                  imageResolver: imageResolver,
                ),
              );
            },
          );
        },
      );
    }
    return animatedBody();
  }

  /// 列表项身份：优先取数据里的 [field]（默认 `id`），取不到退回下标。
  String? _itemIdentity(Object? item, String field) {
    if (item is! Map) {
      return null;
    }
    final value = item[field];
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return null;
  }

  String? _fieldError() {
    final bind = _string(_props['bind']);
    if (bind == null ||
        (!bind.startsWith('form.') && !bind.startsWith('local.'))) {
      return null;
    }
    if (!bind.startsWith('form.')) {
      return null;
    }
    final key = bind.substring('form.'.length);
    final raw = controller.resolvePath('form.errors.$key');
    if (raw is String && raw.trim().isNotEmpty) {
      return raw;
    }
    final errors = controller.form['errors'];
    if (errors is Map) {
      final flat = errors[key];
      if (flat is String && flat.trim().isNotEmpty) {
        return flat;
      }
    }
    return null;
  }

  Widget _withFieldError(BuildContext context, Widget child) {
    final error = _fieldError();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        child,
        if (error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            error,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTextField(BuildContext context) {
    return _withFieldError(
      context,
      _PluginTextField(
        pluginId: pluginId,
        controller: controller,
        bind: _string(_props['bind']) ?? '',
        label: _propString('label'),
        placeholder: _propString('placeholder'),
        maxLength: _int(_props['maxLength']),
        multiline: _bool(_props['multiline']),
        enabled: _props['enabled'] != false,
        secret: _bool(_props['secret']),
        autofocus: _propBool('autofocus'),
        onChange: _actionRef(_props['onChange']),
        testKey: node.testKey,
      ),
    );
  }

  Widget _buildNumberField(BuildContext context) {
    return _withFieldError(
      context,
      _PluginNumberField(
        controller: controller,
        bind: _string(_props['bind']) ?? '',
        label: _propString('label'),
        min: _num(_props['min']),
        max: _num(_props['max']),
        step: _num(_props['step']),
        stepper: _propBool('stepper'),
        suffix: _propString('suffix'),
        enabled: _props['enabled'] != false,
      ),
    );
  }

  Widget _buildSelect(BuildContext context) {
    return _withFieldError(
      context,
      _PluginSelectField(
        controller: controller,
        bind: _string(_props['bind']) ?? '',
        label: _propString('label'),
        placeholder: _propString('placeholder'),
        options: _propValue('options') is List
            ? (_propValue('options')! as List).cast<Object?>()
            : const <Object?>[],
        onChange: _actionRef(_props['onChange']),
      ),
    );
  }

  Widget _buildSwitch(BuildContext context) {
    return _PluginSwitchField(
      controller: controller,
      bind: _string(_props['bind']) ?? '',
      label: _string(_props['label']),
      description: _string(_props['description']),
      onChange: _actionRef(_props['onChange']),
    );
  }

  Widget _buildRepeater(BuildContext context) {
    return _PluginRepeaterField(
      pluginId: pluginId,
      controller: controller,
      bind: _string(_props['bind']) ?? '',
      item: _node(_props['item']),
      minItems: _int(_props['minItems']) ?? 1,
      maxItems: _int(_props['maxItems']) ?? 10,
      itemMaxLength: _int(_props['itemMaxLength']),
      addLabel: _propString('addLabel') ?? '添加一条',
      removeLabel: _propString('removeLabel') ?? '删除这条',
      testKey: node.testKey,
    );
  }

  Widget _buildCheckbox(BuildContext context) {
    final bind = _string(_props['bind']) ?? '';
    final value = controller.resolvePath(bind) == true;
    final action = _actionRef(_props['onChange']);
    return CheckboxListTile(
      value: value,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(_string(_props['label']) ?? ''),
      subtitle: _string(_props['description']) == null
          ? null
          : Text(_string(_props['description'])!),
      onChanged: (next) {
        final checked = next == true;
        controller.setFormValue(bind, checked);
        if (action != null) {
          unawaited(controller.dispatchEvent(action, value: checked));
        }
      },
    );
  }

  Widget _buildSegmented(BuildContext context) {
    final bind = _string(_props['bind']) ?? '';
    final options = <_SelectOption>[];
    for (final raw in _list(_props['options'])) {
      final map = _map(raw);
      if (map == null) {
        continue;
      }
      final value = map['value'];
      final label = _string(map['label']);
      if (value != null && label != null) {
        options.add(_SelectOption(value: value, label: label));
      }
    }
    final current = controller.resolvePath(bind);
    String? selectedKey;
    final keyByOption = <String, Object?>{};
    for (var index = 0; index < options.length; index++) {
      final option = options[index];
      final key = '$index';
      keyByOption[key] = option.value;
      if (selectedKey == null &&
          (option.value == current ||
              option.value.toString() == current?.toString())) {
        selectedKey = key;
      }
    }
    final label = _string(_props['label']);
    final control = SegmentedButton<String>(
      segments: <ButtonSegment<String>>[
        for (var index = 0; index < options.length; index++)
          ButtonSegment<String>(
            value: '$index',
            label: Text(options[index].label),
          ),
      ],
      selected: selectedKey == null ? <String>{} : <String>{selectedKey},
      onSelectionChanged: (selection) {
        if (selection.isEmpty) {
          return;
        }
        final key = selection.first;
        controller.setFormValue(bind, keyByOption[key]);
      },
    );
    if (label == null || label.isEmpty) {
      return control;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        control,
      ],
    );
  }

  Widget _buildChips(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bind = _string(_props['bind']) ?? '';
    final label = _propString('label');
    final optionsRaw = _propValue('options');
    final options = optionsRaw is List ? optionsRaw : const <Object?>[];
    final selectedRaw = controller.resolvePath(bind);
    final selected = selectedRaw is List ? selectedRaw : const <Object?>[];
    final action = _actionRef(_props['onChange']);
    final chips = <Widget>[];
    for (final rawOption in options) {
      final map = _map(rawOption);
      if (map == null) {
        continue;
      }
      final value = map['value'];
      final optionLabel = _string(map['label']);
      if (value == null || optionLabel == null) {
        continue;
      }
      final isSelected = selected.contains(value);
      chips.add(
        FilterChip(
          label: Text(optionLabel),
          selected: isSelected,
          onSelected: (_) {
            final next = List<Object?>.from(selected);
            if (isSelected) {
              next.removeWhere((entry) => entry == value);
            } else {
              next.add(value);
            }
            controller.setFormValue(bind, next);
            if (action != null) {
              unawaited(controller.dispatchEvent(action, value: next));
            }
          },
        ),
      );
    }
    final wrap = Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: chips,
    );
    if (label == null || label.isEmpty) {
      return wrap;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        wrap,
      ],
    );
  }

  Widget _buildCodeEditor(BuildContext context) {
    return _withFieldError(
      context,
      _PluginCodeEditor(
        pluginId: pluginId,
        controller: controller,
        bind: _string(_props['bind']) ?? '',
        label: _propString('label'),
        placeholder: _propString('placeholder'),
        enabled: _props['enabled'] != false,
        minLines: _int(_props['minLines']) ?? 6,
        maxLines: _int(_props['maxLines']) ?? 12,
        testKey: node.testKey,
      ),
    );
  }

  Widget _buildDataGrid(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rawRows = controller.resolveBoundValue(_props['rows']);
    final rawList = rawRows is List
        ? rawRows.cast<Object?>()
        : const <Object?>[];
    final rowTap = _actionRef(_props['onRowTap']);
    final boundColumns = controller.resolveBoundValue(_props['columnsBind']);
    final rawColumns = boundColumns is List
        ? boundColumns
        : _list(_props['columns']);
    final columns = <_DataGridColumn>[];
    for (final raw in rawColumns) {
      final map = _map(raw);
      if (map == null) {
        continue;
      }
      final key = _string(map['key']);
      final label = _string(map['label']);
      if (key == null || label == null) {
        continue;
      }
      final rawWidth = map['width'];
      columns.add(
        _DataGridColumn(
          key: key,
          label: label,
          align: _string(map['align']),
          format: _string(map['format']),
          width: rawWidth is num
              ? rawWidth.toDouble().clamp(40, 1200).toDouble()
              : null,
          sortable: map['sortable'] == true,
        ),
      );
    }
    final actions = <Object>[];
    for (final raw in _list(_props['rowActions'])) {
      final map = _map(raw);
      if (map == null) {
        continue;
      }
      if (map.containsKey('type')) {
        final node = _node(map);
        if (node != null) {
          actions.add(node);
        }
        continue;
      }
      final action = _actionRef(map['onTap']);
      final label = _string(map['label']);
      if (action == null || label == null) {
        continue;
      }
      actions.add(
        _DataGridAction(
          label: label,
          variant: _string(map['variant']) ?? 'text',
          action: action,
          confirm: _map(map['confirm']),
          disabledIf: _conditionFromRaw(map['disabledIf']),
        ),
      );
    }
    final emptyText = _propString('emptyText') ?? '暂无数据';
    Widget emptyWidget() => Text(
      emptyText,
      style: TextStyle(
        fontSize: AppTextSizes.body,
        color: scheme.onSurfaceVariant,
      ),
    );
    if (rawList.isEmpty) {
      return emptyWidget();
    }
    final selectBind = _string(_props['selectBind']);
    final propSortBy = _propString('sortBy');
    final propSortOrder = _propString('sortOrder');
    final stickyHeader = _propBool('stickyHeader');
    final rawPageSize = _int(_props['pageSize']);
    final pageSize = rawPageSize != null && rawPageSize > 0
        ? rawPageSize.clamp(1, 200).toInt()
        : null;
    final anySortable = columns.any((column) => column.sortable);


    Widget buildTable(
      BuildContext gridContext,
      _DataGridRenderArgs args,
      List<Object?> rows,
    ) {
      final columnWidths = <int, TableColumnWidth>{
        if (selectBind != null) 0: const IntrinsicColumnWidth(),
        for (var columnIndex = 0; columnIndex < columns.length; columnIndex++)
          columnIndex + (selectBind == null ? 0 : 1):
              columns[columnIndex].width != null
                  ? FixedColumnWidth(columns[columnIndex].width!)
                  : const FlexColumnWidth(),
        if (actions.isNotEmpty)
          columns.length + (selectBind == null ? 0 : 1):
              const IntrinsicColumnWidth(),
      };
      final headerRow = TableRow(
        decoration: BoxDecoration(color: scheme.surfaceContainerHighest),
        children: <Widget>[
          if (selectBind != null) const SizedBox.shrink(),
          for (final column in columns)
            _gridHeaderCell(
              gridContext,
              column,
              sortBy: args.sortBy,
              sortOrder: args.sortOrder,
              onSort: column.sortable ? args.onSort : null,
            ),
          if (actions.isNotEmpty)
            _gridCell(gridContext, '操作', bold: true, muted: true),
        ],
      );
      final bodyRows = <TableRow>[];
      final end = args.start + args.limit > rows.length
          ? rows.length
          : args.start + args.limit;
      for (var index = args.start; index < end; index++) {
        final row = rows[index];
        final rowController = _ItemControllerView(
          base: controller,
          item: row,
          index: index,
          count: rows.length,
        );
        bodyRows.add(
          TableRow(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: scheme.outlineVariant, width: 0.6),
              ),
            ),
            children: <Widget>[
              if (selectBind != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.xxs,
                  ),
                  child: Checkbox(
                    value: rowController.resolvePath(selectBind) == true,
                    onChanged: (next) {
                      rowController.setFormValue(selectBind, next == true);
                    },
                  ),
                ),
              for (final column in columns)
                _wrapGridRowTap(
                  rowTap,
                  rowController,
                  _gridCell(
                    gridContext,
                    controller.formatValue(
                      rowController.resolvePath('item.${column.key}'),
                      column.format,
                    ),
                    align: column.align,
                  ),
                ),
              if (actions.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppSpacing.xxs,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (final action in actions)
                        if (action is _DataGridAction)
                          _gridActionButton(gridContext, rowController, action)
                        else if (action is PluginUiNode)
                          PluginUiRenderer(
                            pluginId: pluginId,
                            controller: rowController,
                            node: action,
                            imageResolver: imageResolver,
                          ),
                    ],
                  ),
                ),
            ],
          ),
        );
      }
      if (args.headerOnly) {
        return Table(
          columnWidths: columnWidths,
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: <TableRow>[headerRow],
        );
      }
      if (args.bodyOnly) {
        return Table(
          columnWidths: columnWidths,
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: bodyRows,
        );
      }
      return Table(
        columnWidths: columnWidths,
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: <TableRow>[headerRow, ...bodyRows],
      );
    }

    Widget buildSorted(
      BuildContext gridContext,
      _DataGridRenderArgs args,
    ) {
      final rows = _sortPluginItems(rawList, args.sortBy, args.sortOrder);
      if (rows.isEmpty) {
        return emptyWidget();
      }
      return buildTable(gridContext, args, rows);
    }

    final useHost = anySortable || stickyHeader || pageSize != null;
    if (!useHost) {
      return buildSorted(
        context,
        _DataGridRenderArgs(
          start: 0,
          limit: rawList.length,
          sortBy: propSortBy,
          sortOrder: propSortOrder,
        ),
      );
    }
    return _PluginDataGridHost(
      pageSize: pageSize,
      total: rawList.length,
      stickyHeader: stickyHeader,
      hasSortable: anySortable,
      initialSortBy: propSortBy,
      initialSortOrder: propSortOrder,
      builder: buildSorted,
    );
  }

  Widget _gridHeaderCell(
    BuildContext context,
    _DataGridColumn column, {
    String? sortBy,
    String? sortOrder,
    ValueChanged<String>? onSort,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final active = sortBy == column.key;
    final cell = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: Text(
              column.label,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: _textAlign(column.align),
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (column.sortable) ...<Widget>[
            const SizedBox(width: 2),
            Icon(
              active
                  ? (sortOrder == 'desc'
                        ? Icons.arrow_drop_down
                        : Icons.arrow_drop_up)
                  : Icons.unfold_more,
              size: 16,
              color: active ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
    if (onSort == null) {
      return cell;
    }
    return InkWell(onTap: () => onSort(column.key), child: cell);
  }
  Widget _wrapGridRowTap(
    PluginUiActionRef? action,
    PluginUiController rowController,
    Widget child,
  ) {
    if (action == null) {
      return child;
    }
    return _PluginTappable(
      onTap: () => unawaited(rowController.dispatch(action)),
      child: child,
    );
  }

  Widget _gridCell(
    BuildContext context,
    String text, {
    bool bold = false,
    String? align,
    bool muted = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      child: Text(
        text,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        textAlign: _textAlign(align),
        style: TextStyle(
          fontSize: bold ? AppTextSizes.small : AppTextSizes.body,
          fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
          color: muted ? scheme.onSurfaceVariant : scheme.onSurface,
        ),
      ),
    );
  }

  Widget _gridActionButton(
    BuildContext context,
    PluginUiController rowController,
    _DataGridAction action,
  ) {
    final disabled = rowController.isDisabledBy(action.disabledIf);
    final resolved = rowController.resolveValue(action.action.params);
    final params = _map(resolved) ?? const <String, Object?>{};
    final running = rowController.isBusy(action.action.action, params);
    final onPressed = disabled || running
        ? null
        : () => unawaited(_runGridAction(context, rowController, action));
    final Widget label = running
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(action.label),
            ],
          )
        : Text(action.label);
    return switch (action.variant) {
      'primary' => FilledButton(onPressed: onPressed, child: label),
      'danger' => FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: onPressed,
        child: label,
      ),
      'secondary' => OutlinedButton(onPressed: onPressed, child: label),
      _ => TextButton(onPressed: onPressed, child: label),
    };
  }

  Future<void> _runGridAction(
    BuildContext context,
    PluginUiController rowController,
    _DataGridAction action,
  ) async {
    final confirm = action.confirm;
    if (confirm != null) {
      final confirmed = await showAppConfirm(
        context,
        title: _string(confirm['title']) ?? '确认操作',
        message: _string(confirm['message']) ?? '',
        actionLabel: _string(confirm['actionLabel']) ?? '继续',
      );
      if (!confirmed) {
        return;
      }
    }
    await rowController.dispatch(action.action);
  }

  /// `dynamicForm`：按 `state`/`form` 里的字段描述运行时生成输入项。
  ///
  /// 字段描述：`{key, label?, type?, placeholder?, description?, enabled?,
  /// options?, min?, max?, suffix?, maxLength?, minLines?, maxLines?,
  /// onChange?}`；`type` 支持 `text`（默认）、`multiline`、`secret` /
  /// `password`、`number`、`select`、`switch`、`checkbox`、`code`。
  /// 值读写到 `dynamicForm.bind` + `.` + `key`（例如 `form.row.name`）。
  Widget _buildKeyGrid(BuildContext context) {
    final model = PluginKeyGridModel.fromNode(node, controller);
    if (model == null) {
      return _buildUnknown(context);
    }
    return PluginKeyGrid(
      model: model,
      pluginId: pluginId,
      controller: controller,
    );
  }

  Widget _buildDynamicForm(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final raw = controller.resolveBoundValue(_props['fields']);
    final rawFields = raw is List ? raw : const <Object?>[];
    final prefix = _string(_props['bind']) ?? '';
    final seen = <String>{};
    final children = <Widget>[];
    for (final rawField in rawFields) {
      final map = _map(rawField);
      if (map == null) {
        continue;
      }
      final key = _string(map['key'])?.trim() ?? '';
      if (key.isEmpty || !seen.add(key)) {
        continue;
      }
      final bind = '$prefix.$key';
      final label = _string(map['label']) ?? key;
      final type = _string(map['type']) ?? 'text';
      final enabled = map['enabled'] != false;
      final placeholder = _string(map['placeholder']);
      final onChange = _actionRef(map['onChange']);
      final Widget field = switch (type) {
        'number' => _PluginNumberField(
          controller: controller,
          bind: bind,
          label: label,
          min: _num(map['min']),
          max: _num(map['max']),
          suffix: _string(map['suffix']),
          enabled: enabled,
        ),
        'select' => _PluginSelectField(
          controller: controller,
          bind: bind,
          label: label,
          placeholder: placeholder,
          options: _list(map['options']),
        ),
        'switch' => _PluginSwitchField(
          controller: controller,
          bind: bind,
          label: label,
          description: _string(map['description']),
          onChange: onChange,
        ),
        'checkbox' => CheckboxListTile(
          value: controller.resolvePath(bind) == true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(label),
          subtitle: _string(map['description']) == null
              ? null
              : Text(_string(map['description'])!),
          onChanged: (next) {
            final checked = next == true;
            controller.setFormValue(bind, checked);
            if (onChange != null) {
              unawaited(controller.dispatchEvent(onChange, value: checked));
            }
          },
        ),
        'code' || 'codeEditor' => _PluginCodeEditor(
          pluginId: pluginId,
          controller: controller,
          bind: bind,
          label: label,
          placeholder: placeholder,
          enabled: enabled,
          minLines: _int(map['minLines']) ?? 4,
          maxLines: _int(map['maxLines']) ?? 10,
        ),
        'multiline' || 'textarea' => _PluginTextField(
          pluginId: pluginId,
          controller: controller,
          bind: bind,
          label: label,
          placeholder: placeholder,
          maxLength: _int(map['maxLength']),
          multiline: true,
          enabled: enabled,
        ),
        'secret' || 'password' => _PluginTextField(
          pluginId: pluginId,
          controller: controller,
          bind: bind,
          label: label,
          placeholder: placeholder,
          maxLength: _int(map['maxLength']),
          enabled: enabled,
          secret: true,
        ),
        _ => _PluginTextField(
          pluginId: pluginId,
          controller: controller,
          bind: bind,
          label: label,
          placeholder: placeholder,
          maxLength: _int(map['maxLength']),
          enabled: enabled,
        ),
      };
      children.add(
        KeyedSubtree(key: ValueKey<String>('dynamic:$key'), child: field),
      );
    }
    if (children.isEmpty) {
      return Text(
        _string(_props['emptyText']) ?? '暂无可填写字段',
        style: TextStyle(
          fontSize: AppTextSizes.body,
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _withVerticalGaps(children, pluginGapValue(_propValue('gap'))),
    );
  }

  Widget _buildDialog(BuildContext context) {
    final sizeToken = _propString('size');
    final size = switch (sizeToken) {
      'sm' || 'lg' => sizeToken!,
      _ => 'md',
    };
    final actions = <PluginUiNode>[];
    for (final raw in _list(_props['actions'])) {
      final actionNode = _node(raw);
      if (actionNode != null) {
        actions.add(actionNode);
      }
    }
    return _PluginDialogHost(
      pluginId: pluginId,
      controller: controller,
      node: node,
      bind: _string(_props['bind']) ?? '',
      title: _propString('title') ?? '',
      description: _propString('description'),
      closeLabel: _propString('closeLabel') ?? '取消',
      gap: pluginGapValue(_propValue('gap')),
      size: size,
      actions: actions,
      imageResolver: imageResolver,
    );
  }

  Widget _buildButton(BuildContext context) {
    final label = _propString('label') ?? '';
    final busyLabel = _propString('busyLabel')?.trim() ?? '';
    final variant = _propString('variant') ?? 'secondary';
    final rawIcon = controller.resolveBoundValue(_props['icon']);
    final icon = rawIcon is String ? pluginActionIcon(rawIcon) : null;
    final tooltip = _propString('tooltip');
    final semanticsLabel = _propString('semanticsLabel')?.trim();
    // 尺寸档位：xs（卡片角落的次要图标）/ sm（紧凑）/ md（默认）。
    // 显式写 size 时以 size 为准；只写 compact 时等价于 sm。
    final sizeToken = _propString('size');
    final size = switch (sizeToken) {
      'xs' => 'xs',
      'sm' => 'sm',
      _ => _propBool('compact') ? 'sm' : 'md',
    };
    final compact = size != 'md';
    final actions = _actionRefs(_props['onTap']);
    final disabledByCondition = controller.isDisabledBy(
      _conditionFromRaw(_props['disabledIf']),
    );
    var running = false;
    for (final action in actions) {
      final resolved = controller.resolveValue(action.params);
      final params = _map(resolved) ?? const <String, Object?>{};
      if (controller.isBusy(action.action, params)) {
        running = true;
        break;
      }
    }
    final onPressed = running || disabledByCondition || actions.isEmpty
        ? null
        : () {
            unawaited(_runAction(context, actions));
          };
    final scheme = Theme.of(context).colorScheme;
    if (label.isEmpty && icon != null) {
      final color = switch (variant) {
        'primary' => scheme.primary,
        'danger' => scheme.error,
        _ => null,
      };
      // 只有图标时没有文字做视觉锚点，命中区必须收口，否则角落图标会
      // 顶着整行高度。xs 档给卡片角标用：20x20 命中区 + 14px 图标。
      final box = switch (size) {
        'xs' => 20.0,
        'sm' => 24.0,
        _ => null,
      };
      final glyph = switch (size) {
        'xs' => 14.0,
        'sm' => 20.0,
        _ => null,
      };
      final effectiveTooltip = (tooltip != null && tooltip.trim().isNotEmpty)
          ? tooltip
          : (semanticsLabel != null && semanticsLabel.isNotEmpty)
          ? semanticsLabel
          : '操作';
      final button = IconButton(
        onPressed: onPressed,
        icon: running
            ? AppDelayedLoading(
                loading: true,
                child: AppLoadingIndicator(
                  size: size == 'md' ? AppLoadingSize.sm : AppLoadingSize.xs,
                  color: color ?? scheme.primary,
                ),
              )
            : Icon(icon),
        tooltip: effectiveTooltip,
        color: color,
        visualDensity: VisualDensity.compact,
        // Material 3 的 IconButton 把尺寸折进 ButtonStyle，再被
        // VisualDensity 二次压缩，最终命中区会塌成图标本身大小
        // （constraints / style 里的 minimumSize 都不作数）。真正的
        // 命中区只能由父级的紧约束决定，所以用 SizedBox 兜住。
        style: box == null
            ? null
            : IconButton.styleFrom(
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                iconSize: glyph,
              ),
      );
      final labeled = Semantics(
        label: effectiveTooltip,
        button: true,
        container: true,
        excludeSemantics: true,
        child: button,
      );
      if (box == null) {
        return labeled;
      }
      return SizedBox.square(dimension: box, child: labeled);
    }
    final displayLabel = running && busyLabel.isNotEmpty ? busyLabel : label;
    final Widget child;
    if (running) {
      final spinnerColor = switch (variant) {
        'primary' => scheme.onPrimary,
        'danger' => scheme.onError,
        _ => scheme.primary,
      };
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          AppDelayedLoading(
            loading: true,
            child: Padding(
              padding: const EdgeInsets.only(right: AppSpacing.xs),
              child: AppLoadingIndicator(
                size: size == 'xs' ? AppLoadingSize.xs : AppLoadingSize.sm,
                color: spinnerColor,
              ),
            ),
          ),
          Text(displayLabel),
        ],
      );
    } else if (icon == null) {
      child = Text(displayLabel);
    } else {
      child = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: size == 'xs' ? 12 : (compact ? 14 : 16)),
          const SizedBox(width: AppSpacing.xxs),
          Text(displayLabel),
        ],
      );
    }
    // 主题给 FilledButton / TextButton / OutlinedButton 的 padding 与字号不同，
    // 同一行混排时高度和文字基线会错开；DSL 按钮统一收口到同一套几何度量。
    final height = switch (size) {
      'xs' => 22.0,
      'sm' => 24.0,
      _ => 34.0,
    };
    final fontSize = switch (size) {
      'xs' => 11.5,
      'sm' => 12.0,
      _ => 13.5,
    };
    final horizontalPadding = switch (size) {
      'xs' => 6.0,
      'sm' => 8.0,
      _ => 14.0,
    };
    final baseStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, height)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: size == 'md' ? 0 : 2,
        ),
      ),
      textStyle: WidgetStatePropertyAll(
        TextStyle(fontSize: fontSize, fontWeight: FontWeight.w500),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
      ),
      tapTargetSize: compact
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded,
      visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
    );
    return switch (variant) {
      'primary' => FilledButton(
        style: baseStyle,
        onPressed: onPressed,
        child: child,
      ),
      'text' => TextButton(
        style: baseStyle,
        onPressed: onPressed,
        child: child,
      ),
      'danger' => FilledButton(
        style: baseStyle.merge(
          FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
          ),
        ),
        onPressed: onPressed,
        child: child,
      ),
      _ => OutlinedButton(style: baseStyle, onPressed: onPressed, child: child),
    };
  }

  Future<void> _runAction(
    BuildContext context,
    List<PluginUiActionRef> actions,
  ) async {
    if (actions.isEmpty) {
      return;
    }
    if (node.type == 'button' && _propBool('validate')) {
      if (!controller.validateForm()) {
        return;
      }
    }
    final confirm = _map(_props['confirm']);
    if (confirm != null) {
      final confirmed = await showAppConfirm(
        context,
        title: _string(confirm['title']) ?? '确认操作',
        message: _string(confirm['message']) ?? '',
        actionLabel: _string(confirm['actionLabel']) ?? '继续',
      );
      if (!confirmed) {
        return;
      }
    }
    await controller.dispatchAll(actions);
  }

  Widget _buildUnknown(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text(
        '未知组件「${node.type}」',
        style: TextStyle(
          fontSize: AppTextSizes.small,
          color: scheme.onErrorContainer,
        ),
      ),
    );
  }

  List<Widget> _withVerticalGaps(List<Widget> children, double gap) {
    if (gap <= 0 || children.length <= 1) {
      return children;
    }
    final result = <Widget>[];
    for (var index = 0; index < children.length; index++) {
      if (index > 0) {
        result.add(SizedBox(height: gap));
      }
      result.add(children[index]);
    }
    return result;
  }

  TextAlign _textAlign(String? token) {
    return switch (token) {
      'center' => TextAlign.center,
      'end' => TextAlign.end,
      _ => TextAlign.start,
    };
  }

  String? _string(Object? value) => value is String ? value : null;

  /// 展示属性取值：支持字面量与 `{bind}`（`item.*` 在列表项里同样有效）。
  ///
  /// 这里用 [PluginUiController.resolveBoundValue] 保留原始类型（数字/布尔/
  /// 数组）；需要 `format` 的文本属性仍由 `resolveNodeValue` 处理。
  Object? _propValue(String key) => controller.resolveBoundValue(_props[key]);

  String? _propString(String key) {
    final value = _propValue(key);
    return value is String ? value : null;
  }

  int? _propInt(String key) {
    final value = _propValue(key);
    return value is num ? value.toInt() : null;
  }

  num? _propNum(String key) {
    final value = _propValue(key);
    return value is num ? value : null;
  }

  bool _propBool(String key) => _propValue(key) == true;

  bool _bool(Object? value) => value == true;

  int? _int(Object? value) => value is num ? value.toInt() : null;

  num? _num(Object? value) => value is num ? value : null;

  double _borderRadiusValue() {
    final raw = _props['border'];
    if (raw is Map) {
      final token = raw['radius'];
      if (token is String) {
        return switch (token) {
          'none' => 0,
          'xs' => AppRadii.xs,
          'sm' => AppRadii.sm,
          'md' => AppRadii.md,
          'lg' => AppRadii.lg,
          _ => AppRadii.md,
        };
      }
    }
    return AppRadii.md;
  }

  BoxDecoration? _containerDecoration(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    BoxBorder? border;
    final rawBorder = _props['border'];
    if (rawBorder is Map) {
      final rawWidth = rawBorder['width'];
      final width = rawWidth is num
          ? rawWidth.toDouble().clamp(1, 8).toDouble()
          : 1.0;
      final color = pluginHexColor(rawBorder['color']) ?? scheme.outlineVariant;
      border = Border.all(color: color, width: width);
    }
    List<BoxShadow>? shadows;
    final rawShadow = _propValue('shadow');
    final shadowToken = rawShadow is String ? rawShadow.trim() : null;
    switch (shadowToken) {
      case 'low':
        shadows = <BoxShadow>[
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.10),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ];
        break;
      case 'medium':
        shadows = <BoxShadow>[
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.14),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ];
        break;
      case 'high':
        shadows = <BoxShadow>[
          BoxShadow(
            color: scheme.shadow.withValues(alpha: 0.18),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ];
        break;
      default:
        shadows = null;
    }
    if (border == null && shadows == null) {
      return null;
    }
    return BoxDecoration(
      border: border,
      boxShadow: shadows,
      borderRadius: BorderRadius.circular(_borderRadiusValue()),
    );
  }

  /// 节点 `padding`：token（none/xs/sm/md/lg/xl）、0–96 数值、四边对象或绑定。
  EdgeInsets _paddingValue() {
    final value = _propValue('padding');
    if (value is num) {
      return EdgeInsets.all(value.toDouble().clamp(0, 96).toDouble());
    }
    if (value is String) {
      return EdgeInsets.all(pluginPadding(value));
    }
    if (value is Map) {
      return EdgeInsets.fromLTRB(
        _edgePadding(value['left']),
        _edgePadding(value['top']),
        _edgePadding(value['right']),
        _edgePadding(value['bottom']),
      );
    }
    return EdgeInsets.zero;
  }

  double _edgePadding(Object? value) {
    if (value is num) {
      return value.toDouble().clamp(0, 96).toDouble();
    }
    if (value is String) {
      return pluginPadding(value);
    }
    return 0;
  }

  Map<String, Object?>? _map(Object? value) {
    if (value is! Map) {
      return null;
    }
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is String) {
        result[key] = entry.value;
      }
    }
    return result;
  }

  List<Object?> _list(Object? value) {
    if (value is List) {
      return value.cast<Object?>();
    }
    return const <Object?>[];
  }

  static final Expando<PluginUiNode> _nodeCache = Expando<PluginUiNode>();

  PluginUiNode? _node(Object? value) {
    if (value is Map) {
      final cached = _nodeCache[value];
      if (cached != null) {
        return cached;
      }
    }
    final map = _map(value);
    if (map == null) {
      return null;
    }
    final type = _string(map['type']);
    if (type == null) {
      return null;
    }
    final children = <PluginUiNode>[];
    for (final child in _list(map['children'])) {
      final parsed = _node(child);
      if (parsed != null) {
        children.add(parsed);
      }
    }
    final parsed = PluginUiNode(
      type: type,
      children: children,
      props: map,
      testKey: _string(map['testKey']),
    );
    if (value is Map) {
      _nodeCache[value] = parsed;
    }
    return parsed;
  }

  PluginUiActionRef? _actionRef(Object? value) {
    final map = _map(value);
    if (map == null) {
      return null;
    }
    final action = _string(map['action']);
    if (action == null || action.isEmpty) {
      return null;
    }
    final rawTimeout = map['timeoutMs'];
    final rawDebounce = map['debounceMs'];
    final rawRetry = map['retry'];
    final thenActions = <PluginUiActionRef>[];
    final rawThen = map['then'];
    if (rawThen is List) {
      for (final entry in rawThen) {
        final nested = _actionRef(entry);
        if (nested != null) {
          thenActions.add(nested);
        }
      }
    }
    return PluginUiActionRef(
      action: action,
      params: _map(map['params']) ?? const <String, Object?>{},
      timeoutMs: rawTimeout is num ? rawTimeout.toInt() : null,
      debounceMs: rawDebounce is num ? rawDebounce.toInt() : null,
      retry: rawRetry is num ? rawRetry.toInt().clamp(0, 3).toInt() : null,
      then: thenActions,
    );
  }

  /// `onTap` / `onLongPress` 的多动作形态：数组逐项解析，单动作对象也兼容。
  List<PluginUiActionRef> _actionRefs(Object? value) {
    if (value is List) {
      final result = <PluginUiActionRef>[];
      for (final entry in value) {
        final action = _actionRef(entry);
        if (action != null) {
          result.add(action);
        }
      }
      return result;
    }
    final single = _actionRef(value);
    return single == null
        ? const <PluginUiActionRef>[]
        : <PluginUiActionRef>[single];
  }

  PluginUiCondition? _conditionFromRaw(Object? value, [int depth = 0]) {
    final map = _map(value);
    if (map == null || depth > 6) {
      return null;
    }
    for (final key in const <String>['all', 'any']) {
      final raw = map[key];
      if (raw is! List || raw.isEmpty) {
        continue;
      }
      final children = <PluginUiCondition>[];
      for (final item in raw) {
        final child = _conditionFromRaw(item, depth + 1);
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
    if (map.containsKey('not')) {
      final child = _conditionFromRaw(map['not'], depth + 1);
      if (child == null) {
        return null;
      }
      return PluginUiCondition(
        op: PluginUiConditionOp.not,
        children: <PluginUiCondition>[child],
      );
    }
    final path = _string(map['path']);
    if (path == null) {
      return null;
    }
    for (final entry in map.entries) {
      if (entry.key == 'path') {
        continue;
      }
      final op = PluginUiConditionOp.fromId(entry.key);
      if (op != null && !op.isComposite) {
        return PluginUiCondition(path: path, op: op, value: entry.value);
      }
    }
    return null;
  }
}

/// 在 `list` 模板里把当前项注入取值上下文。
///
/// 同时把 `form.<key>` 约束到「当前项槽位」`base.form[key][index]`：读取
/// 从这里取，写入走 [PluginUiController.setFormListItem]，解决列表项里的
/// 输入组件（开关/勾选/文本框）写不回主控制器 `form` 的问题。
class _ItemControllerView extends PluginUiController {
  _ItemControllerView({
    required this.base,
    required this.item,
    required this.index,
    required this.count,
  }) : super(
         pluginId: base.pluginId,
         document: base.document,
         dispatcher: base.dispatcher,
         env: base.env,
         initialState: base.state,
         initialForm: base.form,
         onToast: base.onToast,
       );

  final PluginUiController base;
  final Object? item;
  final int index;
  final int count;

  Future<bool> _runItemActionTree(
    PluginUiActionRef action, {
    Object? event,
  }) async {
    final resolved = resolveValue(action.params, event: event);
    final params = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    final ok = await base.dispatchPreparedStep(action, params);
    if (!ok) {
      return false;
    }
    for (final next in action.then) {
      final nextOk = await _runItemActionTree(next, event: event);
      if (!nextOk) {
        return false;
      }
    }
    return true;
  }

  /// 列表项里的多动作链：逐个按当前项解析参数后交给页面主控制器执行。
  @override
  Future<void> dispatchAll(List<PluginUiActionRef> actions) async {
    for (final action in actions) {
      final ok = await _runItemActionTree(action);
      if (!ok) {
        return;
      }
    }
  }

  /// 列表项里的按钮：参数按当前项解析，执行结果交给页面主控制器。
  @override
  Future<void> dispatch(PluginUiActionRef action) async {
    await _runItemActionTree(action);
  }

  /// 控件事件：按当前项 + 事件上下文解析参数，执行结果交给页面主控制器。
  @override
  Future<void> dispatchEvent(
    PluginUiActionRef action, {
    required Object? value,
  }) async {
    final event = <String, Object?>{'value': value, 'checked': value};
    await _runItemActionTree(action, event: event);
  }

  @override
  bool isBusy(String action, [Map<String, Object?> params = const {}]) {
    final resolved = resolveValue(params);
    return base.isBusy(
      action,
      resolved is Map<String, Object?> ? resolved : const <String, Object?>{},
    );
  }

  @override
  Object? resolvePath(String path, {Object? item, Object? event}) {
    if (path == 'item') {
      return this.item;
    }
    if (path == 'item.index') {
      return index;
    }
    if (path == 'item.count') {
      return count;
    }
    if (path.startsWith('item.')) {
      Object? current = this.item;
      for (final segment in path.substring('item.'.length).split('.')) {
        if (current is Map) {
          current = current[segment];
        } else if (current is List) {
          final position = int.tryParse(segment);
          if (position == null || position < 0 || position >= current.length) {
            return null;
          }
          current = current[position];
        } else {
          return null;
        }
      }
      return current;
    }
    if (path.startsWith('local.')) {
      return base.resolvePath(path, event: event);
    }
    if (path.startsWith('form.')) {
      final parts = path.substring('form.'.length).split('.');
      final key = parts.first;
      final list = base.form[key];
      if (list is! List) {
        // 列表项里的 `form.<key>` 只对「按行存的数组」做槽位解释；普通的
        // 全局表单字段（如源码文本）仍按页面主控制器读取，避免行内动作拿到
        // null 或误读成第 index 行。
        return baseResolve(path, event: event);
      }
      Object? current = index < list.length ? list[index] : null;
      for (final segment in parts.skip(1)) {
        if (current is Map) {
          current = current[segment];
        } else if (current is List) {
          final position = int.tryParse(segment);
          if (position == null || position < 0 || position >= current.length) {
            return null;
          }
          current = current[position];
        } else {
          return null;
        }
      }
      return current;
    }
    return baseResolve(path, event: event);
  }

  @override
  void setFormValue(String bind, Object? value) {
    if (bind.startsWith('local.')) {
      base.setFormValue(bind, value);
      return;
    }
    if (!bind.startsWith('form.')) {
      return;
    }
    final parts = bind.substring('form.'.length).split('.');
    if (parts.isEmpty || parts.first.isEmpty) {
      return;
    }
    final subPath = parts.skip(1).where((part) => part.isNotEmpty).toList();
    // 列表项的 form 绑定写进主控制器；如果主控制器本身就是列表项视图，
    // 逐层写入会落到同一槽位。
    base.setFormListItem(parts.first, index, subPath, value);
  }

  Object? baseResolve(String path, {Object? event}) =>
      super.resolvePath(path, event: event);
}

class _PluginTabs extends StatefulWidget {
  const _PluginTabs({
    required this.pluginId,
    required this.controller,
    required this.node,
    required this.bind,
    required this.gap,
    this.imageResolver,
  });

  final String pluginId;
  final PluginUiController controller;
  final PluginUiNode node;
  final String? bind;
  final double gap;
  final PluginImageResolver? imageResolver;

  @override
  State<_PluginTabs> createState() => _PluginTabsState();
}

class _PluginTabsState extends State<_PluginTabs> {
  int _localIndex = 0;

  List<PluginUiNode> get _tabs => widget.node.children
      .where((child) => child.type == 'tab')
      .toList(growable: false);

  int _selectedIndex(int count) {
    final bind = widget.bind;
    if (bind == null) {
      return _localIndex < 0 || _localIndex >= count ? 0 : _localIndex;
    }
    final raw = widget.controller.resolvePath(bind);
    final parsed = raw is num
        ? raw.toInt()
        : int.tryParse(raw?.toString() ?? '');
    final index = parsed ?? 0;
    return index >= 0 && index < count ? index : 0;
  }

  void _select(int index) {
    final bind = widget.bind;
    if (bind != null) {
      widget.controller.setFormValue(bind, index);
    } else {
      setState(() => _localIndex = index);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final tabs = _tabs;
        if (tabs.isEmpty) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final selected = _selectedIndex(tabs.length);
        final chips = <Widget>[];
        for (var index = 0; index < tabs.length; index++) {
          final tab = tabs[index];
          final label =
              widget.controller
                  .resolveNodeValue(tab.props['label'])
                  ?.toString() ??
              '';
          final rawIcon = widget.controller.resolveBoundValue(
            tab.props['icon'],
          );
          final iconName = rawIcon is String && rawIcon.trim().isNotEmpty
              ? rawIcon
              : null;
          final badge =
              widget.controller
                  .resolveNodeValue(tab.props['badge'])
                  ?.toString()
                  .trim() ??
              '';
          chips.add(
            ChoiceChip(
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (iconName != null) ...<Widget>[
                    Icon(pluginActionIcon(iconName), size: 16),
                    const SizedBox(width: AppSpacing.xxs),
                  ],
                  Text(label),
                  if (badge.isNotEmpty) ...<Widget>[
                    const SizedBox(width: AppSpacing.xxs),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(AppRadii.xs),
                      ),
                      child: Text(
                        badge,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.2,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              selected: index == selected,
              onSelected: (_) => _select(index),
            ),
          );
        }
        final gap = widget.gap <= 0 ? AppSpacing.xs : widget.gap;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(spacing: gap, runSpacing: gap, children: chips),
            if (widget.gap > 0) SizedBox(height: widget.gap),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) {
                final fade = FadeTransition(opacity: animation, child: child);
                return SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0.02, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: fade,
                );
              },
              child: KeyedSubtree(
                key: ValueKey<int>(selected),
                child: PluginUiRenderer(
                  pluginId: widget.pluginId,
                  controller: widget.controller,
                  node: tabs[selected],
                  imageResolver: widget.imageResolver,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DataGridRenderArgs {
  const _DataGridRenderArgs({
    required this.start,
    required this.limit,
    this.sortBy,
    this.sortOrder,
    this.onSort,
    this.headerOnly = false,
    this.bodyOnly = false,
  });

  final int start;
  final int limit;
  final String? sortBy;
  final String? sortOrder;
  final ValueChanged<String>? onSort;
  final bool headerOnly;
  final bool bodyOnly;
}

class _PluginDataGridHost extends StatefulWidget {
  const _PluginDataGridHost({
    required this.pageSize,
    required this.total,
    required this.stickyHeader,
    required this.hasSortable,
    required this.initialSortBy,
    required this.initialSortOrder,
    required this.builder,
  });

  final int? pageSize;
  final int total;
  final bool stickyHeader;
  final bool hasSortable;
  final String? initialSortBy;
  final String? initialSortOrder;
  final Widget Function(BuildContext context, _DataGridRenderArgs args)
  builder;

  @override
  State<_PluginDataGridHost> createState() => _PluginDataGridHostState();
}

class _PluginDataGridHostState extends State<_PluginDataGridHost> {
  int _page = 0;
  String? _sortBy;
  String? _sortOrder;

  @override
  void initState() {
    super.initState();
    _sortBy = widget.initialSortBy;
    _sortOrder = widget.initialSortOrder;
  }

  @override
  void didUpdateWidget(covariant _PluginDataGridHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSortBy != widget.initialSortBy ||
        oldWidget.initialSortOrder != widget.initialSortOrder) {
      _sortBy = widget.initialSortBy;
      _sortOrder = widget.initialSortOrder;
    }
    final count = _pageCount;
    if (_page >= count) {
      _page = count - 1;
    }
    if (_page < 0) {
      _page = 0;
    }
  }

  int get _pageCount {
    final pageSize = widget.pageSize;
    if (pageSize == null || pageSize <= 0 || widget.total <= pageSize) {
      return 1;
    }
    return (widget.total / pageSize).ceil();
  }

  void _toggleSort(String key) {
    setState(() {
      if (_sortBy == key) {
        _sortOrder = _sortOrder == 'desc' ? 'asc' : 'desc';
      } else {
        _sortBy = key;
        _sortOrder = 'asc';
      }
      _page = 0;
    });
  }

  Widget _pagerRow(int page, int count) {
    final pageSize = widget.pageSize;
    if (pageSize == null || count <= 1) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          TextButton(
            onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
            child: const Text('上一页'),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: Text('第 ${page + 1} / $count 页'),
          ),
          TextButton(
            onPressed: page < count - 1
                ? () => setState(() => _page = page + 1)
                : null,
            child: const Text('下一页'),
          ),
        ],
      ),
    );
  }

  Widget _buildFull(
    BuildContext context,
    int start,
    int limit,
    String? sortBy,
    String? sortOrder,
    ValueChanged<String>? onSort,
  ) {
    return widget.builder(
      context,
      _DataGridRenderArgs(
        start: start,
        limit: limit,
        sortBy: sortBy,
        sortOrder: sortOrder,
        onSort: onSort,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = _pageCount;
    final page = _page.clamp(0, count - 1).toInt();
    if (page != _page) {
      _page = page;
    }
    final pageSize = widget.pageSize;
    final start = pageSize != null ? page * pageSize : 0;
    final limit = pageSize ?? widget.total;
    final sortBy = _sortBy ?? widget.initialSortBy;
    final sortOrder = _sortOrder ?? widget.initialSortOrder;
    final onSort = widget.hasSortable ? _toggleSort : null;
    if (!widget.stickyHeader) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildFull(context, start, limit, sortBy, sortOrder, onSort),
          if (pageSize != null && count > 1) _pagerRow(page, count),
        ],
      );
    }
    return LayoutBuilder(
      builder: (layoutContext, constraints) {
        if (!constraints.maxHeight.isFinite) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _buildFull(context, start, limit, sortBy, sortOrder, onSort),
              if (pageSize != null && count > 1) _pagerRow(page, count),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.max,
          children: <Widget>[
            widget.builder(
              layoutContext,
              _DataGridRenderArgs(
                start: start,
                limit: limit,
                sortBy: sortBy,
                sortOrder: sortOrder,
                onSort: onSort,
                headerOnly: true,
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                child: widget.builder(
                  layoutContext,
                  _DataGridRenderArgs(
                    start: start,
                    limit: limit,
                    sortBy: sortBy,
                    sortOrder: sortOrder,
                    onSort: onSort,
                    bodyOnly: true,
                  ),
                ),
              ),
            ),
            if (pageSize != null && count > 1) _pagerRow(page, count),
          ],
        );
      },
    );
  }
}
class _PluginTextField extends StatefulWidget {
  const _PluginTextField({
    required this.pluginId,
    required this.controller,
    required this.bind,
    this.label,
    this.placeholder,
    this.maxLength,
    this.multiline = false,
    this.enabled = true,
    this.secret = false,
    this.autofocus = false,
    this.onChange,
    this.testKey,
  });

  final String pluginId;
  final PluginUiController controller;
  final String bind;
  final String? label;
  final String? placeholder;
  final int? maxLength;
  final bool multiline;
  final bool enabled;

  /// 密钥类输入：用密码框显示，避免 API Key 直接暴露在屏幕上。
  final bool secret;
  final bool autofocus;
  final PluginUiActionRef? onChange;
  final String? testKey;

  @override
  State<_PluginTextField> createState() => _PluginTextFieldState();
}

class _PluginTextFieldState extends State<_PluginTextField> {
  late final TextEditingController _text = TextEditingController(
    text: _current,
  );
  final FocusNode _focus = FocusNode();
  bool _obscured = true;

  String get _current {
    final value = widget.controller.resolvePath(widget.bind);
    return value == null ? '' : value.toString();
  }

  @override
  void didUpdateWidget(_PluginTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && _text.text != _current) {
      _text.text = _current;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: widget.testKey == null
          ? null
          : ValueKey<String>(
              'plugin:${widget.pluginId}:${widget.testKey}:input',
            ),
      controller: _text,
      focusNode: _focus,
      enabled: widget.enabled,
      maxLength: widget.maxLength,
      maxLines: widget.multiline ? 4 : 1,
      minLines: 1,
      autofocus: widget.autofocus,
      obscureText: widget.secret && _obscured,
      onChanged: (value) {
        widget.controller.setFormValue(widget.bind, value);
        final action = widget.onChange;
        if (action != null) {
          unawaited(widget.controller.dispatchEvent(action, value: value));
        }
      },
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.placeholder,
        counterText: widget.maxLength == null ? null : '',
        border: const OutlineInputBorder(),
        isDense: true,
        suffixIcon: widget.secret
            ? IconButton(
                tooltip: _obscured ? '显示' : '隐藏',
                icon: Icon(_obscured ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _obscured = !_obscured),
              )
            : null,
      ),
    );
  }
}

class _PluginNumberField extends StatefulWidget {
  const _PluginNumberField({
    required this.controller,
    required this.bind,
    this.label,
    this.min,
    this.max,
    this.step,
    this.stepper = false,
    this.suffix,
    this.enabled = true,
  });

  final PluginUiController controller;
  final String bind;
  final String? label;
  final num? min;
  final num? max;
  final num? step;
  final bool stepper;
  final String? suffix;
  final bool enabled;

  @override
  State<_PluginNumberField> createState() => _PluginNumberFieldState();
}

class _PluginNumberFieldState extends State<_PluginNumberField> {
  late final TextEditingController _text = TextEditingController(
    text: _currentText,
  );
  final FocusNode _focus = FocusNode();
  String? _error;

  String get _currentText {
    final value = widget.controller.resolvePath(widget.bind);
    if (value is num) {
      return value is int ? value.toString() : value.toString();
    }
    return '';
  }

  @override
  void didUpdateWidget(_PluginNumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && _text.text != _currentText) {
      _text.text = _currentText;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  num _currentNumber() {
    final raw = widget.controller.resolvePath(widget.bind);
    if (raw is num) {
      return raw;
    }
    return num.tryParse(_text.text.trim()) ?? 0;
  }

  void _stepBy(int direction) {
    final step = widget.step ?? 1;
    if (step <= 0) {
      return;
    }
    var next = _currentNumber() + direction * step;
    if (widget.min != null && next < widget.min!) {
      next = widget.min!;
    }
    if (widget.max != null && next > widget.max!) {
      next = widget.max!;
    }
    if (next is double && next == next.roundToDouble()) {
      next = next.toInt();
    }
    _text.text = next.toString();
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    setState(() => _error = null);
    widget.controller.setFormValue(widget.bind, next);
  }

  void _onChanged(String value) {
    final text = value.trim();
    if (text.isEmpty) {
      setState(() => _error = null);
      widget.controller.setFormValue(widget.bind, null);
      return;
    }
    final number = num.tryParse(text);
    if (number == null) {
      setState(() => _error = '请输入数字');
      return;
    }
    if (widget.min != null && number < widget.min!) {
      setState(() => _error = '不能小于 ${widget.min}');
      return;
    }
    if (widget.max != null && number > widget.max!) {
      setState(() => _error = '不能大于 ${widget.max}');
      return;
    }
    setState(() => _error = null);
    widget.controller.setFormValue(widget.bind, number);
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentNumber();
    final canDecrement =
        widget.enabled && (widget.min == null || current > widget.min!);
    final canIncrement =
        widget.enabled && (widget.max == null || current < widget.max!);
    return TextField(
      controller: _text,
      focusNode: _focus,
      enabled: widget.enabled,
      keyboardType: const TextInputType.numberWithOptions(
        decimal: true,
        signed: true,
      ),
      onChanged: _onChanged,
      decoration: InputDecoration(
        labelText: widget.label,
        suffixText: widget.suffix,
        suffixIcon: widget.stepper
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    tooltip: '减少',
                    icon: const Icon(Icons.remove, size: 18),
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: canDecrement ? () => _stepBy(-1) : null,
                  ),
                  IconButton(
                    tooltip: '增加',
                    icon: const Icon(Icons.add, size: 18),
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: canIncrement ? () => _stepBy(1) : null,
                  ),
                ],
              )
            : null,
        errorText: _error,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
    );
  }
}

class _PluginSliderField extends StatefulWidget {
  const _PluginSliderField({
    required this.controller,
    required this.bind,
    this.label,
    required this.min,
    required this.max,
    this.step,
    this.format,
    this.enabled = true,
    this.onChange,
    this.testKey,
  });

  final PluginUiController controller;
  final String bind;
  final String? label;
  final double min;
  final double max;
  final double? step;
  final String? format;
  final bool enabled;
  final PluginUiActionRef? onChange;
  final String? testKey;

  @override
  State<_PluginSliderField> createState() => _PluginSliderFieldState();
}

class _PluginSliderFieldState extends State<_PluginSliderField> {
  double? _dragValue;

  double get _lower => widget.min;
  double get _upper => widget.max <= widget.min ? widget.min : widget.max;

  double _clamp(double value) {
    if (_upper <= _lower) {
      return _lower;
    }
    return value.clamp(_lower, _upper).toDouble();
  }

  double get _boundValue {
    final raw = widget.controller.resolvePath(widget.bind);
    return _clamp(raw is num ? raw.toDouble() : _lower);
  }

  String _displayValue(double value) {
    switch (widget.format) {
      case 'percent':
        return '${(value * 100).round()}%';
      case 'int':
        return '${value.round()}';
      default:
        final step = widget.step;
        if (step != null && step > 0 && step < 1) {
          final digits = (1 / step).round().toString().length - 1;
          return value.toStringAsFixed(digits);
        }
        return value.toStringAsFixed(2);
    }
  }

  void _commit(double value) {
    final next = _clamp(value);
    widget.controller.setFormValue(widget.bind, next);
    final action = widget.onChange;
    if (action != null) {
      unawaited(widget.controller.dispatch(action));
    }
  }

  @override
  void didUpdateWidget(covariant _PluginSliderField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bind != widget.bind) {
      _dragValue = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = _clamp(_dragValue ?? _boundValue);
    final step = widget.step;
    final divisions = step != null && step > 0 && _upper > _lower
        ? ((_upper - _lower) / step).round()
        : null;
    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 4,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
      ),
      child: Slider(
        key: widget.testKey == null
            ? null
            : ValueKey<String>('plugin-slider-${widget.testKey}'),
        value: value,
        min: _lower,
        max: _upper,
        divisions: divisions != null && divisions > 0 ? divisions : null,
        label: _displayValue(value),
        activeColor: scheme.primary,
        onChanged: widget.enabled
            ? (next) => setState(() => _dragValue = next)
            : null,
        onChangeEnd: widget.enabled
            ? (next) {
                setState(() => _dragValue = null);
                _commit(next);
              }
            : null,
      ),
    );
    final label = widget.label;
    if (label == null || label.trim().isEmpty) {
      return slider;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
            Text(
              _displayValue(value),
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
        slider,
      ],
    );
  }
}

class _PluginSelectField extends StatelessWidget {
  const _PluginSelectField({
    required this.controller,
    required this.bind,
    this.label,
    this.placeholder,
    required this.options,
    this.onChange,
  });

  final PluginUiController controller;
  final String bind;
  final String? label;
  final String? placeholder;
  final List<Object?> options;
  final PluginUiActionRef? onChange;

  @override
  Widget build(BuildContext context) {
    final entries = <_SelectOption>[];
    for (final raw in options) {
      final map = raw is Map ? raw : null;
      if (map == null) {
        continue;
      }
      final value = map['value'];
      final text = map['label'];
      if (text is String && value != null) {
        entries.add(_SelectOption(value: value, label: text));
      }
    }
    final current = controller.resolvePath(bind);
    _SelectOption? selected;
    for (final entry in entries) {
      if (entry.value == current ||
          entry.value.toString() == current?.toString()) {
        selected = entry;
        break;
      }
    }
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<Object?>(
          value: selected?.value,
          isDense: true,
          isExpanded: true,
          hint: placeholder == null ? null : Text(placeholder!),
          items: <DropdownMenuItem<Object?>>[
            for (final entry in entries)
              DropdownMenuItem<Object?>(
                value: entry.value,
                child: Text(entry.label),
              ),
          ],
          onChanged: (value) {
            controller.setFormValue(bind, value);
            final action = onChange;
            if (action != null) {
              unawaited(controller.dispatchEvent(action, value: value));
            }
          },
        ),
      ),
    );
  }
}

class _SelectOption {
  const _SelectOption({required this.value, required this.label});

  final Object? value;
  final String label;
}

class _PluginSwitchField extends StatefulWidget {
  const _PluginSwitchField({
    required this.controller,
    required this.bind,
    this.label,
    this.description,
    this.onChange,
  });

  final PluginUiController controller;
  final String bind;
  final String? label;
  final String? description;
  final PluginUiActionRef? onChange;

  @override
  State<_PluginSwitchField> createState() => _PluginSwitchFieldState();
}

class _PluginSwitchFieldState extends State<_PluginSwitchField> {
  bool? _pending;

  @override
  void didUpdateWidget(covariant _PluginSwitchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bind != widget.bind) {
      _pending = null;
    }
  }

  Future<void> _toggle(bool next) async {
    final action = widget.onChange;
    widget.controller.setFormValue(widget.bind, next);
    if (action == null) {
      return;
    }
    setState(() => _pending = next);
    try {
      await widget.controller.dispatchEvent(action, value: next);
    } finally {
      if (mounted) {
        setState(() => _pending = null);
      } else {
        _pending = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value =
        _pending ?? (widget.controller.resolvePath(widget.bind) == true);
    final busy = _pending != null;
    final onChanged = busy ? null : (bool next) => unawaited(_toggle(next));
    final label = widget.label;
    final description = widget.description;
    final hasLabel = label != null && label.isNotEmpty;
    final hasDescription = description != null && description.isNotEmpty;
    if (!hasLabel && !hasDescription) {
      return Switch(value: value, onChanged: onChanged);
    }
    return SwitchListTile(
      value: value,
      contentPadding: EdgeInsets.zero,
      title: Text(label ?? ''),
      subtitle: description == null ? null : Text(description),
      onChanged: onChanged,
    );
  }
}

class _PluginRepeaterField extends StatefulWidget {
  const _PluginRepeaterField({
    required this.pluginId,
    required this.controller,
    required this.bind,
    required this.item,
    required this.minItems,
    required this.maxItems,
    this.itemMaxLength,
    required this.addLabel,
    required this.removeLabel,
    this.testKey,
  });

  final String pluginId;
  final PluginUiController controller;
  final String bind;
  final PluginUiNode? item;
  final int minItems;
  final int maxItems;
  final int? itemMaxLength;
  final String addLabel;
  final String removeLabel;
  final String? testKey;

  @override
  State<_PluginRepeaterField> createState() => _PluginRepeaterFieldState();
}

class _PluginRepeaterFieldState extends State<_PluginRepeaterField> {
  final List<TextEditingController> _controllers = <TextEditingController>[];

  /// 每一行的稳定身份；删除中间行时按 id 复用 Element，不让后面的输入框继承
  /// 前一行残留下来的选区/组合输入状态。
  final List<int> _rowIds = <int>[];
  int _nextRowId = 0;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_PluginRepeaterField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _sync() {
    final values = widget.controller
        .listValue(widget.bind)
        .map((value) => value?.toString() ?? '')
        .toList(growable: false);
    while (_controllers.length < values.length) {
      _controllers.add(TextEditingController());
      _rowIds.add(_nextRowId++);
    }
    while (_controllers.length > values.length) {
      _controllers.removeLast().dispose();
      if (_rowIds.isNotEmpty) {
        _rowIds.removeLast();
      }
    }
    for (var index = 0; index < values.length; index++) {
      if (_controllers[index].text != values[index]) {
        _controllers[index].text = values[index];
      }
    }
  }

  void _commit() {
    widget.controller.setFormValue(widget.bind, <String>[
      for (final controller in _controllers) controller.text,
    ]);
  }

  void _add() {
    if (_controllers.length >= widget.maxItems) {
      return;
    }
    setState(() {
      _controllers.add(TextEditingController());
      _rowIds.add(_nextRowId++);
    });
    _commit();
  }

  void _remove(int index) {
    if (_controllers.length <= widget.minItems) {
      return;
    }
    setState(() {
      _controllers.removeAt(index).dispose();
      if (index < _rowIds.length) {
        _rowIds.removeAt(index);
      }
    });
    _commit();
  }

  String get _keyPrefix =>
      'plugin:${widget.pluginId}:${widget.testKey ?? 'repeater'}';

  @override
  Widget build(BuildContext context) {
    final itemProps = widget.item?.props ?? const <String, Object?>{};
    final multiline = itemProps['multiline'] == true;
    final maxLength =
        widget.itemMaxLength ??
        (itemProps['maxLength'] is num
            ? (itemProps['maxLength']! as num).toInt()
            : null);
    final placeholder = itemProps['placeholder'];
    final canAdd = _controllers.length < widget.maxItems;
    final canRemove = _controllers.length > widget.minItems;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var index = 0; index < _controllers.length; index++)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: ValueKey<String>(
                      '$_keyPrefix-row-${_rowIds.length > index ? _rowIds[index] : index}',
                    ),
                    controller: _controllers[index],
                    maxLength: maxLength,
                    maxLines: multiline ? 4 : 1,
                    minLines: 1,
                    onChanged: (_) => _commit(),
                    decoration: InputDecoration(
                      hintText: placeholder is String ? placeholder : null,
                      counterText: maxLength == null ? null : '',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                IconButton(
                  key: ValueKey<String>(
                    '$_keyPrefix-remove-${_rowIds.length > index ? _rowIds[index] : index}',
                  ),
                  tooltip: widget.removeLabel,
                  onPressed: canRemove ? () => _remove(index) : null,
                  icon: const Icon(
                    Icons.remove_circle_outline_rounded,
                    size: 18,
                  ),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey<String>('$_keyPrefix-add'),
            onPressed: canAdd ? _add : null,
            icon: const Icon(Icons.add_rounded, size: 17),
            label: Text(widget.addLabel),
          ),
        ),
      ],
    );
  }
}

/// `dialog` 节点的宿主：`bind` 为真时弹出模态框，关闭或动作写回 false 时收起。
///
/// 模态框内容复用同一套渲染器与控制器；`bind` 必须在 `form.*` 下，宿主在
/// 用户点关闭/遮罩时写回 `false`，动作也可以通过返回 `form` 关闭它。
class _PluginSection extends StatefulWidget {
  const _PluginSection({
    required this.controller,
    required this.title,
    required this.description,
    required this.background,
    required this.gap,
    required this.children,
    required this.actions,
    required this.collapsible,
    required this.collapsedBind,
  });

  final PluginUiController controller;
  final String title;
  final String? description;
  final Color? background;
  final double gap;
  final List<Widget> children;
  final List<Widget> actions;
  final bool collapsible;
  final String? collapsedBind;

  @override
  State<_PluginSection> createState() => _PluginSectionState();
}

class _PluginSectionState extends State<_PluginSection> {
  bool _localCollapsed = false;

  bool get _collapsed {
    final bind = widget.collapsedBind;
    if (bind != null) {
      return widget.controller.resolvePath(bind) == true;
    }
    return _localCollapsed;
  }

  void _toggle() {
    final bind = widget.collapsedBind;
    if (bind != null) {
      widget.controller.setFormValue(bind, !_collapsed);
    } else {
      setState(() => _localCollapsed = !_localCollapsed);
    }
  }

  List<Widget> _withGaps(List<Widget> items, double gap) {
    if (gap <= 0 || items.length <= 1) {
      return items;
    }
    final result = <Widget>[];
    for (var index = 0; index < items.length; index++) {
      if (index > 0) {
        result.add(SizedBox(height: gap));
      }
      result.add(items[index]);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final description = widget.description;
    final collapsed = _collapsed;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          widget.title,
          style: TextStyle(
            fontSize: AppTextSizes.titleLarge,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        if (description != null && description.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            description,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    final actionWidgets = <Widget>[];
    for (var index = 0; index < widget.actions.length; index++) {
      if (index > 0) {
        actionWidgets.add(const SizedBox(width: AppSpacing.xxs));
      }
      actionWidgets.add(widget.actions[index]);
    }
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(child: titleBlock),
        if (actionWidgets.isNotEmpty)
          Row(mainAxisSize: MainAxisSize.min, children: actionWidgets),
        if (widget.collapsible)
          IconButton(
            onPressed: _toggle,
            tooltip: collapsed ? '展开' : '折叠',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded,
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
    final contentChildren = <Widget>[];
    if (!collapsed) {
      contentChildren.add(const SizedBox(height: AppSpacing.sm));
      contentChildren.addAll(_withGaps(widget.children, widget.gap));
    }
    return Material(
      color: widget.background ?? scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[header, ...contentChildren],
        ),
      ),
    );
  }
}

class _PluginDialogHost extends StatefulWidget {
  const _PluginDialogHost({
    required this.pluginId,
    required this.controller,
    required this.node,
    required this.bind,
    required this.title,
    required this.description,
    required this.closeLabel,
    required this.gap,
    required this.size,
    required this.actions,
    required this.imageResolver,
  });

  final String pluginId;
  final PluginUiController controller;
  final PluginUiNode node;
  final String bind;
  final String title;
  final String? description;
  final String closeLabel;
  final double gap;
  final String size;
  final List<PluginUiNode> actions;
  final PluginImageResolver? imageResolver;

  @override
  State<_PluginDialogHost> createState() => _PluginDialogHostState();
}

class _PluginDialogHostState extends State<_PluginDialogHost> {
  bool _showing = false;
  bool _syncScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant _PluginDialogHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    _scheduleSync();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() => _scheduleSync();

  void _scheduleSync() {
    if (_syncScheduled) {
      return;
    }
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) {
        return;
      }
      _sync();
    });
  }

  void _sync() {
    final open = widget.controller.resolvePath(widget.bind) == true;
    if (open && !_showing) {
      _showing = true;
      unawaited(_present());
      return;
    }
    if (!open && _showing) {
      _showing = false;
      final navigator = Navigator.of(context, rootNavigator: true);
      if (navigator.canPop()) {
        navigator.pop();
      }
    }
  }

  Future<void> _present() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return _PluginDialogContent(
          pluginId: widget.pluginId,
          controller: widget.controller,
          node: widget.node,
          title: widget.title,
          description: widget.description,
          closeLabel: widget.closeLabel,
          gap: widget.gap,
          size: widget.size,
          actions: widget.actions,
          imageResolver: widget.imageResolver,
        );
      },
    );
    if (!mounted) {
      return;
    }
    _showing = false;
    if (widget.controller.resolvePath(widget.bind) == true) {
      widget.controller.setFormValue(widget.bind, false);
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _PluginDialogContent extends StatelessWidget {
  const _PluginDialogContent({
    required this.pluginId,
    required this.controller,
    required this.node,
    required this.title,
    required this.description,
    required this.closeLabel,
    required this.gap,
    required this.size,
    required this.actions,
    required this.imageResolver,
  });

  final String pluginId;
  final PluginUiController controller;
  final PluginUiNode node;
  final String title;
  final String? description;
  final String closeLabel;
  final double gap;
  final String size;
  final List<PluginUiNode> actions;
  final PluginImageResolver? imageResolver;

  double get _width => switch (size) {
    'sm' => 360,
    'lg' => 720,
    _ => 520,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = PluginUiNode(
      type: 'column',
      children: node.children,
      props: <String, Object?>{'gap': gap},
    );
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return AlertDialog(
          title: Row(
            children: <Widget>[
              Expanded(child: Text(title)),
              IconButton(
                key: ValueKey<String>('plugin:$pluginId:dialog-close'),
                tooltip: closeLabel,
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          content: SizedBox(
            width: _width,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (description != null &&
                      description!.isNotEmpty) ...<Widget>[
                    Text(
                      description!,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  PluginUiRenderer(
                    pluginId: pluginId,
                    controller: controller,
                    node: content,
                    imageResolver: imageResolver,
                  ),
                ],
              ),
            ),
          ),
          actions: actions.isEmpty
              ? <Widget>[
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: Text(closeLabel),
                  ),
                ]
              : <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (final actionNode in actions)
                        PluginUiRenderer(
                          pluginId: pluginId,
                          controller: controller,
                          node: actionNode,
                          imageResolver: imageResolver,
                        ),
                    ],
                  ),
                ],
        );
      },
    );
  }
}

class _DataGridColumn {
  const _DataGridColumn({
    required this.key,
    required this.label,
    this.align,
    this.format,
    this.width,
    this.sortable = false,
  });

  final String key;
  final String label;
  final String? align;
  final String? format;
  final double? width;
  final bool sortable;
}

class _DataGridAction {
  const _DataGridAction({
    required this.label,
    required this.variant,
    required this.action,
    this.confirm,
    this.disabledIf,
  });

  final String label;
  final String variant;
  final PluginUiActionRef action;
  final Map<String, Object?>? confirm;
  final PluginUiCondition? disabledIf;
}

/// 带行号的多行代码输入，复用日记/工程文件共用的 [CodeEditor]。
class _PluginCodeEditor extends StatefulWidget {
  const _PluginCodeEditor({
    required this.pluginId,
    required this.controller,
    required this.bind,
    this.label,
    this.placeholder,
    this.enabled = true,
    required this.minLines,
    required this.maxLines,
    this.testKey,
  });

  final String pluginId;
  final PluginUiController controller;
  final String bind;
  final String? label;
  final String? placeholder;
  final bool enabled;
  final int minLines;
  final int maxLines;
  final String? testKey;

  @override
  State<_PluginCodeEditor> createState() => _PluginCodeEditorState();
}

class _PluginCodeEditorState extends State<_PluginCodeEditor> {
  late final TextEditingController _text = TextEditingController(
    text: _current,
  );
  final FocusNode _focus = FocusNode();

  String get _current {
    final value = widget.controller.resolvePath(widget.bind);
    return value == null ? '' : value.toString();
  }

  @override
  void didUpdateWidget(_PluginCodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && _text.text != _current) {
      _text.text = _current;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lines = widget.maxLines < widget.minLines
        ? widget.minLines
        : widget.maxLines;
    final height = (lines * 22 + 28).toDouble().clamp(120.0, 480.0);
    final editor = Container(
      key: widget.testKey == null
          ? null
          : ValueKey<String>('plugin:${widget.pluginId}:${widget.testKey}'),
      height: height,
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      clipBehavior: Clip.antiAlias,
      child: CodeEditor(
        controller: _text,
        focusNode: _focus,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          height: 1.45,
          fontFamily: 'Consolas',
          fontFamilyFallback: const <String>['Menlo', 'monospace'],
          color: scheme.onSurface,
        ),
        hintText: widget.placeholder,
        hintMaxLines: 2,
        onChanged: (value) =>
            widget.controller.setFormValue(widget.bind, value),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.xs,
          AppSpacing.sm,
          AppSpacing.xs,
        ),
      ),
    );
    final content = widget.enabled
        ? editor
        : ExcludeFocus(
            child: AbsorbPointer(child: Opacity(opacity: 0.55, child: editor)),
          );
    final label = widget.label;
    if (label == null || label.isEmpty) {
      return content;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        content,
      ],
    );
  }
}

/// 数据源列表：按页向宿主动作取数，只渲染已加载的窗口。
class _PluginPagedList extends StatefulWidget {
  const _PluginPagedList({
    required this.pluginId,
    required this.controller,
    required this.node,
    required this.action,
    required this.baseParams,
    required this.pageSize,
    required this.itemsKey,
    required this.keyField,
    required this.emptyText,
    this.imageResolver,
  });

  final String pluginId;
  final PluginUiController controller;
  final PluginUiNode node;
  final String action;
  final Map<String, Object?> baseParams;
  final int pageSize;
  final String itemsKey;
  final String keyField;
  final String emptyText;
  final PluginImageResolver? imageResolver;

  @override
  State<_PluginPagedList> createState() => _PluginPagedListState();
}

class _PluginPagedListState extends State<_PluginPagedList> {
  final List<Object?> _items = <Object?>[];
  bool _loading = false;
  bool _hasMore = true;
  String? _error;
  int _offset = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMore());
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await widget.controller.runSilently(
      widget.action,
      <String, Object?>{
        ...widget.baseParams,
        'offset': _offset,
        'limit': widget.pageSize,
      },
    );
    if (!mounted) {
      return;
    }
    if (!result.ok) {
      setState(() {
        _loading = false;
        _error = result.message ?? '加载失败';
      });
      return;
    }
    final raw = result.state[widget.itemsKey];
    final rows = raw is List ? raw.cast<Object?>() : const <Object?>[];
    setState(() {
      _loading = false;
      _items.addAll(rows);
      _offset += rows.length;
      _hasMore = rows.length >= widget.pageSize;
    });
  }

  String? _identity(Object? item) {
    if (item is! Map) {
      return null;
    }
    final value = item[widget.keyField];
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_items.isEmpty && _loading) {
      return const AppSkeletonList(rows: 3, padding: EdgeInsets.zero);
    }
    if (_items.isEmpty && !_loading && _error == null) {
      return Text(
        widget.emptyText,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    final taken = <String>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var index = 0; index < _items.length; index++) _item(index, taken),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              _error!,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                color: scheme.error,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: _loading
              ? const AppLinearProgress(minHeight: 2)
              : _hasMore
              ? Align(
                  alignment: Alignment.center,
                  child: TextButton(
                    onPressed: _loadMore,
                    child: const Text('加载更多'),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _item(int index, Set<String> taken) {
    final identity = _identity(_items[index]);
    final renderer = PluginUiRenderer(
      pluginId: widget.pluginId,
      controller: _ItemControllerView(
        base: widget.controller,
        item: _items[index],
        index: index,
        count: _items.length,
      ),
      node: widget.node,
      imageResolver: widget.imageResolver,
    );
    if (identity == null || !taken.add(identity)) {
      return renderer;
    }
    return KeyedSubtree(
      key: ValueKey<String>('plugin:${widget.pluginId}:list:$identity'),
      child: renderer,
    );
  }
}

Object? _readPluginItemField(Object? item, String path) {
  Object? current = item;
  for (final segment in path.split('.')) {
    if (segment.isEmpty) {
      continue;
    }
    if (current is Map) {
      current = current[segment];
    } else if (current is List) {
      final index = int.tryParse(segment);
      if (index == null || index < 0 || index >= current.length) {
        return null;
      }
      current = current[index];
    } else {
      return null;
    }
  }
  return current;
}

int _comparePluginItemValues(Object? a, Object? b) {
  if (a is num && b is num) {
    return a.compareTo(b);
  }
  final left = a == null ? '' : a.toString();
  final right = b == null ? '' : b.toString();
  return left.compareTo(right);
}

List<Object?> _sortPluginItems(
  List<Object?> items,
  String? sortBy,
  String? sortOrder,
) {
  if (sortBy == null || sortBy.trim().isEmpty) {
    return List<Object?>.of(items);
  }
  final path = sortBy.trim();
  final descending = (sortOrder ?? '').trim().toLowerCase() == 'desc';
  final indexed = <({int index, Object? item})>[
    for (var index = 0; index < items.length; index++)
      (index: index, item: items[index]),
  ];
  indexed.sort((a, b) {
    final comparison = _comparePluginItemValues(
      _readPluginItemField(a.item, path),
      _readPluginItemField(b.item, path),
    );
    if (comparison != 0) {
      return descending ? -comparison : comparison;
    }
    return a.index.compareTo(b.index);
  });
  return <Object?>[for (final entry in indexed) entry.item];
}

bool _matchesPluginSearch(Object? item, String query, List<String> fields) {
  final needle = query.toLowerCase();
  if (fields.isNotEmpty) {
    for (final field in fields) {
      final value = _readPluginItemField(item, field);
      if (value is Map || value is List || value == null) {
        continue;
      }
      if (value.toString().toLowerCase().contains(needle)) {
        return true;
      }
    }
    return false;
  }
  return _containsPluginScalar(item, needle);
}

bool _containsPluginScalar(Object? value, String needle) {
  if (value == null) {
    return false;
  }
  if (value is Map) {
    return value.values.any((entry) => _containsPluginScalar(entry, needle));
  }
  if (value is List) {
    return value.any((entry) => _containsPluginScalar(entry, needle));
  }
  if (value is String || value is num || value is bool) {
    return value.toString().toLowerCase().contains(needle);
  }
  return false;
}

/// 节点过渡配置：`transition` 既支持 `fade` / `slide` 简写，也支持
/// `{type, durationMs, curve, offset, direction}` 对象。
class _TransitionConfig {
  const _TransitionConfig({
    required this.type,
    required this.duration,
    required this.inCurve,
    required this.outCurve,
    required this.offset,
    required this.direction,
  });

  final String type;
  final Duration duration;
  final Curve inCurve;
  final Curve outCurve;
  final double offset;
  final String direction;

  static const Duration defaultDuration = Duration(milliseconds: 220);
  static const double defaultOffset = 0.08;

  static _TransitionConfig? parse(Object? raw) {
    if (raw is String) {
      if (raw != 'fade' && raw != 'slide') {
        return null;
      }
      return _TransitionConfig(
        type: raw,
        duration: defaultDuration,
        inCurve: Curves.easeOutCubic,
        outCurve: Curves.easeInCubic,
        offset: defaultOffset,
        direction: 'down',
      );
    }
    if (raw is! Map) {
      return null;
    }
    final type = raw['type'] is String ? raw['type'] as String : 'fade';
    if (type != 'fade' && type != 'slide') {
      return null;
    }
    final rawDuration = raw['durationMs'];
    final durationMs = rawDuration is num
        ? rawDuration.toInt().clamp(80, 600)
        : defaultDuration.inMilliseconds;
    final curveName = raw['curve'] is String
        ? raw['curve'] as String
        : 'easeOutCubic';
    final rawOffset = raw['offset'];
    final offset = rawOffset is num
        ? rawOffset.toDouble().clamp(0.0, 0.5)
        : defaultOffset;
    final direction = raw['direction'] is String
        ? raw['direction'] as String
        : 'down';
    return _TransitionConfig(
      type: type,
      duration: Duration(milliseconds: durationMs),
      inCurve: _curveFor(curveName),
      outCurve: Curves.easeInCubic,
      offset: offset,
      direction: direction,
    );
  }

  static Curve _curveFor(String name) {
    return switch (name) {
      'linear' => Curves.linear,
      'ease' => Curves.ease,
      'easeIn' => Curves.easeIn,
      'easeOut' => Curves.easeOut,
      'easeInOut' => Curves.easeInOut,
      'easeInCubic' => Curves.easeInCubic,
      'easeInOutCubic' => Curves.easeInOutCubic,
      'fastOutSlowIn' => Curves.fastOutSlowIn,
      _ => Curves.easeOutCubic,
    };
  }
}

/// 通用点击包装：任意节点都能挂 `onTap` / `onLongPress`。
///
/// 不用 `InkWell`：插件页与卡片不保证有 Material 祖先，这里只需要命中区域、
/// 手型光标与轻量悬停/按压高亮。
class _PluginTappable extends StatefulWidget {
  const _PluginTappable({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.decoration,
    this.borderRadius,
    this.hoverBackground,
    this.pressedBackground,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final BoxDecoration? decoration;
  final BorderRadius? borderRadius;
  final Color? hoverBackground;
  final Color? pressedBackground;

  @override
  State<_PluginTappable> createState() => _PluginTappableState();
}

class _PluginTappableState extends State<_PluginTappable> {
  bool _hover = false;
  bool _pressed = false;
  bool _focused = false;

  void _setHover(bool value) {
    if (!mounted || _hover == value) {
      return;
    }
    setState(() => _hover = value);
  }

  void _setPressed(bool value) {
    if (!mounted || _pressed == value) {
      return;
    }
    setState(() => _pressed = value);
  }

  void _setFocused(bool value) {
    if (!mounted || _focused == value) {
      return;
    }
    setState(() => _focused = value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasStateBackground =
        widget.hoverBackground != null || widget.pressedBackground != null;
    final highlight = !hasStateBackground && (_hover || _pressed || _focused);
    final interactive = widget.onTap != null;
    final radius = widget.borderRadius ?? BorderRadius.circular(AppRadii.sm);
    Color? stateColor;
    if (_pressed) {
      stateColor = widget.pressedBackground ?? widget.hoverBackground;
    } else if (_hover) {
      stateColor = widget.hoverBackground;
    }
    Widget content = widget.child;
    if (widget.decoration != null || hasStateBackground) {
      final base = widget.decoration ?? BoxDecoration(borderRadius: radius);
      final decoration = base.copyWith(
        color: stateColor ?? base.color,
        borderRadius: base.borderRadius ?? radius,
      );
      content = AnimatedContainer(
        duration: AppMotion.fast,
        decoration: decoration,
        child: widget.child,
      );
    }
    final tappable = MouseRegion(
      cursor: interactive || widget.onLongPress != null
          ? SystemMouseCursors.click
          : (hasStateBackground
                ? SystemMouseCursors.basic
                : SystemMouseCursors.basic),
      onEnter: (_) => _setHover(true),
      onExit: (_) => _setHover(false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) => _setPressed(true),
        onTapUp: (_) => _setPressed(false),
        onTapCancel: () => _setPressed(false),
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: Stack(
          children: <Widget>[
            content,
            if (highlight)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(
                        alpha: _pressed ? 0.10 : 0.06,
                      ),
                      border: _focused
                          ? Border.all(color: scheme.primary, width: 1.5)
                          : null,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return FocusableActionDetector(
      enabled: interactive,
      onShowFocusHighlight: _setFocused,
      shortcuts: interactive
          ? const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            }
          : null,
      actions: interactive
          ? <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (intent) {
                  widget.onTap?.call();
                  return null;
                },
              ),
            }
          : null,
      child: tappable,
    );
  }
}

/// 本地 `list` 的行：数据与模板放在一起，交给 [_PluginAnimatedListBody] 做增删动画。
class _PluginAnimatedListRow {
  const _PluginAnimatedListRow({
    required this.key,
    required this.node,
    required this.item,
    required this.index,
    required this.count,
    required this.controller,
    required this.pluginId,
    required this.imageResolver,
  });

  final String key;
  final PluginUiNode node;
  final Object? item;
  final int index;
  final int count;
  final PluginUiController controller;
  final String pluginId;
  final PluginImageResolver? imageResolver;

  Widget build() {
    return PluginUiRenderer(
      pluginId: pluginId,
      controller: _ItemControllerView(
        base: controller,
        item: item,
        index: index,
        count: count,
      ),
      node: node,
      imageResolver: imageResolver,
    );
  }
}

class _AnimatedRowEntry {
  _AnimatedRowEntry({
    required this.key,
    required this.row,
    required this.controller,
  });

  final String key;
  _PluginAnimatedListRow row;
  final AnimationController controller;
  bool removing = false;
}

/// 列表增删过渡：新行淡入 + 高度展开，删除行淡出 + 高度收起后才真正移除。
///
/// 本地列表的行数通常不大（插件页最多几十条），这里只做隐式动画，不引入
/// `AnimatedList` 的双列表账本，避免与宿主重建节奏打架。
class _PluginAnimatedListBody extends StatefulWidget {
  const _PluginAnimatedListBody({required this.rows, required this.emptyText});

  final List<_PluginAnimatedListRow> rows;
  final String emptyText;

  @override
  State<_PluginAnimatedListBody> createState() =>
      _PluginAnimatedListBodyState();
}

class _PluginAnimatedListBodyState extends State<_PluginAnimatedListBody>
    with TickerProviderStateMixin {
  static const Duration _duration = Duration(milliseconds: 180);

  final List<_AnimatedRowEntry> _entries = <_AnimatedRowEntry>[];

  @override
  void initState() {
    super.initState();
    _sync(initial: true);
  }

  @override
  void didUpdateWidget(covariant _PluginAnimatedListBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    for (final entry in _entries) {
      entry.controller.dispose();
    }
    _entries.clear();
    super.dispose();
  }

  void _sync({bool initial = false}) {
    final incoming = <String, _PluginAnimatedListRow>{
      for (final row in widget.rows) row.key: row,
    };
    final existing = <String, _AnimatedRowEntry>{
      for (final entry in _entries) entry.key: entry,
    };
    final next = <_AnimatedRowEntry>[];
    final added = <_AnimatedRowEntry>[];
    for (final row in widget.rows) {
      final entry = existing[row.key];
      if (entry != null) {
        entry.row = row;
        entry.removing = false;
        next.add(entry);
        if (entry.controller.status == AnimationStatus.reverse ||
            entry.controller.status == AnimationStatus.dismissed) {
          entry.controller.forward();
        }
        continue;
      }
      final controller = AnimationController(vsync: this, duration: _duration);
      final created = _AnimatedRowEntry(
        key: row.key,
        row: row,
        controller: controller,
      );
      next.add(created);
      added.add(created);
    }
    final removed = <_AnimatedRowEntry>[];
    for (final entry in _entries) {
      if (incoming.containsKey(entry.key)) {
        continue;
      }
      entry.removing = true;
      next.add(entry);
      removed.add(entry);
    }
    _entries
      ..clear()
      ..addAll(next);
    if (!initial) {
      setState(() {});
    }
    for (final entry in added) {
      entry.controller.forward();
    }
    for (final entry in removed) {
      entry.controller.reverse().whenComplete(() {
        if (!mounted) {
          return;
        }
        if (_entries.remove(entry)) {
          entry.controller.dispose();
          setState(() {});
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_entries.isEmpty) {
      return Text(
        widget.emptyText,
        style: TextStyle(
          fontSize: AppTextSizes.body,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final entry in _entries)
          SizeTransition(
            sizeFactor: CurvedAnimation(
              parent: entry.controller,
              curve: Curves.easeOutCubic,
            ),
            alignment: Alignment.topCenter,
            child: FadeTransition(
              opacity: entry.controller,
              child: KeyedSubtree(
                key: ValueKey<String>(
                  'plugin:${entry.row.pluginId}:list:${entry.key}',
                ),
                child: entry.row.build(),
              ),
            ),
          ),
      ],
    );
  }
}
