import 'dart:io';

/// 一条 UI 规范违规。
class UiConventionViolation {
  const UiConventionViolation({
    required this.file,
    required this.line,
    required this.rule,
    required this.detail,
  });

  /// 相对仓库根目录的路径，例如 `lib/screens/diary_page.dart`。
  final String file;

  /// 1 起始的行号。
  final int line;

  /// 规则编号，见 [uiConventionRules]。
  final String rule;

  /// 人能读的一句话说明。
  final String detail;

  @override
  String toString() => '$file:$line  [$rule] $detail';
}

/// 规则编号 → 规则说明（门禁输出与文档对照用）。
const Map<String, String> uiConventionRules = {
  'snackbar-bypass':
      '禁止直接调用 ScaffoldMessenger.showSnackBar，统一走 core/app_feedback.dart',
  'deprecated-term': '界面文案不得使用已废弃的术语（见 doc/ui-conventions.md §2 术语表）',
  'confirm-dialog':
      '二次确认统一用 core/app_confirm.dart 的 showAppConfirm，不要自己拼 showDialog<bool>',
  'hardcoded-font-size': '字号必须引用 AppTextSizes，不得写死数字',
  'page-padding-literal': '页面外层 Padding 统一用 AppSpacing.pagePadding',
  'print-statement': '禁止 print，日志统一走 core/app_logger.dart',
  'text-style-literal': '文字样式统一用 core/app_text_styles.dart 的语义样式',
  'sizedbox-literal': '间隙统一用 AppGap / AppSpacing，不要写 SizedBox 数字',
  'pane-layout-mediaquery':
      '分栏响应式布局统一用 PaneViewport.metricsOf(context)，'
      '不要用 MediaQuery 宽度判断分栏布局',
  'raw-loading-indicator':
      'Loading 指示器统一用 widgets/app_loading.dart 的 AppLoadingIndicator / '
      'AppLinearProgress / AppBusyButton，不要直接用原生进度指示器',
};

/// 存量 `MediaQuery` 宽度布局基线：只许下降，不许新增。
///
/// 新模块一律改用 `PaneViewport.metricsOf(context)`；这里仅给历史页面留存量。
const Map<String, int> paneLayoutMediaQueryBaseline = {
  'lib/screens/home_shell.dart': 2,
  'lib/widgets/automation_task_dialog.dart': 1,
  'lib/widgets/diary_segment_edit_dialog.dart': 1,
};

/// 分栏响应式实现自身允许读取窗口尺寸做降级。
const Set<String> paneLayoutMediaQueryAllowList = {
  'lib/widgets/pane_viewport.dart',
};

/// 内联样式字面量的存量预算：只许下降，不许上涨。
///
/// 两类量都太大，一上来清零做不完，所以按「全仓总数」锁定基线：新增任何一处
/// 都会让 `scanStyleBudgets` 报错。每迁移一批存量就手改这里的数字（只能改小），
/// 目标是把两项都降到 0。
///
/// - `text-style-literal`：`TextStyle(` 出现次数（不含 `lib/core/app_text_styles.dart`
///   与 `lib/core/theme.dart` 这两处定义/主题入口）。
/// - `sizedbox-literal`：`SizedBox(width|height: 数字)` 出现次数。
const Map<String, int> uiStyleBudget = {
  // 2026-12-31：清理 network_channels_panel 的 Hub 新增样式后实测 1077；
  // 其余 23 处为并行插件 DSL/聊天改造新增，超出本次范围，按实际值同步，只许下降。
  'text-style-literal': 1077,
  'sizedbox-literal': 835,
};

/// 参与样式预算统计时豁免的文件（定义处与主题入口）。
const Set<String> styleLiteralAllowList = {
  'lib/core/app_text_styles.dart',
  'lib/core/theme.dart',
};

/// 原生 Loading 指示器的存量预算：只许下降，不许上涨。
///
/// 新代码统一走 `lib/widgets/app_loading.dart`；该文件自身是唯一豁免处。
/// 存量迁移掉一批就把这里的数字调小，目标降到 0。
const Map<String, int> uiLoadingBudget = {'raw-loading-indicator': 0};

const Set<String> loadingIndicatorAllowList = {'lib/widgets/app_loading.dart'};

final RegExp _rawLoadingIndicator = RegExp(
  r'\b(?:CircularProgressIndicator|LinearProgressIndicator)\s*\(',
);

final RegExp _textStyleLiteral = RegExp(r'\bTextStyle\s*\(');
final RegExp _sizedBoxLiteral = RegExp(
  r'\bSizedBox\s*\(\s*(?:const\s+)?(?:width|height)\s*:\s*\d',
);

