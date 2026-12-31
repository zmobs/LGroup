/// 参数 Schema 的 UI 元数据与值处理（Schema 驱动表单的唯一模型层）。
///
/// 参数真源仍是 [AppInvokeSpec.parameters]；界面不写死应用字段，而是读取
/// `x-lgroup` 命名空间扩展来分组、排序、选择控件与标记风险：
///
/// ```json
/// "x-lgroup": {
///   "group": "权限",
///   "widget": "select",
///   "advanced": true,
///   "order": 1,
///   "risk": "high",
///   "requiresConfirm": true,
///   "riskyValues": ["bypass_permissions"],
///   "optionLabels": {"dont_ask": "不询问"},
///   "hidden": true
/// }
/// ```
///
/// 执行端/服务端校验忽略未知键；客户端据此渲染表单、生成 chips、算默认值差异，
/// 并在保存/派发前给出风险确认清单。
library;

enum AppParamRisk { low, medium, high }

extension AppParamRiskWire on AppParamRisk {
  String get wire => name;

  static AppParamRisk parse(Object? raw) => switch ('${raw ?? ''}'.trim()) {
    'high' => AppParamRisk.high,
    'medium' => AppParamRisk.medium,
    _ => AppParamRisk.low,
  };
}

/// 单个参数的 `x-lgroup` 元数据。
class AppParamMeta {
  const AppParamMeta({
    this.group = '参数',
    this.widget = '',
    this.advanced = false,
    this.risk = AppParamRisk.low,
    this.requiresConfirm = false,
    this.riskyValues = const <String>[],
    this.optionLabels = const <String, String>{},
    this.order = 0,
    this.hidden = false,
  });

  final String group;
  final String widget;
  final bool advanced;
  final AppParamRisk risk;
  final bool requiresConfirm;
  final List<String> riskyValues;
  final Map<String, String> optionLabels;
  final int order;
  final bool hidden;

  static AppParamMeta fromSchema(Map<String, dynamic> schema) {
    final raw = schema['x-lgroup'];
    if (raw is! Map) {
      return const AppParamMeta();
    }
    final group = raw['group'];
    final widget = raw['widget'];
    final order = raw['order'];
    final labels = raw['optionLabels'];
    final risky = raw['riskyValues'];
    return AppParamMeta(
      group: group is String && group.trim().isNotEmpty ? group.trim() : '参数',
      widget: widget is String ? widget.trim() : '',
      advanced: raw['advanced'] == true,
      risk: AppParamRiskWire.parse(raw['risk']),
      requiresConfirm: raw['requiresConfirm'] == true,
      riskyValues: risky is List
          ? <String>[
              for (final item in risky)
                if (item is String) item,
            ]
          : const <String>[],
      optionLabels: labels is Map
          ? <String, String>{
              for (final entry in labels.entries)
                '${entry.key}': '${entry.value}',
            }
          : const <String, String>{},
      order: order is num ? order.toInt() : 0,
      hidden: raw['hidden'] == true,
    );
  }
}

/// 表单/面板里的一个可编辑参数（从 schema 解析）。
class AppParamField {
  const AppParamField({
    required this.name,
    required this.schema,
    required this.meta,
    required this.required,
    this.order = 0,
    this.index = 0,
  });

  final String name;
  final Map<String, dynamic> schema;
  final AppParamMeta meta;
  final bool required;

  /// `x-lgroup.order`；同组内排序用。
  final int order;

  /// schema 里的声明顺序，order 相同时的稳定回退。
  final int index;

  String get title {
    final raw = schema['title'];
    if (raw is String && raw.trim().isNotEmpty) {
      return raw.trim();
    }
    return name;
  }

  String get description {
    final raw = schema['description'];
    return raw is String ? raw.trim() : '';
  }

  String get type => '${schema['type'] ?? ''}';

  bool get hasDefault => schema.containsKey('default');

  Object? get defaultValue => schema['default'];

  bool get isBoolean => type == 'boolean';

  bool get isArray => type == 'array';

  bool get isInteger => type == 'integer';

