/// 插件声明的应用清理规则（纯 Dart）。
///
/// 具体清理哪些目录由插件包内的规则文件声明，宿主只提供通用的扫描、
/// 删除、结束进程与执行重装命令能力。这里负责解析与静态校验，不做文件 IO；
/// 路径展开与安全校验由宿主在运行时完成。
library;

import 'validation.dart';

const int kPluginCleanupSchemaVersion = 1;

/// 规则路径模板里允许使用的宿主变量。
///
/// 宿主负责把变量替换为当前用户/平台的实际路径；不允许读取任意环境变量。
const Set<String> kPluginCleanupVariables = <String>{
  'HOME',
  'USERPROFILE',
  'APPDATA',
  'LOCALAPPDATA',
  'TEMP',
  'DESKTOP',
  'START_MENU',
  'NPM_ROOT',
  'NPM_BIN',
  'LOCAL_BIN',
};

enum PluginCleanupLevel {
  data('data'),
  program('program');

  const PluginCleanupLevel(this.wire);

  final String wire;

  static PluginCleanupLevel? tryParse(String value) {
    for (final item in values) {
      if (item.wire == value) {
        return item;
      }
    }
    return null;
  }
}

/// 一条清理目标；可以是文件或目录，模板以 `$变量` 开头。
final class PluginCleanupTarget {
  const PluginCleanupTarget({
    required this.path,
    required this.label,
    required this.group,
    this.level = PluginCleanupLevel.data,
    this.note = '',
    this.childrenPrefix,
  });

  final String path;
  final String label;
  final String group;
  final PluginCleanupLevel level;
  final String note;

  /// 非空时表示不删除 [path] 本身，只清理它下面名称以该前缀开头的目录。
  final String? childrenPrefix;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'label': label,
    'group': group,
    'level': level.wire,
    if (note.isNotEmpty) 'note': note,
    if (childrenPrefix != null) 'childrenPrefix': childrenPrefix,
  };
}

/// 一个插件包声明的清理规则。
final class PluginCleanupSpec {
  const PluginCleanupSpec({
    required this.schemaVersion,
    this.appId = '',
    this.name = '',
    this.processNames = const <String>[],
    this.reinstallCommand = '',
    this.reinstallHint = '',
    this.docsUrl = '',
    this.targets = const <PluginCleanupTarget>[],
  });

  final int schemaVersion;

  /// 配置存储键与界面上使用的短 id；为空时宿主用插件 id。
  final String appId;
  final String name;
  final List<String> processNames;
  final String reinstallCommand;
  final String reinstallHint;
  final String docsUrl;
  final List<PluginCleanupTarget> targets;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    if (appId.isNotEmpty) 'appId': appId,
    if (name.isNotEmpty) 'name': name,
    if (processNames.isNotEmpty) 'processNames': processNames,
    if (reinstallCommand.isNotEmpty) 'reinstallCommand': reinstallCommand,
    if (reinstallHint.isNotEmpty) 'reinstallHint': reinstallHint,
    if (docsUrl.isNotEmpty) 'docsUrl': docsUrl,
    'targets': <Object?>[for (final target in targets) target.toJson()],
  };
}

final RegExp _cleanupVariablePattern = RegExp(r'^\$([A-Z][A-Z0-9_]*)$');
final RegExp _cleanupPrefixPattern = RegExp(r'^[A-Za-z0-9._-]+$');
final RegExp _forbiddenPathChars = RegExp(r'[\\:*?"<>|]');

bool _isCleanupVariable(String segment) {
  final match = _cleanupVariablePattern.firstMatch(segment);
  return match != null && kPluginCleanupVariables.contains(match.group(1));
}

/// 校验清理路径模板：必须从允许的 `$变量` 开始，用 `/` 分隔，不能含通配符、
/// `..`、盘符或反斜杠。变量可以单独占一段，字面量段不能含 `$`。
bool isValidCleanupPathTemplate(String value) {
  final raw = value.trim();
  if (raw.isEmpty || raw.length > 500 || raw.contains('\\')) {
    return false;
  }
  if (raw.startsWith('/')) {
    return false;
  }
  final segments = raw.split('/');
  if (segments.isEmpty || !_isCleanupVariable(segments.first)) {
    return false;
  }
  for (final segment in segments.skip(1)) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      return false;
    }
    if (segment.startsWith('\$')) {
      if (!_isCleanupVariable(segment)) {
        return false;
      }
      continue;
    }
    if (segment.contains('\$') || _forbiddenPathChars.hasMatch(segment)) {
      return false;
    }
  }
  return true;
}