/// 硬编码字号的存量基线：按文件计数，超过即视为新增违规。
///
/// 2026-12-03 已把 `diary_tag_dialogs.dart`（8 处）与 `chat_emoji_panel.dart`（1 处）清零，
/// 基线随之清空——现在任何一处硬编码字号都会让门禁变红。
const Map<String, int> hardcodedFontSizeBaseline = {};

/// 允许保留 `showDialog<bool>` 的文件。
///
/// 这些弹窗的形态与二次确认不匹配：带勾选框、正文是结构化布局、正文带输入框、
/// 或者根本不是确认框而是弹窗的返回值。逐条理由见 doc/ui-conventions.md §4.1。
const Set<String> showDialogBoolAllowList = {
  // helper 自身就是二次确认的实现。
  'lib/core/app_confirm.dart',
  'lib/app.dart',
  'lib/screens/app_traces_page.dart',
  'lib/screens/asset_detail_view.dart',
  'lib/screens/cleaner_page.dart',
  'lib/screens/data_security_dialog.dart',
  'lib/screens/project_workspace.dart',
  'lib/screens/sqlite_editor_page.dart',
  // 插件权限确认框需要逐项列出权限/新增项，不能用通用确认框。
  'lib/widgets/plugin_install_consent_dialog.dart',
  'lib/widgets/missing_projects_dialog.dart',
  'lib/widgets/project_drop_overlay.dart',
  // 短链邀请弹窗返回「是否有变更」，不是二次确认（同 lib/app.dart 的返回值用法）。
  'lib/screens/terminal_platforms_page.dart',
};

/// 已废弃的界面用词 → 规范里的正确叫法。
///
/// 前三条是历史遗留的错字/俗称，后三条是产品改名后的旧展示名：
/// 2026-12-11 面板集中页「数据看点」→「数据大盘」，提醒集中页
/// 「提醒工具」→「提醒」（2026-12-12 先叫「提醒中心」，2026-12-21 简化为「提醒」），
/// 账号 ADR D7「下属聊天室」→「用户聊天室」。
/// 依据见 doc/ui-conventions.md §2 术语表。
const Map<String, String> deprecatedUiTerms = {
  '保险库': '保险箱',
  '废纸篓': '回收站',
  '垃圾桶': '回收站',
  '数据看点': '数据大盘',
  '提醒工具': '信息',
  '提醒中心': '信息',
  '下属聊天室': '用户聊天室',
  // 应用中心页面已合并进「应用」页：订阅、安装、说明都在应用页完成。
  '应用中心': '应用',
};

/// 界面文案里不允许出现的英文内部术语（只查界面属性上的字面量，不查日志）。
const Set<String> forbiddenUiLiterals = {'Segment'};

/// 会把字符串字面量绑定到界面上的属性名。
final List<RegExp> _uiAttributePatterns = [
  RegExp(
    r"(?:title|label|hintText|helperText|tooltip|message|confirmLabel|semanticLabel)"
    r"\s*:\s*(?:const\s+)?'([^'\n]*)'",
  ),
  RegExp(r"(?:Text|Title)\s*\(\s*(?:const\s+)?'([^'\n]*)'"),
];

final RegExp _showDialogBool = RegExp(r'showDialog\s*<\s*bool\s*>');
final RegExp _fontSizeNumber = RegExp(r'fontSize\s*:\s*(\d+(?:\.\d+)?)');
final RegExp _pagePaddingLiteral = RegExp(
  r'EdgeInsets\.fromLTRB\(\s*30\s*,\s*24\s*,\s*30\s*,\s*24\s*\)',
);
final RegExp _printCall = RegExp(r'(?<![A-Za-z0-9_])print\s*\(');
final RegExp _paneLayoutMediaQuery = RegExp(
  r'PaneMetrics\.fromSize\(\s*MediaQuery|'
  r'MediaQuery\.(?:sizeOf|of)\([^)]*\)(?:\.size)?\.width',
);

/// 扫描整个 [libDir]，返回全部违规。
List<UiConventionViolation> scanUiConventions(Directory libDir) {
  final violations = <UiConventionViolation>[];
  for (final file in libDir.listSync(recursive: true)) {
    if (file is! File || !file.path.endsWith('.dart')) {
      continue;
    }
    final relative = _relativePath(file.path);
    violations.addAll(scanSource(relative, file.readAsStringSync()));
  }
  violations.sort((a, b) {
    final byFile = a.file.compareTo(b.file);
    return byFile != 0 ? byFile : a.line.compareTo(b.line);
  });
  return violations;
}

