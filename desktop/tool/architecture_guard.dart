import 'dart:io';

import 'package:path/path.dart' as p;

/// 一条架构违规。
class ArchitectureViolation {
  const ArchitectureViolation({
    required this.file,
    required this.line,
    required this.rule,
    required this.detail,
  });

  /// 相对仓库根目录的路径，例如 `lib/screens/home_shell.dart`。
  final String file;

  /// 1 起始的行号。
  final int line;

  /// 规则编号，见 [architectureRules]。
  final String rule;

  /// 人能读的一句话说明。
  final String detail;

  @override
  String toString() => '$file:$line  [$rule] $detail';
}

/// 规则编号 → 规则说明（门禁输出与文档对照用）。
const Map<String, String> architectureRules = {
  'layer-direction': '只能依赖同层或更底层的目录；页面/组件不得 import 更上层的实现',
  'reexport-shim': '不允许只含 export 的转发文件：同一个类型只保留一个入口路径',
  'module-purity': 'modules/task 只做调度与执行记录，不得 import 界面层或其他业务模块',
  'layer-pure-dart': 'models/ 与 data/ 不引入 Flutter，为无头端复用保留可能',
  'package-boundary': '共享 Flutter 层（app_kit）不得反向依赖主应用（package:lgroup）',
  'screens-account-source':
      '页面只读 AccountController / AccountDataStore，不得直接调用账号/终端/清单/产物传输服务',
};

/// 页面（`lib/screens/**`）不得直接 import 的账号/云端传输服务。
///
/// 存量例外：
/// - `terminal_platforms_page.dart` 保留账号控制器为空时的测试/独立宿主注入回退；
/// - `apps_page.dart` / `chat_page.dart` 在未登录时回退终端凭据直读清单。
const Map<String, List<String>> screensDirectServiceAllowList = {
  'lib/screens/terminal_platforms_page.dart': <String>[
    'services/chat/pairing_service.dart',
    'services/chat/enroll_service.dart',
  ],
  'lib/screens/apps_page.dart': <String>[
    'services/chat/inventory_service.dart',
  ],
  'lib/screens/chat_page.dart': <String>[
    'services/chat/inventory_service.dart',
  ],
  // 存量：工程页的账号目录条目尚未切到 store；分身端配对向导没有账号控制器。
  'lib/screens/projects_page.dart': <String>[
    'services/chat/inventory_service.dart',
  ],
  'lib/screens/agent/agent_pairing_view.dart': <String>[
    'services/chat/pairing_service.dart',
  ],
};

/// 禁止页面直接 import 的传输服务路径片段。
const List<String> screensForbiddenServiceImports = <String>[
  'services/chat/pairing_service.dart',
  'services/chat/enroll_service.dart',
  'services/chat/inventory_service.dart',
  'satellite_core/src/artifact_index_client.dart',
];

/// 目录 → 层号，数字越小越底层。
///
/// `core` 与 `models` 同为最底层的共享内核：两者互相引用（配色依赖模型、模型
/// 复用格式化）是既有设计，不按「反向依赖」处理。
const Map<String, int> layerTiers = {
  'core': 0,
  'models': 0,
  'data': 2,
  'services': 3,
  'modules': 3,
  'widgets': 4,
  'screens': 5,
  'composition': 6,
};

/// `lib/` 根下的入口文件（`main.dart` / `app.dart` / `main_agent.dart`）层号。
///
/// 组合根可以引用任何一层，但也只能被自己引用。
const int entryTier = 7;

/// `modules/**/presentation/**` 的层号。
///
/// 这些文件本身就是界面（大盘卡片、提醒弹窗），与 `widgets/` 同层，
/// 因此允许它们 import `widgets/`；把它们算作业务层会逼着界面代码绕路。
const int modulePresentationTier = 4;

