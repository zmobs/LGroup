import 'dart:convert';
import 'dart:io';

/// 把 `flutter test --file-reporter json:...` 的事件流转换成 JUnit XML、
/// 自包含 HTML 报告与 Markdown/JSON 摘要，并归档 golden / 实机截图。
///
/// 用法：
///   dart run tool/test_report.dart \
///     --input build/test_reports/flutter_test.json \
///     --output build/test_reports \
///     [--visual build/test_reports/visual_smoke.json] \
///     [--test-root test] [--fail-on-failures]
void main(List<String> args) {
  final options = _ReportOptions.parse(args);
  if (options == null) {
    stderr.writeln(
      '用法: dart run tool/test_report.dart --input <json> --output <dir> '
      '[--visual <visual_smoke.json>] [--test-root <test>] '
      '[--fail-on-failures]',
    );
    exitCode = 64;
    return;
  }
  final inputFile = File(options.input);
  if (!inputFile.existsSync()) {
    stderr.writeln('找不到测试事件日志：${options.input}');
    exitCode = 2;
    return;
  }
  final visualContent = options.visual == null
      ? null
      : _readOptional(options.visual!);
  if (options.visual != null && visualContent == null) {
    stderr.writeln('找不到实机截图结果：${options.visual}');
    exitCode = 2;
    return;
  }
  final outputDir = Directory(options.output)..createSync(recursive: true);
  final testRoot = Directory(options.testRoot);
  final data = generateReportData(
    jsonContent: inputFile.readAsStringSync(),
    testRoot: testRoot,
    outputDir: outputDir,
    visualJsonContent: visualContent,
  );
  outputDir.childFile('junit.xml').writeAsStringSync(renderJunitXml(data));
  outputDir.childFile('index.html').writeAsStringSync(renderHtml(data));
  outputDir
      .childFile('summary.json')
      .writeAsStringSync(renderSummaryJson(data));
  outputDir
      .childFile('summary.md')
      .writeAsStringSync(renderSummaryMarkdown(data));
  stdout.writeln(renderConsoleSummary(data, outputDir));
  for (final warning in data.warnings) {
    stderr.writeln('警告：$warning');
  }
  if (options.failOnFailures && !data.success) {
    exitCode = 1;
  }
}

String? _readOptional(String path) {
  final file = File(path);
  return file.existsSync() ? file.readAsStringSync() : null;
}

extension _DirectoryChild on Directory {
  File childFile(String name) => File('$path${Platform.pathSeparator}$name');
}

class _ReportOptions {
  const _ReportOptions({
    required this.input,
    required this.output,
    required this.visual,
    required this.testRoot,
    required this.failOnFailures,
  });

  final String input;
  final String output;
  final String? visual;
  final String testRoot;
  final bool failOnFailures;

  static _ReportOptions? parse(List<String> args) {
    String? input;
    String? output;
    String? visual;
    var testRoot = 'test';
    var failOnFailures = false;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--fail-on-failures') {
        failOnFailures = true;
        continue;
      }
      if (i + 1 >= args.length) {
        continue;
      }
      final value = args[i + 1];
      if (arg == '--input') {
        input = value;
        i++;
      } else if (arg == '--output') {
        output = value;
        i++;
      } else if (arg == '--visual') {
        visual = value;
        i++;
      } else if (arg == '--test-root') {
        testRoot = value;
        i++;
      }
    }
    if (input == null || output == null) {
      return null;
    }
    return _ReportOptions(
      input: input,
      output: output,
      visual: visual,
      testRoot: testRoot,
      failOnFailures: failOnFailures,
    );
  }
}

class ReportCase {
  const ReportCase({
    required this.suite,
    required this.name,
    required this.status,
    required this.durationMs,
    required this.output,
    required this.message,
    required this.stackTrace,
  });

  /// 测试文件路径（来自 JSON reporter 的 suite.path）。
  final String suite;

  /// 完整用例名（含 group 前缀）。
  final String name;

  /// success / failure / error / skipped。
  final String status;
  final int durationMs;
  final String output;
  final String? message;
  final String? stackTrace;

  bool get isFailure => status == 'failure' || status == 'error';
  bool get isError => status == 'error';
  bool get isSkipped => status == 'skipped';
}

class ScreenshotArtifact {
  const ScreenshotArtifact({
    required this.label,
    required this.reportRelativePath,
    required this.sourcePath,
    required this.isVisual,
    this.diffReportRelativePath,
    this.baseline,
    this.matched,
    this.skipped = false,
    this.reason = '',
    this.diffPixels,
    this.diffRatio,
  });

