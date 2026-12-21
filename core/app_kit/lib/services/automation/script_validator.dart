import 'dart:async';

import 'package:flutter_qjs_next/flutter_qjs.dart';

/// 一次脚本语法校验的结果。
class ScriptValidationResult {
  const ScriptValidationResult.ok() : error = null;

  const ScriptValidationResult.invalid(this.error);

  /// 为空表示语法通过。
  final String? error;

  bool get isValid => error == null;
}

/// 把任务脚本包进 async 函数体，只编译不执行。
///
/// 这样可以在保存前发现 `return` 写在顶层、括号不匹配、非法 token 等问题，
/// 又不会触发脚本里的网络请求或宿主能力。
class QuickJsScriptValidator {
  QuickJsScriptValidator({
    this.timeout = const Duration(seconds: 2),
    this.memoryLimit = 16 * 1024 * 1024,
    this.maxScriptLength = 12000,
  }) {
    _runtime = getJavascriptRuntime(
      timeout: timeout.inMilliseconds,
      memoryLimit: memoryLimit,
      webApis: const JsWebApis.none(),
    );
  }

  final Duration timeout;
  final int memoryLimit;
  final int maxScriptLength;

  late final JavascriptRuntime _runtime;

  Future<ScriptValidationResult> validate(String script) async {
    final text = script.trim();
    if (text.isEmpty) {
      return const ScriptValidationResult.invalid('脚本不能为空');
    }
    if (text.length > maxScriptLength) {
      return ScriptValidationResult.invalid('脚本超过 $maxScriptLength 个字符，无法保存');
    }
    try {
      _runtime.compile('(async () => {\n$text\n})();', '<automation-task>');
      return const ScriptValidationResult.ok();
    } catch (error) {
      return ScriptValidationResult.invalid(_shorten('$error'));
    }
  }

  void dispose() {
    _runtime.dispose();
  }

  static String _shorten(String value) {
    final singleLine = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return singleLine.length <= 400
        ? singleLine
        : '${singleLine.substring(0, 400)}…';
  }
}

/// UI 默认使用的校验入口：每次校验创建并释放一个轻量引擎。
Future<ScriptValidationResult> validateAutomationScript(String script) async {
  QuickJsScriptValidator? validator;
  try {
    validator = QuickJsScriptValidator();
    return await validator.validate(script);
  } catch (error) {
    return ScriptValidationResult.invalid('无法加载 QuickJS 语法检查：$error');
  } finally {
    validator?.dispose();
  }
}
