import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/design_tokens.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'plugin_ui_controller.dart';

/// `keyGrid` 的一个键位。坐标使用相对单位：`x/y/w/h`。
final class PluginKeyCell {
  const PluginKeyCell({
    required this.id,
    required this.label,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.kind,
  });

  final String id;
  final String label;
  final double x;
  final double y;
  final double w;
  final double h;

  /// `white` / `black`；其它值按白色键处理。
  final String kind;

  bool get isBlack => kind == 'black';
}

/// `keyGrid` 的解析结果。
final class PluginKeyGridModel {
  const PluginKeyGridModel({
    required this.cells,
    required this.columns,
    required this.rows,
    required this.emptyText,
    this.activeSession,
    this.activeBind,
    this.activeField = 'default',
    this.onPress,
  });

  final List<PluginKeyCell> cells;
  final double columns;
  final double rows;
  final String emptyText;
  final String? activeSession;
  final String? activeBind;
  final String activeField;
  final PluginUiActionRef? onPress;

  static PluginKeyGridModel? fromNode(
    PluginUiNode node,
    PluginUiController controller,
  ) {
    final props = node.props;
    final rawKeys = props['keys'];
    final resolved = rawKeys is Map
        ? controller.resolveBoundValue(rawKeys)
        : rawKeys;
    if (resolved is! List) {
      return null;
    }
    final cells = <PluginKeyCell>[];
    for (final item in resolved) {
      final map = _asMap(item);
      if (map == null) {
        continue;
      }
      final id = _text(map['id']);
      if (id.isEmpty) {
        continue;
      }
      final x = _num(map['x']) ?? 0;
      final y = _num(map['y']) ?? 0;
      final w = _num(map['w']) ?? 1;
      final h = _num(map['h']) ?? 1;
      if (w <= 0 || h <= 0) {
        continue;
      }
      cells.add(
        PluginKeyCell(
          id: id,
          label: _text(map['label']).isEmpty ? id : _text(map['label']),
          x: x,
          y: y,
          w: w,
          h: h,
          kind: _text(map['kind']),
        ),
      );
    }
    if (cells.isEmpty) {
      return PluginKeyGridModel(
        cells: const <PluginKeyCell>[],
        columns: 1,
        rows: 1,
        emptyText: _text(props['emptyText']).isEmpty
            ? '没有可显示的键位'
            : _text(props['emptyText']),
      );
    }
    final columns =
        _num(props['columns']) ?? _maxExtent(cells, horizontal: true);
    final rows = _num(props['rows']) ?? _maxExtent(cells, horizontal: false);
    final active = _asMap(props['active']);
    final session = active == null
        ? null
        : _resolveText(controller, active['session']);
    final bind = active == null
        ? null
        : _resolveText(controller, active['bind']);
    return PluginKeyGridModel(
      cells: cells,
      columns: columns <= 0 ? 1 : columns,
      rows: rows <= 0 ? 1 : rows,
      emptyText: _text(props['emptyText']).isEmpty
          ? '没有可显示的键位'
          : _text(props['emptyText']),
      activeSession: session,
      activeBind: bind,
      activeField: _text(active?['field']).isEmpty
          ? 'default'
          : _text(active?['field']),
      onPress: _actionRef(props['onPress']),
    );
  }

  static double _maxExtent(
    List<PluginKeyCell> cells, {
    required bool horizontal,
  }) {
    var max = 0.0;
    for (final cell in cells) {
      final end = horizontal ? cell.x + cell.w : cell.y + cell.h;
      if (end > max) {
        max = end;
      }
    }
    return max;
  }

  static String? _resolveText(PluginUiController controller, Object? raw) {
    final resolved = controller.resolveValue(raw);
    final text = resolved is String ? resolved.trim() : '';
    return text.isEmpty ? null : text;
  }

  static PluginUiActionRef? _actionRef(Object? raw) {
    final map = _asMap(raw);
    if (map == null) {
      return null;
    }
    final action = _text(map['action']);
    if (action.isEmpty) {
      return null;
    }
    return PluginUiActionRef(
      action: action,
      params: _asMap(map['params']) ?? const <String, Object?>{},
    );
  }
}

/// 通用键位网格：插件只提供布局与状态通道，渲染与高亮由宿主负责。
class PluginKeyGrid extends StatefulWidget {
  const PluginKeyGrid({
    super.key,
    required this.model,
    required this.pluginId,
    required this.controller,
  });

  final PluginKeyGridModel model;
  final String pluginId;
  final PluginUiController controller;

  @override
  State<PluginKeyGrid> createState() => _PluginKeyGridState();
}

class _PluginKeyGridState extends State<PluginKeyGrid> {
  PluginStateChannel? _channel;
  ValueListenable<Object?>? _channelValue;
  final Set<String> _pressed = <String>{};

  @override
  void initState() {
    super.initState();
    _bindChannel();
  }