  final String label;
  final String reportRelativePath;
  final String sourcePath;
  final String? diffReportRelativePath;
  final String? baseline;
  final bool isVisual;
  final bool? matched;
  final bool skipped;
  final String reason;
  final int? diffPixels;
  final double? diffRatio;
}

class TestReportData {
  const TestReportData({
    required this.cases,
    required this.warnings,
    required this.totalDurationMs,
    required this.doneSuccess,
    required this.goldenArtifacts,
    required this.visualArtifacts,
    required this.generatedAt,
  });

  final List<ReportCase> cases;
  final List<String> warnings;
  final int totalDurationMs;
  final bool doneSuccess;
  final List<ScreenshotArtifact> goldenArtifacts;
  final List<ScreenshotArtifact> visualArtifacts;
  final DateTime generatedAt;

  int get passedCount => cases.where((c) => c.status == 'success').length;
  int get failureCount => cases.where((c) => c.status == 'failure').length;
  int get errorCount => cases.where((c) => c.status == 'error').length;
  int get skippedCount => cases.where((c) => c.status == 'skipped').length;
  int get failedCount => failureCount + errorCount;
  int get totalCount => cases.length;

  bool get success => doneSuccess && failedCount == 0 && cases.isNotEmpty;

  List<ReportCase> get failures => cases.where((c) => c.isFailure).toList();

  Map<String, List<ReportCase>> get suites {
    final grouped = <String, List<ReportCase>>{};
    for (final testCase in cases) {
      grouped.putIfAbsent(testCase.suite, () => <ReportCase>[]).add(testCase);
    }
    return grouped;
  }
}

class _CaseBuilder {
  _CaseBuilder({
    required this.suite,
    required this.name,
    required this.startMs,
  });

  final String suite;
  final String name;
  final int startMs;
  final StringBuffer _output = StringBuffer();
  final List<String> errorMessages = <String>[];
  final List<String> stackTraces = <String>[];

  void addOutput(String message) {
    if (message.isEmpty) {
      return;
    }
    if (_output.isNotEmpty && !_output.toString().endsWith('\n')) {
      _output.write('\n');
    }
    _output.write(message);
  }

  void addError(String error, String? stackTrace) {
    if (error.isNotEmpty) {
      errorMessages.add(error);
    }
    if (stackTrace != null && stackTrace.trim().isNotEmpty) {
      stackTraces.add(stackTrace);
    }
  }

  String get output => _output.toString();
  String? get message =>
      errorMessages.isEmpty ? null : errorMessages.join('\n');
  String? get stackTrace => stackTraces.isEmpty ? null : stackTraces.join('\n');
}