  List<String> get enumValues {
    final raw = schema['enum'];
    if (raw is List) {
      return raw.whereType<String>().toList(growable: false);
    }
    final items = schema['items'];
    if (items is Map && items['enum'] is List) {
      return (items['enum'] as List).whereType<String>().toList(
        growable: false,
      );
    }
    return const <String>[];
  }

  /// 控件类型：显式 `widget` 优先，否则按 schema 推断。
  String get widget {
    if (meta.widget.isNotEmpty) {
      return meta.widget;
    }
    if (isBoolean) {
      return 'switch';
    }
    if (isInteger) {
      return 'number';
    }
    if (isArray) {
      return 'multiSelect';
    }
    if (enumValues.isNotEmpty) {
      return 'select';
    }
    return 'text';
  }

  String labelFor(String value) {
    final label = meta.optionLabels[value];
    return label == null || label.isEmpty ? value : label;
  }
}

/// 一个可渲染的参数 Schema：按分组/顺序排好，自动排除 `instruction`。
class AppParamSchema {
  const AppParamSchema._(this.fields, this.parameters);

  final List<AppParamField> fields;
  final Map<String, dynamic> parameters;

  static const empty = AppParamSchema._(<AppParamField>[], <String, dynamic>{});

  factory AppParamSchema.fromParameters(
    Map<String, dynamic> parameters, {
    bool includeInstruction = false,
  }) {
    final rawProperties = parameters['properties'];
    if (rawProperties is! Map) {
      return AppParamSchema._(const <AppParamField>[], parameters);
    }
    final requiredRaw = parameters['required'];
    final required = requiredRaw is List
        ? requiredRaw.whereType<String>().toSet()
        : const <String>{};
    final fields = <AppParamField>[];
    var schemaIndex = 0;
    for (final entry in rawProperties.entries) {
      final name = '${entry.key}';
      if (!includeInstruction && name == 'instruction') {
        continue;
      }
      final rawSchema = entry.value;
      if (rawSchema is! Map) {
        continue;
      }
      final schema = <String, dynamic>{
        for (final item in rawSchema.entries) '${item.key}': item.value,
      };
      final meta = AppParamMeta.fromSchema(schema);
      if (meta.hidden) {
        continue;
      }
      fields.add(
        AppParamField(
          name: name,
          schema: schema,
          meta: meta,
          required: required.contains(name),
          order: meta.order,
          index: schemaIndex++,
        ),
      );
    }
    return AppParamSchema._(
      List<AppParamField>.unmodifiable(fields),
      parameters,
    );
  }

  bool get isEmpty => fields.isEmpty;

  List<AppParamField> get basicFields {
    final result = fields
        .where((field) => !field.meta.advanced)
        .toList(growable: true);
    result.sort(_compareFieldOrder);
    return List<AppParamField>.unmodifiable(result);
  }

  List<AppParamField> get advancedFields {
    final result = fields
        .where((field) => field.meta.advanced)
        .toList(growable: true);
    result.sort(_compareFieldOrder);
    return List<AppParamField>.unmodifiable(result);
  }

  /// 分组顺序：非高级分组在前，其次按组内最小 order、声明顺序；
  /// 组内字段按 `x-lgroup.order` 再按声明顺序排序。
  List<AppParamGroup> get groups {
    final insertion = <String>[];
    final grouped = <String, List<AppParamField>>{};
    for (final field in fields) {
      final group = field.meta.group;
      if (!grouped.containsKey(group)) {
        insertion.add(group);
        grouped[group] = <AppParamField>[];
      }
      grouped[group]!.add(field);
    }
    int minOrder(List<AppParamField> items) {
      var value = 1 << 30;
      for (final item in items) {
        if (item.order < value) {
          value = item.order;
        }
      }
      return value;
    }

    bool allAdvanced(List<AppParamField> items) =>
        items.every((item) => item.meta.advanced);

    final originalIndex = <String, int>{
      for (var i = 0; i < insertion.length; i++) insertion[i]: i,
    };
    final ordered = List<String>.from(insertion);
    ordered.sort((a, b) {
      final aFields = grouped[a]!;
      final bFields = grouped[b]!;
      final byBasic = (allAdvanced(aFields) ? 1 : 0).compareTo(
        allAdvanced(bFields) ? 1 : 0,
      );
      if (byBasic != 0) {
        return byBasic;
      }
      final byOrder = minOrder(aFields).compareTo(minOrder(bFields));
      if (byOrder != 0) {
        return byOrder;
      }
      return originalIndex[a]!.compareTo(originalIndex[b]!);
    });
    return <AppParamGroup>[
      for (final group in ordered)
        AppParamGroup(
          name: group,
          fields: List<AppParamField>.unmodifiable(
            List<AppParamField>.from(grouped[group]!)..sort(_compareFieldOrder),
          ),
        ),
    ];
  }

