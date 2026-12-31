/// 插件声明校验的结果模型与通用工具。
///
/// 这一层只做「把 JSON 读成模型 + 收集问题」，不抛异常、不做 IO；
/// 宿主根据 [PluginDeserializeResult.hasErrors] 决定禁用还是渲染错误占位。
library;

enum PluginIssueSeverity { warning, error }

/// 一条校验问题；[path] 用 `manifest.uses[0]` / `root.children[1]` 这样的路径定位。
final class PluginIssue {
  const PluginIssue(
    this.path,
    this.message, {
    this.severity = PluginIssueSeverity.error,
  });

  final String path;
  final String message;
  final PluginIssueSeverity severity;

  bool get isError => severity == PluginIssueSeverity.error;

  @override
  String toString() => '${isError ? 'error' : 'warning'} $path: $message';
}

/// 解析结果：`value` 为 null 表示结构不可用；`issues` 里可能同时有警告。
final class PluginDeserializeResult<T> {
  const PluginDeserializeResult({
    this.value,
    this.issues = const <PluginIssue>[],
  });

  final T? value;
  final List<PluginIssue> issues;

  bool get hasErrors => issues.any((issue) => issue.isError);

  bool get hasWarnings => issues.any((issue) => !issue.isError);

  /// 结构可用且没有错误；有警告仍算 ok。
  bool get ok => value != null && !hasErrors;

  List<PluginIssue> get errors =>
      issues.where((issue) => issue.isError).toList(growable: false);

  List<PluginIssue> get warnings =>
      issues.where((issue) => !issue.isError).toList(growable: false);
}

/// 把 JSON 解码得到的值收窄成字符串键的 map；不是 map 时返回 null。
Map<String, Object?>? asJsonMap(Object? value) {
  if (value is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      return null;
    }
    result[key] = entry.value;
  }
  return result;
}

List<Object?>? asJsonList(Object? value) {
  if (value is! List) {
    return null;
  }
  return value.cast<Object?>();
}

bool isValidPluginId(String value) {
  final id = value.trim();
  if (id.length < 3 || id.length > 64) {
    return false;
  }
  return RegExp(r'^[a-z][a-z0-9]*(\.[a-z][a-z0-9_-]*)+$').hasMatch(id);
}

/// `com.dobuilder.*` 保留给官方内置/官方市场插件。
///
/// 本地文件夹安装默认拒绝占用这个命名空间；市场安装可以显式放行，避免普通
/// 插件包冒用内置 id 顶掉内置页面。
bool isReservedPluginId(String value) =>
    value.trim().startsWith('com.dobuilder.');

/// 宿主内置插件 id：小写字母开头，小写字母/数字/下划线，最长 64。
///
/// 与市场插件 id（反向域名）不同：内置 id 是主终端 `PluginCatalog` 的稳定键，
/// 只在本机目录里使用。
bool isValidBuiltinId(String value) {
  final id = value.trim();
  if (id.isEmpty || id.length > 64) {
    return false;
  }
  return RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(id);
}

bool isValidActionId(String value) {
  final id = value.trim();
  if (id.isEmpty || id.length > 64) {
    return false;
  }
  return RegExp(r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$').hasMatch(id);
}

/// 包内脚本动作 id：与 [isValidActionId] 同一字符集，但允许单段（`save`）。
///
/// 脚本动作和宿主动作（`uses`）分开调度，不会与宿主命名空间冲突；
/// 仍禁止 `ui.` 前缀，避免和页面宿主内建动作混淆。
bool isValidScriptActionId(String value) {
  final id = value.trim();
  if (id.isEmpty || id.length > 64) {
    return false;
  }
  if (id == 'ui' || id.startsWith('ui.')) {
    return false;
  }
  return RegExp(r'^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$').hasMatch(id);
}

bool isValidPlatformId(String value) {
  return RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(value);
}

/// 包内相对路径：不允许绝对路径、盘符、`.`/`..` 段；可限定扩展名。
bool isValidRelativePath(String path, {String? extension}) {
  final value = path.trim();
  if (value.isEmpty || value.length > 160) {
    return false;
  }
  if (value.startsWith('/') || value.startsWith('\\')) {
    return false;
  }
  if (RegExp(r'^[A-Za-z]:').hasMatch(value)) {
    return false;
  }
  final segments = value.split(RegExp(r'[\\/]'));
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      return false;
    }
  }
  if (extension != null && !value.toLowerCase().endsWith(extension)) {
    return false;
  }
  return true;
}