TestReportData parseTestEvents(String jsonContent) {
  final suitePaths = <int, String>{};
  final builders = <int, _CaseBuilder>{};
  final cases = <ReportCase>[];
  final warnings = <String>[];
  var totalDurationMs = 0;
  var lastEventTime = 0;
  var doneSeen = false;
  var doneSuccess = false;

  final lines = const LineSplitter().convert(jsonContent);
  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    final event = _asMap(decoded);
    if (event == null) {
      continue;
    }
    final type = _asString(event['type']);
    final eventTime = _asInt(event['time']) ?? 0;
    if (eventTime > lastEventTime) {
      lastEventTime = eventTime;
    }
    if (type == 'suite') {
      final suite = _asMap(event['suite']);
      final id = _asInt(suite?['id']);
      final path = _asString(suite?['path']) ?? 'unknown';
      if (id != null) {
        suitePaths[id] = path;
      }
    } else if (type == 'testStart') {
      final test = _asMap(event['test']);
      final id = _asInt(test?['id']);
      if (test == null || id == null) {
        continue;
      }
      final suiteId = _asInt(test['suiteID']);
      builders[id] = _CaseBuilder(
        suite: suiteId == null ? 'unknown' : suitePaths[suiteId] ?? 'unknown',
        name: _asString(test['name']) ?? 'unnamed',
        startMs: eventTime,
      );
    } else if (type == 'print') {
      final id = _asInt(event['testID']);
      final message = _asString(event['message']);
      final builder = id == null ? null : builders[id];
      if (builder != null && message != null) {
        builder.addOutput(message);
      }
    } else if (type == 'error') {
      final id = _asInt(event['testID']);
      final builder = id == null ? null : builders[id];
      if (builder != null) {
        builder.addError(
          _asString(event['error']) ?? 'unknown error',
          _asString(event['stackTrace']),
        );
      }
    } else if (type == 'testDone') {
      final id = _asInt(event['testID']);
      final builder = id == null ? null : builders[id];
      if (builder == null) {
        continue;
      }
      builders.remove(id);
      if (event['hidden'] == true) {
        continue;
      }
      final skipped = event['skipped'] == true;
      final rawResult = _asString(event['result']) ?? 'error';
      final status = skipped
          ? 'skipped'
          : (rawResult == 'success' ||
                rawResult == 'failure' ||
                rawResult == 'error')
          ? rawResult
          : 'error';
      final duration = eventTime - builder.startMs;
      cases.add(
        ReportCase(
          suite: builder.suite,
          name: builder.name,
          status: status,
          durationMs: duration < 0 ? 0 : duration,
          output: builder.output,
          message: builder.message,
          stackTrace: builder.stackTrace,
        ),
      );
    } else if (type == 'done') {
      doneSeen = true;
      doneSuccess = event['success'] == true;
      totalDurationMs = eventTime;
    }
  }

  for (final builder in builders.values) {
    cases.add(
      ReportCase(
        suite: builder.suite,
        name: builder.name,
        status: 'error',
        durationMs: 0,
        output: builder.output,
        message: '测试未结束（缺少 testDone 事件，可能是进程崩溃或超时）',
        stackTrace: builder.stackTrace,
      ),
    );
  }
  if (!doneSeen) {
    warnings.add('事件日志中缺少 done 事件，测试可能被中断');
    totalDurationMs = lastEventTime;
  }
  if (cases.isEmpty) {
    warnings.add('事件日志中没有任何用例结果');
  }
  return TestReportData(
    cases: cases,
    warnings: warnings,
    totalDurationMs: totalDurationMs,
    doneSuccess: doneSuccess,
    goldenArtifacts: const <ScreenshotArtifact>[],
    visualArtifacts: const <ScreenshotArtifact>[],
    generatedAt: DateTime.now().toUtc(),
  );
}

TestReportData generateReportData({
  required String jsonContent,
  required Directory testRoot,
  required Directory outputDir,
  String? visualJsonContent,
  DateTime? now,
}) {
  final base = parseTestEvents(jsonContent);
  final extraWarnings = <String>[];
  final golden = _collectGoldenArtifacts(
    testRoot: testRoot,
    outputDir: outputDir,
    warnings: extraWarnings,
  );
  final visual = visualJsonContent == null
      ? const <ScreenshotArtifact>[]
      : _collectVisualArtifacts(
          visualJsonContent,
          outputDir: outputDir,
          warnings: extraWarnings,
        );
  return TestReportData(
    cases: base.cases,
    warnings: <String>[...base.warnings, ...extraWarnings],
    totalDurationMs: base.totalDurationMs,
    doneSuccess: base.doneSuccess,
    goldenArtifacts: golden,
    visualArtifacts: visual,
    generatedAt: (now ?? DateTime.now()).toUtc(),
  );
}

List<ScreenshotArtifact> _collectGoldenArtifacts({
  required Directory testRoot,
  required Directory outputDir,
  required List<String> warnings,
}) {
  if (!testRoot.existsSync()) {
    return const <ScreenshotArtifact>[];
  }
  final candidates = <File>[];
  final seen = <String>{};
  final failureDirs = <Directory>[
    Directory(_joinPath(testRoot.path, 'failures')),
    Directory(_joinPath(testRoot.path, 'golden/failures')),
  ];
  for (final dir in failureDirs) {
    if (!dir.existsSync()) {
      continue;
    }
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.png')) {
        final abs = entity.absolute.path;
        if (seen.add(abs)) {
          candidates.add(entity);
        }
      }
    }
  }
  final goldensDir = Directory(_joinPath(testRoot.path, 'goldens'));
  if (goldensDir.existsSync()) {
    for (final entity in goldensDir.listSync(recursive: true)) {
      if (entity is! File) {
        continue;
      }
      final name = entity.uri.pathSegments.isEmpty
          ? entity.path
          : entity.uri.pathSegments.last;
      final failureImage =
          name.contains('masterImage') ||
          name.contains('testImage') ||
          name.contains('isolatedDiff') ||
          name.contains('maskedImage') ||
          name.endsWith('-diff.png');
      if (!failureImage) {
        continue;
      }
      final abs = entity.absolute.path;
      if (seen.add(abs)) {
        candidates.add(entity);
      }
    }
  }
  candidates.sort((a, b) => a.path.compareTo(b.path));
  final artifacts = <ScreenshotArtifact>[];
  for (final file in candidates) {
    final relative = _relativePath(testRoot, file);
    final target = File(
      _joinPath(outputDir.path, 'screenshots/golden/$relative'),
    );
    try {
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
      artifacts.add(
        ScreenshotArtifact(
          label: relative,
          reportRelativePath: 'screenshots/golden/$relative',
          sourcePath: file.path,
          isVisual: false,
        ),
      );
    } on FileSystemException catch (error) {
      warnings.add('复制 golden 截图失败：${file.path}（$error）');
    }
  }
  return artifacts;
}