bool _isValidPrefix(String value) {
  return value.isNotEmpty &&
      value.length <= 128 &&
      value != '.' &&
      value != '..' &&
      _cleanupPrefixPattern.hasMatch(value);
}

void _warnUnknownKeys(
  Map<String, Object?> map,
  Set<String> known,
  String path,
  List<PluginIssue> issues,
) {
  for (final key in map.keys) {
    if (known.contains(key)) {
      continue;
    }
    issues.add(
      PluginIssue(
        childPath(path, key),
        '未知字段「$key」，将被忽略',
        severity: PluginIssueSeverity.warning,
      ),
    );
  }
}

PluginDeserializeResult<PluginCleanupSpec> parsePluginCleanupSpec(
  Object? json,
) {
  const root = 'cleanup';
  final issues = <PluginIssue>[];
  final map = asJsonMap(json);
  if (map == null) {
    issues.add(const PluginIssue(root, 'cleanup 根节点必须是对象'));
    return PluginDeserializeResult<PluginCleanupSpec>(issues: issues);
  }

  final schemaVersion = readInt(
    map,
    'schemaVersion',
    path: root,
    issues: issues,
    required: true,
  );
  if (schemaVersion != null && schemaVersion != kPluginCleanupSchemaVersion) {
    issues.add(
      const PluginIssue(
        'cleanup.schemaVersion',
        '不支持的 cleanup schemaVersion，只接受 1',
      ),
    );
  }

  final appId = readString(
    map,
    'appId',
    path: root,
    issues: issues,
    maxRunes: 64,
  );
  if (appId != null && appId.isNotEmpty && !isValidBuiltinId(appId)) {
    issues.add(
      const PluginIssue('cleanup.appId', 'appId 必须是小写字母开头的标识符（如 opencode）'),
    );
  }
  final name = readString(
    map,
    'name',
    path: root,
    issues: issues,
    maxRunes: 40,
  );

  final processNames = <String>[];
  final rawProcessNames = map['processNames'];
  if (rawProcessNames != null) {
    final list = asJsonList(rawProcessNames);
    if (list == null) {
      issues.add(
        const PluginIssue('cleanup.processNames', 'processNames 必须是数组'),
      );
    } else if (list.length > 32) {
      issues.add(
        const PluginIssue('cleanup.processNames', 'processNames 最多 32 项'),
      );
    } else {
      for (var index = 0; index < list.length; index++) {
        final raw = list[index];
        if (raw is! String) {
          issues.add(
            PluginIssue(indexPath('cleanup.processNames', index), '进程名必须是字符串'),
          );
          continue;
        }
        final value = raw.trim();
        if (value.isEmpty ||
            value.length > 128 ||
            value.contains('/') ||
            value.contains('\\')) {
          issues.add(
            PluginIssue(
              indexPath('cleanup.processNames', index),
              '进程名不合法：$raw',
            ),
          );
          continue;
        }
        if (processNames.contains(value)) {
          issues.add(
            PluginIssue(
              indexPath('cleanup.processNames', index),
              '进程名「$value」重复声明',
              severity: PluginIssueSeverity.warning,
            ),
          );
          continue;
        }
        processNames.add(value);
      }
    }
  }

  final reinstallCommand = readString(
    map,
    'reinstallCommand',
    path: root,
    issues: issues,
    maxRunes: 4000,
  );
  final reinstallHint = readString(
    map,
    'reinstallHint',
    path: root,
    issues: issues,
    maxRunes: 500,
  );
  final docsUrl = readString(
    map,
    'docsUrl',
    path: root,
    issues: issues,
    maxRunes: 300,
  );

  final targets = <PluginCleanupTarget>[];
  final rawTargets = map['targets'];
  if (rawTargets != null) {
    final list = asJsonList(rawTargets);
    if (list == null) {
      issues.add(const PluginIssue('cleanup.targets', 'targets 必须是数组'));
    } else if (list.length > 100) {
      issues.add(const PluginIssue('cleanup.targets', 'targets 最多 100 项'));
    } else {
      for (var index = 0; index < list.length; index++) {
        final path = indexPath('cleanup.targets', index);
        final targetMap = asJsonMap(list[index]);
        if (targetMap == null) {
          issues.add(PluginIssue(path, '清理目标必须是对象'));
          continue;
        }
        final template = readString(
          targetMap,
          'path',
          path: path,
          issues: issues,
          required: true,
          maxRunes: 500,
        );
        if (template != null && !isValidCleanupPathTemplate(template)) {
          issues.add(
            PluginIssue(
              childPath(path, 'path'),
              '路径模板「$template」不合法：必须以允许的 \$变量开头，使用 / 分隔，'
              '不能包含 ..、通配符、盘符或反斜杠；可用变量：'
              '${(kPluginCleanupVariables.toList()..sort()).join(' / ')}',
            ),
          );
        }
        final label = readString(
          targetMap,
          'label',
          path: path,
          issues: issues,
          required: true,
          maxRunes: 40,
        );
        final group = readString(
          targetMap,
          'group',
          path: path,
          issues: issues,
          maxRunes: 40,
        );
        final rawLevel = readString(
          targetMap,
          'level',
          path: path,
          issues: issues,
          maxRunes: 20,
        );
        final level = rawLevel == null
            ? PluginCleanupLevel.data
            : PluginCleanupLevel.tryParse(rawLevel);
        if (rawLevel != null && level == null) {
          issues.add(
            PluginIssue(
              childPath(path, 'level'),
              '未知 level「$rawLevel」，只允许 data / program',
            ),
          );
        }
        final note = readString(
          targetMap,
          'note',
          path: path,
          issues: issues,
          maxRunes: 200,
        );
        final childrenPrefix = readString(
          targetMap,
          'childrenPrefix',
          path: path,
          issues: issues,
          maxRunes: 128,
        );
        if (childrenPrefix != null && !_isValidPrefix(childrenPrefix)) {
          issues.add(
            PluginIssue(
              childPath(path, 'childrenPrefix'),
              'childrenPrefix 只能包含字母、数字、点、下划线、短横线，且不能是 . 或 ..',
            ),
          );
        }
        _warnUnknownKeys(
          targetMap,
          const <String>{
            'path',
            'label',
            'group',
            'level',
            'note',
            'childrenPrefix',
          },
          path,
          issues,
        );
        if (template == null ||
            label == null ||
            !isValidCleanupPathTemplate(template)) {
          continue;
        }
        if (rawLevel != null && level == null) {
          continue;
        }
        if (childrenPrefix != null && !_isValidPrefix(childrenPrefix)) {
          continue;
        }
        targets.add(
          PluginCleanupTarget(
            path: template,
            label: label,
            group: (group == null || group.isEmpty) ? '其他' : group,
            level: level ?? PluginCleanupLevel.data,
            note: note ?? '',
            childrenPrefix: (childrenPrefix == null || childrenPrefix.isEmpty)
                ? null
                : childrenPrefix,
          ),
        );
      }
    }
  }

  _warnUnknownKeys(
    map,
    const <String>{
      'schemaVersion',
      'appId',
      'name',
      'processNames',
      'reinstallCommand',
      'reinstallHint',
      'docsUrl',
      'targets',
    },
    root,
    issues,
  );

  if (issues.any((issue) => issue.isError)) {
    return PluginDeserializeResult<PluginCleanupSpec>(issues: issues);
  }
  return PluginDeserializeResult<PluginCleanupSpec>(
    value: PluginCleanupSpec(
      schemaVersion: schemaVersion!,
      appId: appId ?? '',
      name: name ?? '',
      processNames: List<String>.unmodifiable(processNames),
      reinstallCommand: reinstallCommand ?? '',
      reinstallHint: reinstallHint ?? '',
      docsUrl: docsUrl ?? '',
      targets: List<PluginCleanupTarget>.unmodifiable(targets),
    ),
    issues: issues,
  );
}