/// 存量反向依赖基线：文件 → 允许的反向依赖条数。
///
/// 现状只剩一类：`composition/` 同时是「装配清单」和「依赖容器」——`app_scope`、
/// `plugin_registry` 需要引用页面，页面又要读它们，单向分层表达不了这种双向关系。
/// 这些条目按「只减不增」维护：扫描发现某文件实际条数少于基线时会提示下调。
const Map<String, int> layerDirectionBaseline = {
  // 页面读装配清单：首页与插件页按 PluginRegistry 渲染，属于既定设计。
  'lib/screens/home_shell.dart': 1,
  'lib/screens/tools_page.dart': 1,
  // 共享层的组件/弹窗读 AppScope 拿依赖容器（AppScope 仍在 app_kit 内，
  // 只是分层上算「装配层」，所以按基线放行）。
  '../core/app_kit/lib/widgets/diary_segment_edit_dialog.dart': 1,
  // 提醒弹窗读 AppScope 拿 ReminderService。
  '../core/app_kit/lib/modules/dashboard/presentation/reminders/reminder_panel_dialog.dart':
      1,
};

/// 允许保留的转发文件（当前为空：18 个垫片已在 2026-12-11 清完）。
const Set<String> reexportShimAllowList = {};

/// `models/` 与 `data/` 里允许 import Flutter 的文件。
///
/// 这两处是已知的 Flutter 耦合：保险箱种类目录带 `IconData`、`AppConfig`
/// 用 `foundation`。不再新增；拆无头包前要逐个去掉。
const Set<String> layerPureDartAllowList = {
  '../core/app_kit/lib/models/vault_basis.dart',
  '../core/app_kit/lib/data/app_config.dart',
};

/// 本包名，用于解析 `package:lgroup/...` 形式的 import。
const String _packageName = 'lgroup';

final RegExp _directive = RegExp(
  r"""^\s*(import|export)\s+'([^']+)'""",
  multiLine: true,
);

/// 扫描 `lib/` 目录，返回全部架构违规（已扣掉基线里的存量）。
///
/// [directionBaseline]、[shimAllowList]、[pureDartAllowList] 可注入，便于单测
/// 用临时目录验证规则本身。
List<ArchitectureViolation> scanArchitecture(
  Directory root, {
  Map<String, int> directionBaseline = layerDirectionBaseline,
  Set<String> shimAllowList = reexportShimAllowList,
  Set<String> pureDartAllowList = layerPureDartAllowList,
  String? reportPrefix,
}) {
  final files = <File>[];
  for (final entity in root.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      files.add(entity);
    }
  }
  final byLibPath = <String, File>{};
  for (final file in files) {
    byLibPath[_toLibRelative(root, file)] = file;
  }

  final reportPath = _reportPrefix(root, reportPrefix);
  final known = byLibPath.keys.toSet();
  final violations = <ArchitectureViolation>[];
  final directionCounts = <String, int>{};

  for (final entry in byLibPath.entries) {
    final libPath = entry.key;
    final source = entry.value.readAsStringSync();
    final reported = '$reportPath$libPath';

    // 1. 分层方向。
    for (final match in _directive.allMatches(source)) {
      final target = _resolveTarget(libPath, match.group(2)!, known);
      if (target == null || target == libPath) {
        continue;
      }
      if (!_isUpward(libPath, target)) {
        continue;
      }
      directionCounts.update(reported, (value) => value + 1, ifAbsent: () => 1);
      final allowed = directionBaseline[reported] ?? 0;
      if (directionCounts[reported]! <= allowed) {
        continue;
      }
      violations.add(
        ArchitectureViolation(
          file: reported,
          line: _lineOf(source, match.start),
          rule: 'layer-direction',
          detail:
              '${_layerLabel(libPath)} 不得 import 更上层的 '
              '${_layerLabel(target)}（${match.group(2)}）',
        ),
      );
    }

    // 2. 纯转发文件。
    if (!shimAllowList.contains(reported) && _isReexportShim(source)) {
      violations.add(
        ArchitectureViolation(
          file: reported,
          line: 1,
          rule: 'reexport-shim',
          detail: '只含 export 的转发文件会让同一个类型出现两条路径，请直接 import 真实文件',
        ),
      );
    }

    // 3. modules/task 的纯度。
    if (libPath.startsWith('modules/task/') &&
        !libPath.contains('/presentation/')) {
      for (final match in _directive.allMatches(source)) {
        final uri = match.group(2)!;
        final target = _resolveTarget(libPath, uri, known);
        final flutterUi =
            uri.startsWith('package:flutter/') &&
            !uri.contains('foundation.dart');
        final foreignSublayer =
            target != null &&
            (target.startsWith('screens/') ||
                target.startsWith('widgets/') ||
                target.startsWith('composition/') ||
                target.startsWith('modules/dashboard/'));
        if (flutterUi || foreignSublayer) {
          violations.add(
            ArchitectureViolation(
              file: reported,
              line: _lineOf(source, match.start),
              rule: 'module-purity',
              detail: 'modules/task 只能依赖 core / models / data，以及同模块内的文件（$uri）',
            ),
          );
        }
      }
    }

    // 3.5 页面不得直接依赖账号/云端传输服务（统一走 AccountController / AccountDataStore）。
    if (libPath.startsWith('screens/')) {
      final allowedByFile =
          screensDirectServiceAllowList[reported] ?? const <String>[];
      for (final match in _directive.allMatches(source)) {
        final uri = match.group(2)!;
        if (!screensForbiddenServiceImports.any(uri.contains)) {
          continue;
        }
        if (allowedByFile.any(uri.contains)) {
          continue;
        }
        violations.add(
          ArchitectureViolation(
            file: reported,
            line: _lineOf(source, match.start),
            rule: 'screens-account-source',
            detail:
                '页面不得直接 import 传输服务，请改读 AccountController / AccountDataStore（$uri）',
          ),
        );
      }
    }

    // 4. models / data 的 Flutter 纯度。
    final inPureLayer =
        libPath.startsWith('models/') || libPath.startsWith('data/');
    if (inPureLayer && !pureDartAllowList.contains(reported)) {
      for (final match in _directive.allMatches(source)) {
        if (match.group(2)!.startsWith('package:flutter/')) {
          violations.add(
            ArchitectureViolation(
              file: reported,
              line: _lineOf(source, match.start),
              rule: 'layer-pure-dart',
              detail: 'models/ 与 data/ 应保持纯 Dart；需要 Flutter 类型时把界面关注点留在上层',
            ),
          );
        }
      }
    }
  }

  violations.sort((a, b) {
    final byFile = a.file.compareTo(b.file);
    return byFile != 0 ? byFile : a.line.compareTo(b.line);
  });
  return violations;
}