List<ScreenshotArtifact> _collectVisualArtifacts(
  String visualJsonContent, {
  required Directory outputDir,
  required List<String> warnings,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(visualJsonContent);
  } on FormatException catch (error) {
    warnings.add('实机截图结果不是合法 JSON：$error');
    return const <ScreenshotArtifact>[];
  }
  final entries = decoded is List
      ? decoded.map(_asMap).whereType<Map<String, Object?>>().toList()
      : <Map<String, Object?>>[if (_asMap(decoded) != null) _asMap(decoded)!];
  final artifacts = <ScreenshotArtifact>[];
  final usedNames = <String>{};
  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final region = _asString(entry['region']) ?? 'region-$i';
    final actualPath = _asString(entry['actual']) ?? _asString(entry['path']);
    final diffPath = _asString(entry['diffPath']);
    final baseName = _safeFileName(region, usedNames);
    String? reportActual;
    if (actualPath != null && File(actualPath).existsSync()) {
      final target = File(
        _joinPath(outputDir.path, 'screenshots/visual/$baseName.png'),
      );
      try {
        target.parent.createSync(recursive: true);
        File(actualPath).copySync(target.path);
        reportActual = 'screenshots/visual/$baseName.png';
      } on FileSystemException catch (error) {
        warnings.add('复制实机截图失败：$actualPath（$error）');
      }
    } else if (actualPath != null) {
      warnings.add('实机截图文件不存在：$actualPath');
    }
    String? reportDiff;
    if (diffPath != null && diffPath.trim().isNotEmpty) {
      if (File(diffPath).existsSync()) {
        final target = File(
          _joinPath(outputDir.path, 'screenshots/visual/$baseName-diff.png'),
        );
        try {
          target.parent.createSync(recursive: true);
          File(diffPath).copySync(target.path);
          reportDiff = 'screenshots/visual/$baseName-diff.png';
        } on FileSystemException catch (error) {
          warnings.add('复制实机差异图失败：$diffPath（$error）');
        }
      } else {
        warnings.add('实机差异图文件不存在：$diffPath');
      }
    }
    artifacts.add(
      ScreenshotArtifact(
        label: region,
        reportRelativePath: reportActual ?? '',
        sourcePath: actualPath ?? '',
        diffReportRelativePath: reportDiff,
        baseline: _asString(entry['baseline']),
        isVisual: true,
        matched: entry['matched'] is bool ? entry['matched'] as bool : null,
        skipped: entry['skipped'] == true,
        reason: _asString(entry['reason']) ?? '',
        diffPixels: _asInt(entry['diffPixels']),
        diffRatio: _asDouble(entry['diffRatio']),
      ),
    );
  }
  return artifacts;
}

String _safeFileName(String raw, Set<String> used) {
  final sanitized = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  var candidate = sanitized.isEmpty ? 'region' : sanitized;
  var index = 2;
  while (!used.add(candidate)) {
    candidate = '${sanitized.isEmpty ? 'region' : sanitized}-$index';
    index++;
  }
  return candidate;
}

