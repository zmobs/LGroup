import 'dart:convert';

import 'package:dobuilder_app_kit/services/js_console/js_console_service.dart';

/// 假引擎：不依赖 QuickJS，只用来测控制台的交互和状态流转。
///
/// 约定：`__isExpression(...)` 只要不是 const/let/if 开头就算表达式，
/// `__inspect(x)` 返回 `<<x>>`，`console.log` 会额外产生一行输出。
class FakeJsEngine implements JsConsoleEngine {
  final List<String> evaluated = [];
  final List<JsConsoleLine> _console = [];
  bool disposed = false;

  @override
  JsRunResult evaluate(String source) {
    evaluated.add(source);
    if (source.startsWith('__isExpression(')) {
      final literal = source.substring(
        '__isExpression('.length,
        source.length - 1,
      );
      final code = jsonDecode(literal) as String;
      final trimmed = code.trimLeft();
      final looksLikeExpression =
          !trimmed.startsWith('const ') &&
          !trimmed.startsWith('let ') &&
          !trimmed.startsWith('if ');
      return JsRunResult('$looksLikeExpression');
    }

    final isInspect = source.startsWith('__inspect(');
    final inner = isInspect
        ? source.substring('__inspect('.length, source.length - 1).trim()
        : source.trim();

    if (inner == 'bad') {
      return const JsRunResult('SyntaxError: bad', isError: true);
    }
    if (inner.contains('console.log(')) {
      _console.add(const JsConsoleLine(JsConsoleLineKind.output, 'hi'));
    }
    if (isInspect) {
      return JsRunResult('<<$inner>>');
    }
    return const JsRunResult('undefined');
  }

  @override
  List<JsConsoleLine> takeConsoleOutput() {
    final lines = List<JsConsoleLine>.from(_console);
    _console.clear();
    return lines;
  }

  @override
  void dispose() {
    disposed = true;
  }
}