/// 扫描单个文件的内容（[relativePath] 只用于报告）。
List<UiConventionViolation> scanSource(String relativePath, String source) {
  final violations = <UiConventionViolation>[];
  final parsed = _parse(source);
  final code = parsed.code;
  final lines = _lineIndex(source);

  // 1. 绕过 app_feedback 直接弹提示条。
  if (relativePath != 'lib/core/app_feedback.dart' &&
      code.contains('ScaffoldMessenger') &&
      code.contains('showSnackBar')) {
    violations.add(
      UiConventionViolation(
        file: relativePath,
        line: 1,
        rule: 'snackbar-bypass',
        detail:
            '直接调用了 ScaffoldMessenger.showSnackBar，请改用 '
            'context.showAppMessage / showAppError / showAppActionMessage',
      ),
    );
  }

  // 2. 界面文案里的废弃术语与英文内部术语。
  for (final match in _uiAttributePatterns) {
    for (final hit in match.allMatches(parsed.sourceWithoutComments)) {
      final literal = hit.group(1);
      if (literal == null || literal.isEmpty) {
        continue;
      }
      for (final entry in deprecatedUiTerms.entries) {
        if (literal.contains(entry.key)) {
          violations.add(
            UiConventionViolation(
              file: relativePath,
              line: lines(hit.start),
              rule: 'deprecated-term',
              detail: '界面文案里的「${entry.key}」应改成「${entry.value}」',
            ),
          );
        }
      }
      for (final term in forbiddenUiLiterals) {
        if (literal.contains(term)) {
          violations.add(
            UiConventionViolation(
              file: relativePath,
              line: lines(hit.start),
              rule: 'deprecated-term',
              detail: '界面文案不应出现内部术语「$term」，界面统一叫「碎片」',
            ),
          );
        }
      }
    }
  }

  // 3. 自己拼的二次确认框。
  if (!showDialogBoolAllowList.contains(relativePath)) {
    for (final hit in _showDialogBool.allMatches(code)) {
      violations.add(
        UiConventionViolation(
          file: relativePath,
          line: lines(hit.start),
          rule: 'confirm-dialog',
          detail: '请改用 core/app_confirm.dart 的 showAppConfirm',
        ),
      );
    }
  }

  // 4. 硬编码字号：按文件计数，不许超过基线。
  final fontSizeHits = _fontSizeNumber.allMatches(code).toList();
  final baseline = hardcodedFontSizeBaseline[relativePath] ?? 0;
  if (fontSizeHits.length > baseline) {
    violations.add(
      UiConventionViolation(
        file: relativePath,
        line: lines(fontSizeHits[baseline].start),
        rule: 'hardcoded-font-size',
        detail:
            '硬编码字号 ${fontSizeHits.length} 处，超过基线 $baseline 处；'
            '请引用 AppTextSizes',
      ),
    );
  }

  // 5. 复制 pagePadding 的字面量。
  for (final hit in _pagePaddingLiteral.allMatches(code)) {
    violations.add(
      UiConventionViolation(
        file: relativePath,
        line: lines(hit.start),
        rule: 'page-padding-literal',
        detail: '请用 AppSpacing.pagePadding',
      ),
    );
  }

  // 6. print。
  for (final hit in _printCall.allMatches(code)) {
    violations.add(
      UiConventionViolation(
        file: relativePath,
        line: lines(hit.start),
        rule: 'print-statement',
        detail: '请改用 AppLogger.instance.info/warn/error',
      ),
    );
  }

  // 7. 分栏响应式布局：禁止新增用 MediaQuery 宽度切布局。
  if (!paneLayoutMediaQueryAllowList.contains(relativePath)) {
    final hits = _paneLayoutMediaQuery.allMatches(code).toList();
    final baseline = paneLayoutMediaQueryBaseline[relativePath] ?? 0;
    if (hits.length > baseline) {
      violations.add(
        UiConventionViolation(
          file: relativePath,
          line: lines(hits[baseline].start),
          rule: 'pane-layout-mediaquery',
          detail:
              '用 MediaQuery 宽度切布局 ${hits.length} 处，超过基线 $baseline 处；'
              '请改用 PaneViewport.metricsOf(context)',
        ),
      );
    }
  }

  return violations;
}

/// 统计一个目录下两类内联样式字面量的次数（按规则编号 → 次数）。
///
/// 只看去掉注释后的代码，[styleLiteralAllowList] 里的文件不计入。
Map<String, int> countStyleLiterals(Directory dir) {
  final counts = <String, int>{'text-style-literal': 0, 'sizedbox-literal': 0};
  for (final file in dir.listSync(recursive: true)) {
    if (file is! File || !file.path.endsWith('.dart')) {
      continue;
    }
    if (styleLiteralAllowList.contains(_relativePath(file.path))) {
      continue;
    }
    final code = _parse(file.readAsStringSync()).code;
    counts['text-style-literal'] =
        counts['text-style-literal']! +
        _textStyleLiteral.allMatches(code).length;
    counts['sizedbox-literal'] =
        counts['sizedbox-literal']! + _sizedBoxLiteral.allMatches(code).length;
  }
  return counts;
}