/// 基线里已不再被触发的条目（修复后应往下调），供 CLI 提示用。
List<String> architectureBurnDown(
  Directory root, {
  Map<String, int> directionBaseline = layerDirectionBaseline,
  String? reportPrefix,
}) {
  final files = <File>[];
  for (final entity in root.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      files.add(entity);
    }
  }
  final known = files.map((file) => _toLibRelative(root, file)).toSet();
  final counts = <String, int>{};
  for (final file in files) {
    final libPath = _toLibRelative(root, file);
    final reported = '${_reportPrefix(root, reportPrefix)}$libPath';
    final source = file.readAsStringSync();
    for (final match in _directive.allMatches(source)) {
      final target = _resolveTarget(libPath, match.group(2)!, known);
      if (target == null || target == libPath) {
        continue;
      }
      if (_isUpward(libPath, target)) {
        counts.update(reported, (value) => value + 1, ifAbsent: () => 1);
      }
    }
  }
  final hints = <String>[];
  final prefix = _reportPrefix(root, reportPrefix);
  for (final entry in directionBaseline.entries) {
    // 只评估属于这个根的条目：`lib/` 与 `../core/app_kit/lib/` 各扫一遍，
    // 不按前缀过滤会把对方的条目误报成「实际 0」。
    if (!entry.key.startsWith(prefix)) {
      continue;
    }
    final actual = counts[entry.key] ?? 0;
    if (actual < entry.value) {
      hints.add('${entry.key}: 基线 ${entry.value} → 实际 $actual，可以下调');
    }
  }
  return hints;
}