String renderJunitXml(TestReportData data) {
  final out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<testsuites tests="${data.totalCount}" '
      'failures="${data.failureCount}" errors="${data.errorCount}" '
      'skipped="${data.skippedCount}" '
      'time="${_seconds(data.totalDurationMs)}">',
    );
  final grouped = data.suites;
  for (final entry in grouped.entries) {
    final tests = entry.value;
    final failures = tests.where((c) => c.status == 'failure').length;
    final errors = tests.where((c) => c.isError).length;
    final skipped = tests.where((c) => c.isSkipped).length;
    final durationMs = tests.fold<int>(0, (sum, c) => sum + c.durationMs);
    out.writeln(
      '  <testsuite name="${_xmlAttr(entry.key)}" tests="${tests.length}" '
      'failures="$failures" errors="$errors" skipped="$skipped" '
      'time="${_seconds(durationMs)}">',
    );
    for (final testCase in tests) {
      out.write(
        '    <testcase classname="${_xmlAttr(entry.key)}" '
        'name="${_xmlAttr(testCase.name)}" '
        'time="${_seconds(testCase.durationMs)}"',
      );
      final hasChild =
          testCase.isFailure ||
          testCase.isSkipped ||
          testCase.output.trim().isNotEmpty;
      if (!hasChild) {
        out.writeln(' />');
        continue;
      }
      out.writeln('>');
      if (testCase.isSkipped) {
        out.writeln('      <skipped />');
      } else if (testCase.isFailure) {
        final tag = testCase.isError ? 'error' : 'failure';
        final message = testCase.message ?? testCase.status;
        final body = <String>[
          if (testCase.stackTrace != null) testCase.stackTrace!,
        ].join('\n');
        out.writeln(
          '      <$tag message="${_xmlAttr(message)}" '
          'type="${_xmlAttr(testCase.status)}">'
          '${_xmlText(body.isEmpty ? message : body)}</$tag>',
        );
      }
      if (testCase.output.trim().isNotEmpty) {
        out.writeln(
          '      <system-out>${_xmlText(testCase.output)}</system-out>',
        );
      }
      out.writeln('    </testcase>');
    }
    out.writeln('  </testsuite>');
  }
  out.writeln('</testsuites>');
  return out.toString();
}