  static int _compareFieldOrder(AppParamField a, AppParamField b) {
    final byOrder = a.order.compareTo(b.order);
    if (byOrder != 0) {
      return byOrder;
    }
    return a.index.compareTo(b.index);
  }

  AppParamField? fieldFor(String name) {
    for (final field in fields) {
      if (field.name == name) {
        return field;
      }
    }
    return null;
  }

  /// 用 schema 默认值补全（不修改传入的 map）。
  Map<String, dynamic> withDefaults(Map<String, dynamic> raw) {
    final result = <String, dynamic>{
      for (final entry in raw.entries)
        if (entry.key != 'instruction') entry.key: entry.value,
    };
    for (final field in fields) {
      if (!result.containsKey(field.name) && field.hasDefault) {
        final value = field.defaultValue;
        result[field.name] = value is List ? List<dynamic>.from(value) : value;
      }
    }
    return result;
  }

  /// 只保留与默认值/空值不同的参数，作为任务级 `invokeArgs` 落库。
  Map<String, dynamic> diffFromDefaults(Map<String, dynamic> effective) {
    final result = <String, dynamic>{};
    for (final field in fields) {
      if (!effective.containsKey(field.name)) {
        continue;
      }
      final value = effective[field.name];
      if (value == null) {
        continue;
      }
      if (value is String && value.trim().isEmpty) {
        continue;
      }
      if (field.hasDefault && _valuesEqual(value, field.defaultValue)) {
        continue;
      }
      if (field.isArray &&
          value is List &&
          value.isEmpty &&
          !field.hasDefault) {
        continue;
      }
      if (field.isBoolean && value == false && !field.hasDefault) {
        continue;
      }
      result[field.name] = value is List ? List<dynamic>.from(value) : value;
    }
    return result;
  }

  /// 与默认值不同的参数（用于指挥台 chips），含默认值展示。
  List<AppParamDisplay> nonDefaultValues(Map<String, dynamic> stored) {
    final effective = withDefaults(stored);
    final items = <AppParamDisplay>[];
    for (final field in fields) {
      if (!stored.containsKey(field.name)) {
        continue;
      }
      final value = effective[field.name];
      if (value == null) {
        continue;
      }
      if (field.hasDefault && _valuesEqual(value, field.defaultValue)) {
        continue;
      }
      items.add(
        AppParamDisplay(
          field: field,
          value: value,
          text: formatValue(field, value),
        ),
      );
    }
    return items;
  }

  /// 风险确认清单：保存或派发前必须逐项确认。
  List<AppParamRiskNotice> riskNotices(Map<String, dynamic> effective) {
    final notices = <AppParamRiskNotice>[];
    for (final field in fields) {
      final value = effective[field.name];
      if (value == null) {
        continue;
      }
      final textValue = value is String ? value : '';
      final riskyValue = field.meta.riskyValues.contains(textValue);
      final changedFromDefault =
          !field.hasDefault || !_valuesEqual(value, field.defaultValue);
      final risky =
          riskyValue || (field.meta.requiresConfirm && changedFromDefault);
      if (!risky) {
        continue;
      }
      notices.add(
        AppParamRiskNotice(
          field: field,
          value: value,
          text: formatValue(field, value),
          risk: field.meta.risk == AppParamRisk.low && riskyValue
              ? AppParamRisk.high
              : field.meta.risk,
          description: field.description,
        ),
      );
    }
    return notices;
  }