/// 绑定路径的根：只允许这些数据域（`item` 只在列表/重复项模板里出现，
/// `event` 只在动作调用的事件上下文中出现）。
const Set<String> kBindingRoots = <String>{
  'state',
  'form',
  'local',
  'ui',
  'env',
  'item',
  'event',
};

/// 绑定路径：`state.foo`、`form.mottos.0`；至少两段，段只能是标识符或下标。
bool isValidBindingPath(String path, {Set<String> roots = kBindingRoots}) {
  final value = path.trim();
  if (value.isEmpty) {
    return false;
  }
  final segments = value.split('.');
  if (segments.length < 2) {
    return false;
  }
  if (!roots.contains(segments.first)) {
    return false;
  }
  for (final segment in segments.skip(1)) {
    if (segment.isEmpty) {
      return false;
    }
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(segment) &&
        !RegExp(r'^\d+$').hasMatch(segment)) {
      return false;
    }
  }
  return true;
}

/// 宿主内置的格式化器；插件只能引用这些名字。
const Set<String> kBindingFormats = <String>{
  'text',
  'firstNonEmpty',
  'joinLines',
  'bytes',
  'percent',
  'datetime',
  'countdown',
  'duration',
  'number',
  'currency',
  'relativeTime',
  'date',
  'truncate',
};

String childPath(String base, String key) => '$base.$key';

String indexPath(String base, int index) => '$base[$index]';

/// 读取字符串字段；`required` 为 true 且缺失时报错。
String? readString(
  Map<String, Object?> map,
  String key, {
  required String path,
  required List<PluginIssue> issues,
  bool required = false,
  int? maxRunes,
  int? minRunes,
}) {
  final raw = map[key];
  if (raw == null) {
    if (required) {
      issues.add(PluginIssue(childPath(path, key), '缺少必填字段「$key」'));
    }
    return null;
  }
  if (raw is! String) {
    issues.add(PluginIssue(childPath(path, key), '「$key」必须是字符串'));
    return null;
  }
  final value = raw.trim();
  if (required && value.isEmpty) {
    issues.add(PluginIssue(childPath(path, key), '「$key」不能为空'));
    return null;
  }
  final length = value.runes.length;
  if (maxRunes != null && length > maxRunes) {
    issues.add(
      PluginIssue(childPath(path, key), '「$key」最多 $maxRunes 个字符，当前 $length'),
    );
  }
  if (minRunes != null && length < minRunes) {
    issues.add(
      PluginIssue(childPath(path, key), '「$key」至少 $minRunes 个字符，当前 $length'),
    );
  }
  return value;
}

int? readInt(
  Map<String, Object?> map,
  String key, {
  required String path,
  required List<PluginIssue> issues,
  bool required = false,
}) {
  final raw = map[key];
  if (raw == null) {
    if (required) {
      issues.add(PluginIssue(childPath(path, key), '缺少必填字段「$key」'));
    }
    return null;
  }
  if (raw is num && raw.isFinite && raw == raw.roundToDouble()) {
    return raw.toInt();
  }
  issues.add(PluginIssue(childPath(path, key), '「$key」必须是整数'));
  return null;
}

double? readNumber(
  Map<String, Object?> map,
  String key, {
  required String path,
  required List<PluginIssue> issues,
}) {
  final raw = map[key];
  if (raw == null) {
    return null;
  }
  if (raw is num && raw.isFinite) {
    return raw.toDouble();
  }
  issues.add(PluginIssue(childPath(path, key), '「$key」必须是数字'));
  return null;
}

bool? readBool(
  Map<String, Object?> map,
  String key, {
  required String path,
  required List<PluginIssue> issues,
}) {
  final raw = map[key];
  if (raw == null) {
    return null;
  }
  if (raw is bool) {
    return raw;
  }
  issues.add(PluginIssue(childPath(path, key), '「$key」必须是布尔值'));
  return null;
}

/// 把一组错误压成一句可读文案（宿主禁用卡片时用）。
String summarizeIssues(List<PluginIssue> issues, {int limit = 3}) {
  final errors = issues.where((issue) => issue.isError).toList(growable: false);
  if (errors.isEmpty) {
    return '';
  }
  final shown = errors.take(limit).map((issue) => issue.message).join('；');
  final rest = errors.length - limit;
  return rest > 0 ? '$shown（另有 $rest 条）' : shown;
}