String renderHtml(TestReportData data) {
  final css = '''
:root { color-scheme: light dark; }
* { box-sizing: border-box; }
body { margin: 0; font-family: "Segoe UI", "Microsoft YaHei", sans-serif; background: #f5f6f8; color: #1f2328; }
@media (prefers-color-scheme: dark) { body { background: #16181d; color: #e6e8ec; } .card, table { background: #1f2329; } th { background: #262b33; } tr:hover { background: #2a3038; } a { color: #6cb6ff; } code { background: #2b313a; } }
header { padding: 24px 32px 8px; }
h1 { margin: 0 0 4px; font-size: 22px; }
h2 { font-size: 17px; margin: 28px 0 12px; }
.wrap { padding: 0 32px 40px; max-width: 1400px; }
.meta { opacity: .72; font-size: 13px; }
.stats { display: flex; gap: 12px; flex-wrap: wrap; margin-top: 16px; }
.stat { background: #fff; border: 1px solid #d8dee4; border-radius: 8px; padding: 10px 16px; min-width: 108px; }
.stat .v { font-size: 22px; font-weight: 600; }
.stat .k { font-size: 12px; opacity: .72; }
.card, table { background: #fff; border: 1px solid #d8dee4; border-radius: 8px; }
.banner { padding: 12px 16px; border-radius: 8px; font-weight: 600; margin-top: 16px; }
.banner.ok { background: #dafbe1; color: #116329; border: 1px solid #7ee787; }
.banner.fail { background: #ffebe9; color: #a40e26; border: 1px solid #ff8182; }
@media (prefers-color-scheme: dark) { .banner.ok { background: #12351c; color: #7ee787; border-color: #2ea043; } .banner.fail { background: #3b1518; color: #ff8182; border-color: #f85149; } }
table { width: 100%; border-collapse: collapse; overflow: hidden; font-size: 13px; }
th, td { text-align: left; padding: 8px 10px; border-bottom: 1px solid #d8dee4; vertical-align: top; }
th { font-weight: 600; background: #f0f2f5; }
@media (prefers-color-scheme: dark) { th, td { border-color: #30363d; } }
.badge { display: inline-block; padding: 1px 7px; border-radius: 999px; font-size: 12px; }
.badge.success { background: #dafbe1; color: #116329; }
.badge.failure, .badge.error { background: #ffebe9; color: #a40e26; }
.badge.skipped { background: #fff8c5; color: #6f4e00; }
@media (prefers-color-scheme: dark) { .badge.success { background: #12351c; color: #7ee787; } .badge.failure, .badge.error { background: #3b1518; color: #ff8182; } .badge.skipped { background: #3a2f10; color: #e3b341; } }
.failure { padding: 14px 16px; margin-bottom: 10px; }
.failure h3 { margin: 0 0 6px; font-size: 14px; }
pre { margin: 8px 0 0; padding: 10px 12px; border-radius: 6px; overflow-x: auto; font-size: 12px; line-height: 1.5; background: #f0f2f5; }
@media (prefers-color-scheme: dark) { pre { background: #2b313a; } }
.gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: 14px; }
figure { margin: 0; background: #fff; border: 1px solid #d8dee4; border-radius: 8px; padding: 10px; }
@media (prefers-color-scheme: dark) { figure { background: #1f2329; border-color: #30363d; } }
figure img { display: block; width: 100%; height: auto; border-radius: 4px; border: 1px solid #d8dee4; }
figcaption { margin-top: 8px; font-size: 12px; line-height: 1.5; word-break: break-all; }
.links { margin-top: 10px; font-size: 13px; }
a { color: #0969da; text-decoration: none; }
a:hover { text-decoration: underline; }
code { padding: 1px 4px; border-radius: 4px; background: #f0f2f5; font-size: 12px; }
''';
  final out = StringBuffer()
    ..writeln('<!DOCTYPE html>')
    ..writeln('<html lang="zh-CN">')
    ..writeln('<head><meta charset="utf-8" />')
    ..writeln(
      '<meta name="viewport" content="width=device-width, initial-scale=1" />',
    )
    ..writeln('<title>LGroup 桌面主终端测试报告</title>')
    ..writeln('<style>$css</style></head><body>')
    ..writeln('<header><h1>LGroup 桌面主终端测试报告</h1>')
    ..writeln(
      '<div class="meta">生成时间：${_htmlEscape(data.generatedAt.toLocal().toString())}'
      ' · 耗时 ${_formatDuration(data.totalDurationMs)}'
      ' · 可选：<a href="junit.xml">JUnit XML</a> / '
      '<a href="summary.json">summary.json</a></div>',
    )
    ..writeln('<div class="stats">')
    ..writeln(
      _statCard('total', data.totalCount) +
          _statCard('passed', data.passedCount) +
          _statCard('failed', data.failedCount) +
          _statCard('skipped', data.skippedCount),
    )
    ..writeln('</div>');
  if (data.success) {
    out.writeln('<div class="banner ok">全部用例通过</div>');
  } else {
    final reason = data.failedCount > 0
        ? '${data.failedCount} 条用例失败'
        : '测试运行未报告成功（done.success=false）';
    out.writeln('<div class="banner fail">测试未通过：$reason</div>');
  }
  out.writeln('</header><div class="wrap">');
  final failures = data.failures;
  if (failures.isNotEmpty) {
    out.writeln('<h2>失败用例（${failures.length}）</h2>');
    for (final testCase in failures) {
      out.writeln('<div class="card failure">');
      out.writeln(
        '<h3><span class="badge ${_htmlEscape(testCase.status)}">'
        '${_htmlEscape(testCase.status)}</span> '
        '${_htmlEscape(testCase.name)}</h3>',
      );
      out.writeln('<div class="meta">${_htmlEscape(testCase.suite)}</div>');
      if (testCase.message != null) {
        out.writeln('<pre>${_htmlEscape(testCase.message!)}</pre>');
      }
      if (testCase.stackTrace != null) {
        out.writeln('<pre>${_htmlEscape(testCase.stackTrace!)}</pre>');
      }
      out.writeln('</div>');
    }
  }
  final screenshots = <ScreenshotArtifact>[
    ...data.goldenArtifacts,
    ...data.visualArtifacts,
  ];
  if (screenshots.isNotEmpty) {
    out.writeln('<h2>截图产物（${screenshots.length}）</h2>');
    out.writeln('<div class="gallery">');
    for (final artifact in screenshots) {
      out.writeln('<figure>');
      if (artifact.reportRelativePath.isNotEmpty) {
        out.writeln(
          '<a href="${_htmlEscape(artifact.reportRelativePath)}">'
          '<img src="${_htmlEscape(artifact.reportRelativePath)}" '
          'alt="${_htmlEscape(artifact.label)}" loading="lazy" /></a>',
        );
      }
      out.writeln('<figcaption>');
      out.writeln('<strong>${_htmlEscape(artifact.label)}</strong><br />');
      if (artifact.isVisual) {
        final status = artifact.skipped
            ? '跳过'
            : artifact.matched == true
            ? '匹配'
            : artifact.matched == false
            ? '存在差异'
            : '已采集';
        out.writeln('实机截图：${_htmlEscape(status)}');
        if (artifact.diffPixels != null) {
          out.writeln(' · 差异像素 ${artifact.diffPixels}');
        }
        if (artifact.diffRatio != null) {
          final percent = (artifact.diffRatio! * 100).toStringAsFixed(3);
          out.writeln('（$percent%）');
        }
        if (artifact.reason.isNotEmpty) {
          out.writeln('<br />${_htmlEscape(artifact.reason)}');
        }
      } else {
        out.writeln('golden 失败截图');
      }
      if (artifact.diffReportRelativePath != null) {
        out.writeln(
          '<br /><a href="${_htmlEscape(artifact.diffReportRelativePath!)}">'
          '查看差异图</a>',
        );
      }
      out.writeln('</figcaption></figure>');
    }
    out.writeln('</div>');
  }
  out.writeln('<h2>用例列表</h2>');
  for (final entry in data.suites.entries) {
    final tests = entry.value;
    final pass = tests.where((c) => c.status == 'success').length;
    out.writeln(
      '<h3>${_htmlEscape(entry.key)} '
      '<span class="meta">（$pass/${tests.length} 通过）</span></h3>',
    );
    out.writeln(
      '<table><thead><tr><th>结果</th><th>用例</th><th>耗时</th></tr></thead>'
      '<tbody>',
    );
    for (final testCase in tests) {
      out.writeln(
        '<tr><td><span class="badge ${_htmlEscape(testCase.status)}">'
        '${_htmlEscape(testCase.status)}</span></td>'
        '<td>${_htmlEscape(testCase.name)}'
        '${testCase.message == null ? '' : '<pre>${_htmlEscape(testCase.message!)}</pre>'}'
        '</td><td>${_formatDuration(testCase.durationMs)}</td></tr>',
      );
    }
    out.writeln('</tbody></table>');
  }
  if (data.warnings.isNotEmpty) {
    out.writeln('<h2>告警</h2><div class="card failure"><pre>');
    for (final warning in data.warnings) {
      out.writeln(_htmlEscape(warning));
    }
    out.writeln('</pre></div>');
  }
  out.writeln('</div></body></html>');
  return out.toString();
}

