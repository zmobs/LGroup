import 'dart:io';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../../data/app_config.dart';
import '../js_console/js_console_service.dart';

/// JS 控制台插件（`com.dobuilder.js_console`）的宿主动作。
///
/// 运行时仍由宿主持有：插件页只负责渲染输出、输入框与按钮，求值、续行、
/// 历史落盘都在 [JsConsoleService] 里完成。按数据目录缓存会话，重新打开插件页
/// 时变量与输出仍在，数据目录切换后不会串到别的实例。
final Map<String, JsConsoleService> _services = <String, JsConsoleService>{};

JsConsoleEngine Function()? _engineFactoryOverride;

JsConsoleService _consoleFor(Directory dataDirectory) {
  final key = dataDirectory.absolute.path;
  return _services.putIfAbsent(
    key,
    () => JsConsoleService(
      config: AppConfig(rootDirectory: dataDirectory),
      engineFactory: _engineFactoryOverride ?? QuickJsConsoleEngine.new,
    ),
  );
}

/// 测试钩子：注入假的求值引擎并丢弃已有会话。
void setJsConsoleEngineFactoryForTest(JsConsoleEngine Function()? factory) {
  _engineFactoryOverride = factory;
  for (final service in _services.values) {
    service.dispose();
  }
  _services.clear();
}

Map<String, Object?> _consoleState(JsConsoleService service) {
  const int maxRenderedLines = 300;
  const int maxRenderedHistory = 50;
  final lines = service.lines;
  final lineStart = lines.length > maxRenderedLines
      ? lines.length - maxRenderedLines
      : 0;
  final renderedLines = <Map<String, Object?>>[];
  for (var index = lineStart; index < lines.length; index++) {
    final line = lines[index];
    final prefix = switch (line.kind) {
      JsConsoleLineKind.input => line.isContinuation ? '... ' : '> ',
      JsConsoleLineKind.output => '',
      JsConsoleLineKind.error => '! ',
      JsConsoleLineKind.notice => '· ',
    };
    final tone = switch (line.kind) {
      JsConsoleLineKind.input => 'primary',
      JsConsoleLineKind.error => 'error',
      _ => 'secondary',
    };
    renderedLines.add(<String, Object?>{
      'id': '$index',
      'text': '$prefix${line.text}',
      'tone': tone,
    });
  }
  final history = service.history;
  final historyStart = history.length > maxRenderedHistory
      ? history.length - maxRenderedHistory
      : 0;
  final renderedHistory = <Map<String, Object?>>[];
  for (var index = history.length - 1; index >= historyStart; index--) {
    final text = history[index];
    renderedHistory.add(<String, Object?>{
      'id': '$index',
      'text': text,
      'value': text,
    });
  }
  return <String, Object?>{
    'lines': renderedLines,
    'lineCount': lines.length,
    'history': renderedHistory,
    'historyCount': history.length,
    'continuation': service.isContinuation,
    'prompt': service.prompt,
    'statusText': service.isContinuation
        ? '续行中：括号或引号还没闭合，继续输入后点「执行」会合并为一条命令'
        : 'QuickJS 运行时：单次执行 3 秒超时、64 MiB 堆上限；变量与函数在当前会话内保留',
    'consoleFontFamily': 'Consolas',
    'consoleFontSize': 13,
  };
}

PluginActionResult _resultFor(
  JsConsoleService service, {
  String? toast,
  Map<String, Object?>? form,
}) {
  return PluginActionResult(
    state: _consoleState(service),
    form: form ?? const <String, Object?>{'input': ''},
    toast: toast,
  );
}

/// `js_console.load`：读取当前会话输出与历史命令。
final class JsConsoleLoadHandler implements PluginActionHandler {
  const JsConsoleLoadHandler();

  @override
  String get id => 'js_console.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = _consoleFor(context.dataDirectory);
    await service.loadHistory();
    return _resultFor(service);
  }
}

/// `js_console.submit`：提交一行或多行 JavaScript。
final class JsConsoleSubmitHandler implements PluginActionHandler {
  const JsConsoleSubmitHandler();

  @override
  String get id => 'js_console.submit';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = _consoleFor(context.dataDirectory);
    await service.loadHistory();
    final raw = params['input'];
    service.submit(raw is String ? raw : '');
    return _resultFor(service);
  }
}

/// `js_console.clear`：只清空输出，保留会话运行时与历史命令。
final class JsConsoleClearHandler implements PluginActionHandler {
  const JsConsoleClearHandler();

  @override
  String get id => 'js_console.clear';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = _consoleFor(context.dataDirectory);
    service.clear();
    return _resultFor(service);
  }
}

/// `js_console.reset`：销毁当前运行时并重建，变量与函数丢失。
final class JsConsoleResetHandler implements PluginActionHandler {
  const JsConsoleResetHandler();

  @override
  String get id => 'js_console.reset';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = _consoleFor(context.dataDirectory);
    service.resetSession();
    return _resultFor(service);
  }
}

/// `js_console.recall`：把历史命令回填到输入框。
final class JsConsoleRecallHandler implements PluginActionHandler {
  const JsConsoleRecallHandler();

  @override
  String get id => 'js_console.recall';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['text'];
    final text = raw is String ? raw : '';
    return PluginActionResult(
      state: _consoleState(_consoleFor(context.dataDirectory)),
      form: <String, Object?>{'input': text},
    );
  }
}