/// 层号。
int tierOf(String libPath) {
  final parts = libPath.split('/');
  if (parts.length == 1) {
    return entryTier;
  }
  if (parts.first == 'modules' && parts.contains('presentation')) {
    return modulePresentationTier;
  }
  return layerTiers[parts.first] ?? entryTier;
}

/// 层名（报告与提示用）。
String _layerLabel(String libPath) {
  final parts = libPath.split('/');
  if (parts.length == 1) {
    return '入口';
  }
  if (parts.first == 'modules') {
    if (parts.contains('presentation')) {
      return 'modules/presentation';
    }
    return 'modules';
  }
  return parts.first;
}

bool _isUpward(String from, String to) => tierOf(to) > tierOf(from);

/// 解析一条 import/export 到 lib 内的相对路径；解析不到（包外、不存在的文件）返回 null。
String? _resolveTarget(String fromLibPath, String uri, Set<String> known) {
  if (uri.startsWith('dart:')) {
    return null;
  }
  String resolved;
  if (uri.startsWith('package:$_packageName/')) {
    resolved = uri.substring('package:$_packageName/'.length);
  } else if (uri.startsWith('package:')) {
    return null;
  } else {
    resolved = p.posix.normalize(
      p.posix.join(p.posix.dirname(fromLibPath), uri),
    );
  }
  if (!resolved.endsWith('.dart')) {
    resolved = '$resolved.dart';
  }
  return known.contains(resolved) ? resolved : null;
}

/// 文件是否只有 export（以及 import / library / typedef 别名 / 注释）。
///
/// 只看 `export` 的转发文件、以及「import + export + `typedef 旧名 = 新名`」的兼容
/// 别名文件都算垫片：同一个类型不能有两条入口。
bool _isReexportShim(String source) {
  var hasExport = false;
  for (final raw in source.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty ||
        line.startsWith('//') ||
        line.startsWith('/*') ||
        line.startsWith('*') ||
        line.endsWith('*/')) {
      continue;
    }
    if (line.startsWith('export ')) {
      hasExport = true;
      continue;
    }
    if (line.startsWith('import ') ||
        line.startsWith('library ') ||
        line.startsWith('typedef ')) {
      continue;
    }
    return false;
  }
  return hasExport;
}

String _toLibRelative(Directory root, File file) {
  final rel = p.relative(file.path, from: root.path);
  return rel.replaceAll(r'\', '/');
}

/// 报告路径前缀：扫 `lib/` 时统一写成 `lib/...`，扫其它目录时用原样相对路径。
///
/// [override] 用于第二个根（`../core/app_kit/lib`）：它的 basename 也是 `lib`，
/// 不加前缀会和主应用的 `lib/...` 撞名，基线条目就分不清是哪一边的。
String _reportPrefix(Directory root, [String? override]) {
  if (override != null) {
    return override;
  }
  return p.basename(root.path) == 'lib' ? 'lib/' : '';
}

/// 反向依赖门禁：`root` 下不允许 import [packages] 里的包。
///
/// 用来守住「共享层不得依赖主应用」：`../core/app_kit` 一旦 import
/// `package:lgroup/...`，就会形成包级环，也意味着有人把界面层的东西塞回共享层。
List<ArchitectureViolation> scanForbiddenImports(
  Directory root, {
  required Set<String> packages,
  String reportPrefix = '',
}) {
  final violations = <ArchitectureViolation>[];
  for (final entity in root.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final libPath = _toLibRelative(root, entity);
    final source = entity.readAsStringSync();
    for (final match in _directive.allMatches(source)) {
      final uri = match.group(2)!;
      for (final package in packages) {
        if (!uri.startsWith('package:$package/')) {
          continue;
        }
        violations.add(
          ArchitectureViolation(
            file: '$reportPrefix$libPath',
            line: _lineOf(source, match.start),
            rule: 'package-boundary',
            detail: '共享层不得反向依赖 $package（$uri）',
          ),
        );
      }
    }
  }
  return violations;
}

int _lineOf(String source, int offset) {
  var line = 1;
  for (var i = 0; i < offset && i < source.length; i++) {
    if (source[i] == '\n') {
      line++;
    }
  }
  return line;
}