String _statCard(String label, int value) {
  return '<div class="stat"><div class="v">$value</div>'
      '<div class="k">$label</div></div>';
}

String renderSummaryJson(TestReportData data) {
  final payload = <String, Object?>{
    'success': data.success,
    'total': data.totalCount,
    'passed': data.passedCount,
    'failed': data.failedCount,
    'errors': data.errorCount,
    'skipped': data.skippedCount,
    'durationMs': data.totalDurationMs,
    'generatedAt': data.generatedAt.toIso8601String(),
    'warnings': data.warnings,
    'failedCases': data.failures
        .map(
          (testCase) => <String, Object?>{
            'suite': testCase.suite,
            'name': testCase.name,
            'status': testCase.status,
            'message': testCase.message,
          },
        )
        .toList(),
    'screenshots': <Map<String, Object?>>[
      ...data.goldenArtifacts.map(_artifactJson),
      ...data.visualArtifacts.map(_artifactJson),
    ],
  };
  return '${const JsonEncoder.withIndent('  ').convert(payload)}\n';
}

Map<String, Object?> _artifactJson(ScreenshotArtifact artifact) {
  return <String, Object?>{
    'label': artifact.label,
    'path': artifact.reportRelativePath,
    'diffPath': artifact.diffReportRelativePath,
    'visual': artifact.isVisual,
    'matched': artifact.matched,
    'skipped': artifact.skipped,
    'reason': artifact.reason,
    'diffPixels': artifact.diffPixels,
    'diffRatio': artifact.diffRatio,
  };
}

