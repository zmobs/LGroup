import 'dart:async';
import 'dart:convert';

import 'package:flutter_qjs_next/flutter_qjs.dart';

import 'task_api.dart';

/// 一次脚本执行的结果。
class AutomationRunResult {
  const AutomationRunResult({
    required this.text,
    this.value,
    this.isError = false,
  });

  /// 给任务中心展示的文本。
  final String text;

  /// 脚本的返回值；仅用于调用方进一步处理。
  final Object? value;

  final bool isError;
}

/// 动态脚本引擎抽象：真实实现走 QuickJS，测试里可以注入假引擎。
abstract class AutomationEngine {
  Future<AutomationRunResult> run(String source, {Duration? timeout});

  void dispose();
}

/// QuickJS 实现：一个引擎只服务一次任务执行。
///
/// 使用 `JsWebApis.none()`，脚本没有 `fetch`、timers 等 Web API；所有宿主
/// 能力只能通过 `app.*` 走 [TaskApiHost]，这样网络、权限和限制只有一个入口。
class QuickJsAutomationEngine implements AutomationEngine {
  QuickJsAutomationEngine({
    required this.api,
    this.timeout = const Duration(seconds: 10),
    this.memoryLimit = 32 * 1024 * 1024,
  }) {
    _runtime = getJavascriptRuntime(
      timeout: timeout.inMilliseconds,
      memoryLimit: memoryLimit,
      webApis: const JsWebApis.none(),
    );
    _install();
  }

  final TaskApiHost api;
  final Duration timeout;
  final int memoryLimit;

  late final JavascriptRuntime _runtime;
  bool _dirty = false;

  void _install() {
    _runtime.onMessage('app', (Object? args) async => api.dispatch(args));
    final prelude = _runtime.evaluate(automationPrelude);
    if (prelude.isError) {
      throw StateError('自动化 prelude 注入失败：${prelude.stringResult}');
    }
  }

  @override
  Future<AutomationRunResult> run(String source, {Duration? timeout}) async {
    // 同一个引擎连续执行多个任务时清掉上一个任务的 globalThis，
    // 避免 const / 全局变量互相污染。
    if (_dirty) {
      _runtime.softReset();
      _install();
    }
    _dirty = true;

    final evaluated = _runtime.evaluate('(async () => {\n$source\n})()');
    if (evaluated.isError) {
      return AutomationRunResult(text: evaluated.stringResult, isError: true);
    }

    try {
      final resolved = await _runtime.handlePromise(
        evaluated,
        timeout: timeout ?? this.timeout,
      );
      final Object? value = resolved.rawResult;
      return AutomationRunResult(
        text: _describe(value, resolved.stringResult),
        value: value,
        isError: resolved.isError,
      );
    } on TimeoutException {
      return const AutomationRunResult(text: '任务执行超时', isError: true);
    }
  }

  /// 返回对象/数组时用 JSON 文本写任务记录，避免 `{value: 2}` 这种 Dart
  /// Map 的 toString 混进界面。
  static String _describe(Object? value, String fallback) {
    if (value is Map || value is List) {
      try {
        return jsonEncode(value);
      } catch (_) {
        return fallback;
      }
    }
    return fallback;
  }

  @override
  void dispose() {
    _runtime.dispose();
  }
}

/// 注入到自动化引擎的 `app.*` 前置脚本。
///
/// 所有能力调用都通过 `sendMessage('app', ...)` 交给 Dart；宿主返回 Future
/// 时 JS 侧得到 Promise，因此脚本里统一写 `await app.http.get(...)`。
const String automationPrelude = r'''
(function () {
  var call = function (op, args) {
    return sendMessage('app', JSON.stringify({ op: op, args: args || {} }));
  };
  var joinArgs = function (args) {
    var parts = [];
    for (var i = 0; i < args.length; i++) {
      parts.push(typeof args[i] === 'string' ? args[i] : JSON.stringify(args[i]));
    }
    return parts.join(' ');
  };

  var http = Object.freeze({
    get: function (url, options) {
      return call('http.get', Object.assign({ url: url }, options || {}));
    }
  });
  var storage = Object.freeze({
    get: function (key) {
      return call('storage.get', { key: key });
    },
    set: function (key, value) {
      return call('storage.set', { key: key, value: String(value) });
    }
  });
  var diary = Object.freeze({
    read: function (from, to) {
      return call('diary.read', { from: from, to: to });
    }
  });
  var tasks = Object.freeze({
    list: function (limit) {
      return call('tasks.list', { limit: limit });
    }
  });

  globalThis.app = Object.freeze({
    http: http,
    storage: storage,
    diary: diary,
    tasks: tasks,
    notify: function (title, body) {
      return call('notify', { title: title, body: body });
    },
    log: function (level, message) {
      return call('log', { level: level, message: message });
    }
  });

  globalThis.console = Object.freeze({
    log: function () { return call('log', { level: 'info', message: joinArgs(arguments) }); },
    info: function () { return call('log', { level: 'info', message: joinArgs(arguments) }); },
    warn: function () { return call('log', { level: 'warn', message: joinArgs(arguments) }); },
    error: function () { return call('log', { level: 'error', message: joinArgs(arguments) }); },
    debug: function () { return call('log', { level: 'debug', message: joinArgs(arguments) }); }
  });
})();
''';