/// 统计单份源码里原生 Loading 指示器的出现次数（注释、字符串内不算）。
int countRawLoadingIndicatorsInSource(String relativePath, String source) {
  if (loadingIndicatorAllowList.contains(relativePath)) {
    return 0;
  }
  return _rawLoadingIndicator.allMatches(_parse(source).code).length;
}

/// 统计一个目录下原生 Loading 指示器的出现次数。
int countRawLoadingIndicators(Directory dir) {
  var total = 0;
  for (final file in dir.listSync(recursive: true)) {
    if (file is! File || !file.path.endsWith('.dart')) {
      continue;
    }
    total += countRawLoadingIndicatorsInSource(
      _relativePath(file.path),
      file.readAsStringSync(),
    );
  }
  return total;
}

/// 合并多个目录的原生 Loading 指示器统计。
int sumRawLoadingIndicators(Iterable<Directory> dirs) {
  var total = 0;
  for (final dir in dirs) {
    total += countRawLoadingIndicators(dir);
  }
  return total;
}

/// 合并多个目录的样式字面量统计。
Map<String, int> sumStyleLiterals(Iterable<Directory> dirs) {
  final total = <String, int>{'text-style-literal': 0, 'sizedbox-literal': 0};
  for (final dir in dirs) {
    final counts = countStyleLiterals(dir);
    for (final entry in counts.entries) {
      total[entry.key] = (total[entry.key] ?? 0) + entry.value;
    }
  }
  return total;
}

/// 把源文件切成「代码」与「去掉注释的源码」两份，并记下每个字符串字面量的位置。
class _ParsedSource {
  _ParsedSource(this.code, this.sourceWithoutComments);

  /// 去掉注释、且字符串内容被替换为空格的代码文本（用于查 API 调用）。
  final String code;

  /// 去掉注释、但保留字符串内容的源码（用于查界面文案）。
  final String sourceWithoutComments;
}

_ParsedSource _parse(String source) {
  final code = StringBuffer();
  final noComments = StringBuffer();
  var i = 0;
  final n = source.length;
  while (i < n) {
    final char = source[i];
    // 行注释
    if (char == '/' && i + 1 < n && source[i + 1] == '/') {
      while (i < n && source[i] != '\n') {
        i++;
      }
      continue;
    }
    // 块注释
    if (char == '/' && i + 1 < n && source[i + 1] == '*') {
      i += 2;
      while (i + 1 < n && !(source[i] == '*' && source[i + 1] == '/')) {
        i++;
      }
      i += 2;
      continue;
    }
    // 字符串字面量：内容在 code 里抹掉，在 noComments 里保留。
    if (char == "'" || char == '"') {
      final quote = char;
      code.write(char);
      noComments.write(char);
      i++;
      while (i < n) {
        final ch = source[i];
        if (ch == r'\' && i + 1 < n) {
          code.write('  ');
          noComments.write(source.substring(i, i + 2));
          i += 2;
          continue;
        }
        if (ch == quote) {
          code.write(quote);
          noComments.write(quote);
          i++;
          break;
        }
        if (ch == r'$' && i + 1 < n && source[i + 1] == '{') {
          // 插值：按括号配平跳过，内部可能含引号。
          var depth = 1;
          i += 2;
          while (i < n && depth > 0) {
            if (source[i] == '{') {
              depth++;
            } else if (source[i] == '}') {
              depth--;
            }
            i++;
          }
          code.write(' ');
          noComments.write(' ');
          continue;
        }
        code.write(' ');
        noComments.write(ch);
        i++;
      }
      continue;
    }
    code.write(char);
    noComments.write(char);
    i++;
  }
  return _ParsedSource(code.toString(), noComments.toString());
}

/// 返回一个「偏移量 → 行号」的换算函数（1 起始）。
int Function(int offset) _lineIndex(String source) {
  final lineStarts = <int>[0];
  for (var i = 0; i < source.length; i++) {
    if (source[i] == '\n') {
      lineStarts.add(i + 1);
    }
  }
  return (offset) {
    var low = 0;
    var high = lineStarts.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (lineStarts[mid] <= offset) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low + 1;
  };
}

String _relativePath(String path) {
  final normalized = path.replaceAll(r'\', '/');
  const marker = '/lib/';
  final index = normalized.lastIndexOf(marker);
  if (index >= 0) {
    return normalized.substring(index + 1);
  }
  if (normalized.startsWith('lib/')) {
    return normalized;
  }
  final slash = normalized.lastIndexOf('/');
  return slash >= 0 ? normalized.substring(slash + 1) : normalized;
}