  /// 校验参数值，返回错误文案；null 表示通过。镜像执行端的校验规则。
  String? validate(Map<String, dynamic> values) {
    final allowed = <String>{
      for (final field in fields) field.name,
      if (parameters['properties'] is Map &&
          (parameters['properties'] as Map).containsKey('instruction'))
        'instruction',
    };
    for (final key in values.keys) {
      if (!allowed.contains(key)) {
        return '不支持的参数：$key';
      }
    }
    for (final field in fields) {
      final hasValue =
          values.containsKey(field.name) &&
          values[field.name] != null &&
          !(values[field.name] is String &&
              (values[field.name] as String).isEmpty);
      if (field.required && !hasValue && !field.hasDefault) {
        return '缺少必填参数：${field.title}';
      }
    }
    for (final entry in values.entries) {
      final field = fieldFor(entry.key);
      if (field == null) {
        continue;
      }
      final error = _validateValue(field, entry.value);
      if (error != null) {
        return error;
      }
    }
    return null;
  }

  String? _validateValue(AppParamField field, Object? value) {
    final key = field.name;
    final schema = field.schema;
    switch (field.type) {
      case 'string':
        if (value is! String) {
          return '$key 必须是字符串';
        }
        final maxLength = _intOf(schema['maxLength']) ?? 512;
        if (value.length > maxLength) {
          return '$key 最多 $maxLength 字';
        }
        final minLength = _intOf(schema['minLength']);
        if (minLength != null && value.length < minLength) {
          return '$key 至少 $minLength 字';
        }
        final pattern = schema['pattern'];
        if (pattern is String &&
            pattern.isNotEmpty &&
            !RegExp(pattern).hasMatch(value)) {
          return '$key 格式不正确';
        }
        final allowed = field.enumValues;
        if (allowed.isNotEmpty && !allowed.contains(value)) {
          return '$key 只能取：${allowed.join('、')}';
        }
        return null;
      case 'integer':
        if (value is! num ||
            (value is double && value != value.truncateToDouble())) {
          return '$key 必须是整数';
        }
        final min = _intOf(schema['minimum']);
        final max = _intOf(schema['maximum']);
        if (min != null && value.toInt() < min) {
          return '$key 不能小于 $min';
        }
        if (max != null && value.toInt() > max) {
          return '$key 不能大于 $max';
        }
        return null;
      case 'boolean':
        if (value is! bool) {
          return '$key 必须是布尔值';
        }
        return null;
      case 'array':
        if (value is! List) {
          return '$key 必须是数组';
        }
        final maxItems = _intOf(schema['maxItems']);
        if (maxItems != null && value.length > maxItems) {
          return '$key 最多 $maxItems 项';
        }
        final allowed = field.enumValues;
        for (final item in value) {
          if (item is! String) {
            return '$key 的每一项必须是字符串';
          }
          if (allowed.isNotEmpty && !allowed.contains(item)) {
            return '$key 包含不支持的值：$item';
          }
          if (item.length > 512) {
            return '$key 的项过长';
          }
        }
        return null;
      default:
        return '暂不支持的参数类型：${field.type}';
    }
  }

  String formatValue(AppParamField field, Object? value) {
    if (value == null) {
      return '';
    }
    if (value is bool) {
      return value ? '开' : '关';
    }
    if (value is List) {
      return value.map((item) => field.labelFor('$item')).join('、');
    }
    if (value is String) {
      return field.labelFor(value);
    }
    return '$value';
  }
}

class AppParamGroup {
  const AppParamGroup({required this.name, required this.fields});

  final String name;
  final List<AppParamField> fields;
}

class AppParamDisplay {
  const AppParamDisplay({
    required this.field,
    required this.value,
    required this.text,
  });

  final AppParamField field;
  final Object value;
  final String text;
}

class AppParamRiskNotice {
  const AppParamRiskNotice({
    required this.field,
    required this.value,
    required this.text,
    required this.risk,
    required this.description,
  });

  final AppParamField field;
  final Object value;
  final String text;
  final AppParamRisk risk;
  final String description;

  String get title => '${field.title}：$text';
}

bool _valuesEqual(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

int? _intOf(Object? value) => value is num ? value.toInt() : null;
