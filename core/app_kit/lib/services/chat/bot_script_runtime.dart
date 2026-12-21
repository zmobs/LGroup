import 'dart:async';
import 'dart:convert';

import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../../core/app_logger.dart';

/// 远程机器人的只读脚本沙箱。
///
/// 让模型现场写一小段 JavaScript，把多个只读能力组合成一次查询（例如
/// 「查设备信息 + 工程列表 + Git 状态后汇总」）。安全边界：
///
/// - `JsWebApis.none()`：没有 `fetch`、timers 等 Web API；
/// - 宿主能力只有 `app.call(op, args)`，`op` 必须是调用方传入的白名单，
///   且白名单里只会有只读动作；
/// - 不暴露文件、进程、网络和写操作；每次执行新建引擎，执行完立即释放。
class BotScriptRuntime {
  BotScriptRuntime({
    required this.ops,
    this.timeout = const Duration(seconds: 5),
    this.memoryLimit = 24 * 1024 * 1024,
    this.maxOutputChars = 8000,
  });

  /// 能力 id → 只读执行器；执行器返回 JSON 字符串或纯文本。
  final Map<String, Future<String> Function(Map<String, dynamic> args)> ops;

  /// 单次脚本执行预算，避免模型写出死循环。
  final Duration timeout;

  final int memoryLimit;

  /// 回传给模型的文本上限，防止脚本把整份数据倒回终端聊天室。
  final int maxOutputChars;

  /// 运行一段脚本；失败以「错误：…」文本返回，不抛给调用方。
  Future<String> run(String source) async {
    final script = source.trim();
    if (script.isEmpty) {
      return '错误：script 不能为空';
    }
    final runtime = getJavascriptRuntime(
      timeout: timeout.inMilliseconds,
      memoryLimit: memoryLimit,
      webApis: const JsWebApis.none(),
    );
    try {
      runtime.onMessage('app', (Object? args) => _dispatch(args));
      final prelude = runtime.evaluate(_prelude);
      if (prelude.isError) {
        return '错误：脚本沙箱初始化失败：${prelude.stringResult}';
      }
      final evaluated = runtime.evaluate('(async () => {\n$script\n})()');
      if (evaluated.isError) {
        return '错误：脚本语法错误：${evaluated.stringResult}';
      }
      final resolved = await runtime.handlePromise(evaluated, timeout: timeout);
      final text = resolved.isError
          ? '错误：${resolved.stringResult}'
          : _describe(resolved.rawResult, resolved.stringResult);
      return _truncate(text);
    } on TimeoutException {
      return '错误：脚本执行超时（${timeout.inSeconds} 秒）';
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'RemoteBot',
        '只读脚本执行失败',
        error: error,
        stackTrace: stackTrace,
      );
      return '错误：脚本执行失败：$error';
    } finally {
      try {
        runtime.dispose();
      } catch (_) {
        // 释放失败不能掩盖脚本本身的结果。
      }
    }
  }

  /// 处理脚本里的 `app.call(op, args)`。
  Future<Object?> _dispatch(Object? payload) async {
    try {
      final decoded = payload is String ? jsonDecode(payload) : payload;
      if (decoded is! Map) {
        return _error('参数格式错误');
      }
      final op = (decoded['op'] as String? ?? '').trim();
      final executor = ops[op];
      if (executor == null) {
        return _error('不可用的只读能力：$op');
      }
      final rawArgs = decoded['args'];
      final args = rawArgs is Map
          ? Map<String, dynamic>.from(rawArgs)
          : <String, dynamic>{};
      final result = await executor(args);
      return _wrap(result);
    } catch (error) {
      return _error('$error');
    }
  }

  /// 成功统一包成 `{ok: true, data: …}`，失败包成 `{ok: false, error: …}`，
  /// 脚本里判断一次 `r.ok` 就能区分。
  static String _wrap(String raw) {
    final text = raw.trim();
    if (text.startsWith('错误')) {
      return _error(text);
    }
    try {
      return jsonEncode(<String, dynamic>{
        'ok': true,
        'data': jsonDecode(text),
      });
    } catch (_) {
      return jsonEncode(<String, dynamic>{'ok': true, 'data': text});
    }
  }

  static String _error(String message) =>
      jsonEncode(<String, dynamic>{'ok': false, 'error': message});

  /// 返回对象/数组时用 JSON 文本，避免 Dart Map 的 toString 混进结果。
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

  String _truncate(String text) {
    if (text.length <= maxOutputChars) {
      return text;
    }
    return '${text.substring(0, maxOutputChars)}…（已截断）';
  }

  /// 注入到沙箱的 `app.call`：
  /// 成功返回 `{ok:true,data}`，失败返回 `{ok:false,error}`。
  static const String _prelude = r'''
(function () {
  globalThis.app = Object.freeze({
    call: async function (op, args) {
      var raw = await sendMessage(
        'app',
        JSON.stringify({ op: String(op), args: args || {} })
      );
      try {
        return JSON.parse(raw);
      } catch (e) {
        return { ok: false, error: String(raw) };
      }
    }
  });
})();
''';
}
