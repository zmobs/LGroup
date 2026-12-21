import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../../data/app_config.dart';
import 'js_console_prelude.dart';

enum JsConsoleLineKind { input, output, error, notice }

/// 控制台里的一行记录。
class JsConsoleLine {
  const JsConsoleLine(this.kind, this.text, {this.isContinuation = false});

  final JsConsoleLineKind kind;
  final String text;
  final bool isContinuation;
}

/// 一次求值的结果。
class JsRunResult {
  const JsRunResult(this.text, {this.isError = false});

  final String text;
  final bool isError;
}

/// 求值引擎抽象：真实实现走 QuickJS，测试里可以注入假的实现。
abstract class JsConsoleEngine {
  JsRunResult evaluate(String source);

  /// 取走本次执行期间 `console.*` 产生的输出，顺序与调用顺序一致。
  List<JsConsoleLine> takeConsoleOutput();

  void dispose();
}

/// QuickJS 实现：一个常驻 runtime，变量和函数在命令之间保留。
class QuickJsConsoleEngine implements JsConsoleEngine {
  QuickJsConsoleEngine({
    this.timeout = const Duration(seconds: 3),
    this.memoryLimit = 64 * 1024 * 1024,
  }) {
    _runtime = getJavascriptRuntime(
      timeout: timeout.inMilliseconds,
      memoryLimit: memoryLimit,
    );
    _runtime.onMessage('console', _handleConsoleMessage);
    _runtime.evaluate(jsConsolePrelude);
  }

  final Duration timeout;
  final int memoryLimit;

  late final JavascriptRuntime _runtime;
  final List<JsConsoleLine> _consoleOutput = [];

  void _handleConsoleMessage(dynamic args) {
    try {
      // 插件会把 sendMessage 的 JSON 字符串解码成 Map 传回来，两种形式都兼容。
      final decoded = args is Map ? args : jsonDecode('$args');
      if (decoded is! Map) {
        return;
      }
      final level = decoded['level'];
      final text = decoded['text'];
      if (text is! String) {
        return;
      }
      _consoleOutput.add(
        JsConsoleLine(
          level == 'error' || level == 'warn'
              ? JsConsoleLineKind.error
              : JsConsoleLineKind.output,
          text,
        ),
      );
    } catch (_) {
      // 通道数据异常时忽略，不能因为日志打断求值。
    }
  }

  @override
  JsRunResult evaluate(String source) {
    final result = _runtime.evaluate(source);
    return JsRunResult(result.stringResult, isError: result.isError);
  }

  @override
  List<JsConsoleLine> takeConsoleOutput() {
    if (_consoleOutput.isEmpty) {
      return const [];
    }
    final lines = List<JsConsoleLine>.from(_consoleOutput);
    _consoleOutput.clear();
    return lines;
  }

  @override
  void dispose() {
    _runtime.dispose();
  }
}

/// JS 命令行会话：负责求值、续行判断、历史记录和输出缓冲。
class JsConsoleService extends ChangeNotifier {
  JsConsoleService({
    AppConfig? config,
    JsConsoleEngine Function()? engineFactory,
    this.maxHistory = 200,
  }) : _config = config ?? AppConfig.instance,
       _engineFactory = engineFactory ?? QuickJsConsoleEngine.new;

  final AppConfig _config;
  final JsConsoleEngine Function() _engineFactory;
  final int maxHistory;

  final List<JsConsoleLine> _lines = [];
  final List<String> _history = [];
  final List<String> _pendingLines = [];

  JsConsoleEngine? _engine;
  String? _engineError;
  bool _historyLoaded = false;
  Future<void> _historyWrite = Future<void>.value();

  /// 历史落盘的最后一个任务，测试里可以等待它完成。
  @visibleForTesting
  Future<void> get historyWrite => _historyWrite;

  List<JsConsoleLine> get lines => List.unmodifiable(_lines);

  List<String> get history => List.unmodifiable(_history);

  bool get isContinuation => _pendingLines.isNotEmpty;

  String get prompt => isContinuation ? '...' : '>';

  /// 面板第一次打开时调用，读取上次的历史命令。
  Future<void> loadHistory() async {
    if (_historyLoaded) {
      return;
    }
    _historyLoaded = true;
    try {
      final stored = await _config.readConsoleHistory();
      if (stored.isNotEmpty && _history.isEmpty) {
        _history.addAll(stored);
        notifyListeners();
      }
    } catch (_) {
      // 历史读取失败不影响使用。
    }
  }

  /// 提交一行输入；返回后 [lines] 里会有新记录。
  void submit(String raw) {
    final input = raw.trimRight();
    final wasContinuation = isContinuation;

    if (!wasContinuation && input.trim().isEmpty) {
      return;
    }
    if (input.isNotEmpty) {
      _pendingLines.add(input);
    }

    final source = _pendingLines.join('\n');
    if (input.isNotEmpty && needsMoreInput(source)) {
      notifyListeners();
      return;
    }

    _pendingLines.clear();
    _execute(source, hadContinuation: wasContinuation);
    notifyListeners();
  }