  @override
  void didUpdateWidget(covariant PluginKeyGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bindChannel();
  }

  @override
  void dispose() {
    _detachChannel();
    super.dispose();
  }

  void _bindChannel() {
    final dispatcher = widget.controller.dispatcher;
    final session = widget.model.activeSession;
    if (dispatcher is! PluginStateChannelProvider || session == null) {
      _detachChannel();
      return;
    }
    final channel = (dispatcher as PluginStateChannelProvider).channelFor(
      pluginId: widget.pluginId,
      sessionId: session,
      field: widget.model.activeField,
    );
    if (identical(channel, _channel)) {
      return;
    }
    _detachChannel();
    _channel = channel;
    final value = channel?.value;
    if (value == null) {
      return;
    }
    _channelValue = value;
    value.addListener(_handleChannelValue);
    _pressed
      ..clear()
      ..addAll(_activeIds(value.value));
  }

  void _detachChannel() {
    final value = _channelValue;
    if (value != null) {
      value.removeListener(_handleChannelValue);
    }
    _channel = null;
    _channelValue = null;
  }

  void _handleChannelValue() {
    final value = _channelValue?.value;
    final next = _activeIds(value);
    if (_sameSet(next, _pressed)) {
      return;
    }
    setState(() {
      _pressed
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _handlePress(PluginKeyCell cell) async {
    final ref = widget.model.onPress;
    if (ref == null) {
      return;
    }
    final resolved = widget.controller.resolveValue(ref.params);
    final params = resolved is Map<String, Object?>
        ? <String, Object?>{...resolved, 'key': cell.id}
        : <String, Object?>{'key': cell.id};
    await widget.controller.dispatchResolved(ref.action, params);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.model.cells.isEmpty) {
      final scheme = Theme.of(context).colorScheme;
      return Text(
        widget.model.emptyText,
        style: TextStyle(color: scheme.onSurfaceVariant),
      );
    }
    final bind = widget.model.activeBind;
    if (_channel == null && bind != null) {
      return AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) => _buildGrid(
          context,
          _activeIds(widget.controller.resolvePath(bind)),
        ),
      );
    }
    final value = _channelValue;
    if (value == null) {
      return _buildGrid(context, _pressed);
    }
    return ValueListenableBuilder<Object?>(
      valueListenable: value,
      builder: (context, raw, _) =>
          _buildGrid(context, _channel == null ? _pressed : _activeIds(raw)),
    );
  }

  Widget _buildGrid(BuildContext context, Set<String> active) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : widget.model.rows * 56;
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : widget.model.columns * 42;
        final unitX = width / widget.model.columns;
        final unitY = height / widget.model.rows;
        return SizedBox(
          width: width,
          height: height,
          child: Stack(
            children: <Widget>[
              for (final cell in widget.model.cells)
                Positioned(
                  left: cell.x * unitX,
                  top: cell.y * unitY,
                  width: cell.w * unitX,
                  height: cell.h * unitY,
                  child: _buildCell(context, scheme, cell, active),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCell(
    BuildContext context,
    ColorScheme scheme,
    PluginKeyCell cell,
    Set<String> active,
  ) {
    final pressed = active.contains(cell.id);
    final background = pressed
        ? scheme.primary
        : cell.isBlack
        ? scheme.onSurface
        : scheme.surfaceContainerHigh;
    final foreground = pressed
        ? scheme.onPrimary
        : cell.isBlack
        ? scheme.surface
        : scheme.onSurface;
    return Semantics(
      button: true,
      label: cell.label,
      value: pressed ? '按下' : '未按下',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _handlePress(cell),
        child: AnimatedContainer(
          key: ValueKey<String>(
            'plugin:keyGrid:${cell.id}:${pressed ? 'pressed' : 'idle'}',
          ),
          duration: const Duration(milliseconds: 45),
          margin: const EdgeInsets.all(1),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: pressed ? scheme.primary : scheme.outlineVariant,
            ),
            boxShadow: pressed
                ? <BoxShadow>[
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.28),
                      blurRadius: 8,
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.bottomCenter,
          child: Text(
            cell.label,
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}

Set<String> _activeIds(Object? raw) {
  if (raw is Map) {
    return <String>{
      for (final entry in raw.entries)
        if (entry.value == true && entry.key is String) entry.key as String,
    };
  }
  if (raw is Iterable) {
    return <String>{
      for (final item in raw)
        if (item is String) item,
    };
  }
  return const <String>{};
}

bool _sameSet(Set<String> a, Set<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (final item in a) {
    if (!b.contains(item)) {
      return false;
    }
  }
  return true;
}

Map<String, Object?>? _asMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  return <String, Object?>{
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: entry.value,
  };
}

String _text(Object? value) => value is String ? value.trim() : '';

double? _num(Object? value) => value is num ? value.toDouble() : null;