String renderSummaryMarkdown(TestReportData data) {
  final out = StringBuffer()
    ..writeln('## LGroup 桌面主终端测试报告')
    ..writeln()
    ..writeln('- 结果：${data.success ? '通过' : '未通过'}')
    ..writeln(
      '- 用例：共 ${data.totalCount}，通过 ${data.passedCount}，'
      '失败 ${data.failedCount}，跳过 ${data.skippedCount}',
    )
    ..writeln('- 耗时：${_formatDuration(data.totalDurationMs)}')
    ..writeln(
      '- 截图：golden 失败图 ${data.goldenArtifacts.length} 张，'
      '实机截图 ${data.visualArtifacts.length} 张',
    )
    ..writeln(
      '- 报告：artifact 中的 `build/test_reports/index.html`'
      '（同目录含 `junit.xml`、`summary.json`、`screenshots/`）',
    )
    ..writeln();
  final failures = data.failures;
  if (failures.isNotEmpty) {
    out.writeln('### 失败用例');
    out.writeln();
    final limit = failures.length > 30 ? 30 : failures.length;
    for (var i = 0; i < limit; i++) {
      final testCase = failures[i];
      final message = (testCase.message ?? '').replaceAll(RegExp(r'\s+'), ' ');
      final short = message.length > 220
          ? '${message.substring(0, 220)}…'
          : message;
      out.writeln(
        '- `${testCase.suite}` › ${testCase.name}'
        '${short.isEmpty ? '' : '：$short'}',
      );
    }
    if (failures.length > limit) {
      out.writeln('- 另有 ${failures.length - limit} 条失败，详见 HTML 报告');
    }
    out.writeln();
  }
  final visual = data.visualArtifacts;
  if (visual.isNotEmpty) {
    out.writeln('### 实机截图冒烟');
    out.writeln();
    for (final artifact in visual) {
      final status = artifact.skipped
          ? '跳过（${artifact.reason.isEmpty ? 'skipped' : artifact.reason}）'
          : artifact.matched == true
          ? '匹配'
          : artifact.matched == false
          ? '存在差异'
          : '已采集';
      final details = <String>[
        '区域 `${artifact.label}`',
        status,
        if (artifact.diffPixels != null) '差异像素 ${artifact.diffPixels}',
        if (artifact.diffRatio != null)
          '占比 ${(artifact.diffRatio! * 100).toStringAsFixed(3)}%',
      ];
      out.writeln('- ${details.join('，')}');
    }
    out.writeln();
  }
  if (data.warnings.isNotEmpty) {
    out.writeln('### 告警');
    out.writeln();
    for (final warning in data.warnings) {
      out.writeln('- $warning');
    }
    out.writeln();
  }
  return out.toString();
}

String renderConsoleSummary(TestReportData data, Directory outputDir) {
  final out = StringBuffer()
    ..writeln(
      '测试结果：${data.success ? '通过' : '未通过'} '
      '（共 ${data.totalCount}，通过 ${data.passedCount}，'
      '失败 ${data.failedCount}，跳过 ${data.skippedCount}，'
      '耗时 ${_formatDuration(data.totalDurationMs)}）',
    )
    ..writeln(
      'HTML 报告：${File(_joinPath(outputDir.path, 'index.html')).absolute.path}',
    )
    ..writeln(
      'JUnit XML：${File(_joinPath(outputDir.path, 'junit.xml')).absolute.path}',
    );
  if (data.goldenArtifacts.isNotEmpty || data.visualArtifacts.isNotEmpty) {
    out.writeln(
      '截图产物：golden ${data.goldenArtifacts.length} 张，'
      '实机 ${data.visualArtifacts.length} 张',
    );
  }
  return out.toString().trimRight();
}

String _joinPath(String root, String relative) {
  final separator = Platform.pathSeparator;
  final normalized = relative.replaceAll('/', separator);
  if (root.endsWith(separator)) {
    return '$root$normalized';
  }
  return '$root$separator$normalized';
}

String _relativePath(Directory root, File file) {
  final rootPath = root.absolute.path;
  final normalizedRoot = rootPath.endsWith(Platform.pathSeparator)
      ? rootPath
      : '$rootPath${Platform.pathSeparator}';
  final absolute = file.absolute.path;
  final relative = absolute.startsWith(normalizedRoot)
      ? absolute.substring(normalizedRoot.length)
      : absolute;
  return relative.replaceAll('\\', '/');
}

String _formatDuration(int milliseconds) {
  if (milliseconds < 1000) {
    return '${milliseconds}ms';
  }
  final seconds = milliseconds / 1000;
  if (seconds < 60) {
    return '${seconds.toStringAsFixed(2)}s';
  }
  final minutes = seconds ~/ 60;
  final remain = seconds - minutes * 60;
  return '${minutes}m ${remain.toStringAsFixed(1)}s';
}

String _seconds(int milliseconds) {
  return (milliseconds / 1000).toStringAsFixed(3);
}

String _htmlEscape(String value) {
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');
}

String _xmlAttr(String value) {
  return _stripInvalidXml(_htmlEscape(value)).replaceAll('\n', '&#10;');
}

String _xmlText(String value) {
  return _stripInvalidXml(value)
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

String _stripInvalidXml(String value) {
  return value.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');
}

Map<String, Object?>? _asMap(Object? value) {
  if (value is Map) {
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is String) {
        result[key] = entry.value;
      }
    }
    return result;
  }
  return null;
}

String? _asString(Object? value) {
  if (value is String) {
    return value;
  }
  if (value == null) {
    return null;
  }
  return value.toString();
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is double) {
    return value.round();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

double? _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}