  void clear() {
    if (_lines.isEmpty) {
      return;
    }
    _lines.clear();
    notifyListeners();
  }

  void resetSession() {
    _disposeEngine();
    _pendingLines.clear();
    _lines.add(const JsConsoleLine(JsConsoleLineKind.notice, '会话已重置'));
    notifyListeners();
  }

  void _execute(String source, {required bool hadContinuation}) {
    _lines.add(
      JsConsoleLine(
        JsConsoleLineKind.input,
        source,
        isContinuation: hadContinuation,
      ),
    );
    _remember(source);

    final engine = _ensureEngine();
    if (engine == null) {
      _lines.add(
        JsConsoleLine(
          JsConsoleLineKind.error,
          'JS 引擎不可用${_engineError == null ? '' : '：$_engineError'}',
        ),
      );
      return;
    }

    try {
      final isExpression = _isExpression(engine, source);
      final result = engine.evaluate(
        isExpression ? '__inspect(\n$source\n)' : source,
      );
      _lines.addAll(engine.takeConsoleOutput());
      if (result.isError) {
        _lines.add(JsConsoleLine(JsConsoleLineKind.error, result.text));
        return;
      }
      if (isExpression) {
        _lines.add(JsConsoleLine(JsConsoleLineKind.output, result.text));
      }
    } catch (error) {
      _lines.add(JsConsoleLine(JsConsoleLineKind.error, '执行失败：$error'));
    }
  }

  bool _isExpression(JsConsoleEngine engine, String source) {
    try {
      final probe = engine.evaluate('__isExpression(${jsonEncode(source)})');
      return !probe.isError && probe.text.trim() == 'true';
    } catch (_) {
      return false;
    }
  }

  JsConsoleEngine? _ensureEngine() {
    final existing = _engine;
    if (existing != null) {
      return existing;
    }
    if (_engineError != null) {
      return null;
    }
    try {
      _engine = _engineFactory();
      return _engine;
    } catch (error) {
      _engineError = '$error';
      return null;
    }
  }

  void _remember(String source) {
    if (source.trim().isEmpty) {
      return;
    }
    _history.remove(source);
    _history.add(source);
    if (_history.length > maxHistory) {
      _history.removeRange(0, _history.length - maxHistory);
    }
    _historyWrite = _historyWrite
        .then((_) => _config.writeConsoleHistory(_history))
        .catchError((Object _) {});
    unawaited(_historyWrite);
  }

  void _disposeEngine() {
    try {
      _engine?.dispose();
    } catch (_) {
      // 释放失败不阻塞重置。
    }
    _engine = null;
    _engineError = null;
  }

  @override
  void dispose() {
    _disposeEngine();
    super.dispose();
  }
}

/// 判断输入是否还没写完：括号、字符串、模板字符串、块注释未闭合时继续读下一行。
///
/// 只在 Dart 侧做轻量扫描，不追求完整的 JS 词法分析；判断不准时最坏结果是
/// 多敲一次空行，或提前把语法错误交给引擎报出来。
bool needsMoreInput(String source) {
  var parens = 0;
  var braces = 0;
  var brackets = 0;
  var inSingle = false;
  var inDouble = false;
  var inTemplate = false;
  var inLineComment = false;
  var inBlockComment = false;
  var escaped = false;

  for (var index = 0; index < source.length; index++) {
    final char = source[index];
    final next = index + 1 < source.length ? source[index + 1] : '';

    if (inLineComment) {
      if (char == '\n') {
        inLineComment = false;
      }
      continue;
    }
    if (inBlockComment) {
      if (char == '*' && next == '/') {
        inBlockComment = false;
        index++;
      }
      continue;
    }
    if (inSingle || inDouble || inTemplate) {
      if (escaped) {
        escaped = false;
      } else if (char == '\\') {
        escaped = true;
      } else if (inSingle && char == "'") {
        inSingle = false;
      } else if (inDouble && char == '"') {
        inDouble = false;
      } else if (inTemplate && char == '`') {
        inTemplate = false;
      }
      continue;
    }

    if (char == '/' && next == '/') {
      inLineComment = true;
      index++;
      continue;
    }
    if (char == '/' && next == '*') {
      inBlockComment = true;
      index++;
      continue;
    }
    if (char == "'") {
      inSingle = true;
      continue;
    }
    if (char == '"') {
      inDouble = true;
      continue;
    }
    if (char == '`') {
      inTemplate = true;
      continue;
    }
    if (char == '(') {
      parens++;
    } else if (char == ')') {
      parens--;
    } else if (char == '{') {
      braces++;
    } else if (char == '}') {
      braces--;
    } else if (char == '[') {
      brackets++;
    } else if (char == ']') {
      brackets--;
    }
  }

  return inSingle ||
      inDouble ||
      inTemplate ||
      inBlockComment ||
      parens > 0 ||
      braces > 0 ||
      brackets > 0;
}
