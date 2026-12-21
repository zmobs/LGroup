import 'dart:async';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/widgets/plugin_ui/plugin_ui_controller.dart';
import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

class _ControlledDispatcher implements PluginActionDispatcher {
  final List<String> calls = <String>[];
  final Map<String, Completer<PluginActionResult>> pending =
      <String, Completer<PluginActionResult>>{};
  final Map<String, PluginActionReporter> reporters =
      <String, PluginActionReporter>{};

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) {
    calls.add(action);
    if (reporter != null) {
      reporters[action] = reporter;
    }
    final completer = Completer<PluginActionResult>();
    pending[action] = completer;
    return completer.future;
  }
}

PluginUiDocument _document() {
  final result = parsePluginUiDocument(<String, Object?>{
    'schemaVersion': 1,
    'root': <String, Object?>{'type': 'column'},
  });
  return result.value!;
}

PluginUiController _controller({
  Map<String, Object?> state = const <String, Object?>{},
  Map<String, Object?> form = const <String, Object?>{},
}) {
  return PluginUiController(
    pluginId: 'test',
    document: _document(),
    dispatcher: _NoopDispatcher(),
    initialState: state,
    initialForm: form,
  );
}

void main() {
  test('resolvePath 支持 map、列表下标与 ui 状态', () {
    final controller = _controller(
      state: const <String, Object?>{
        'items': <Object?>[
          <String, Object?>{'name': 'a'},
        ],
      },
      form: const <String, Object?>{'name': 'b'},
    );
    expect(controller.resolvePath('form.name'), 'b');
    expect(controller.resolvePath('state.items.0.name'), 'a');
    expect(controller.resolvePath('ui.busy'), isFalse);
    expect(controller.resolvePath('missing.value'), isNull);
  });

  test('setFormValue 写入嵌套路径', () {
    final controller = _controller(
      form: const <String, Object?>{
        'nested': <String, Object?>{'name': 'old'},
      },
    );
    controller.setFormValue('form.nested.name', 'new');
    expect((controller.form['nested']! as Map<String, Object?>)['name'], 'new');
  });

  test('resolveValue 只解析整串绑定', () {
    final controller = _controller(form: const <String, Object?>{'count': 2});
    expect(controller.resolveValue('{{form.count}}'), 2);
    expect(controller.resolveValue('共 {{form.count}} 条'), '共 {{form.count}} 条');
    expect(
      controller.resolveValue(<String, Object?>{
        'value': '{{form.count}}',
        'list': <Object?>['{{form.count}}'],
      }),
      <String, Object?>{
        'value': 2,
        'list': <Object?>[2],
      },
    );
  });

  test('formatValue 白名单', () {
    final controller = _controller();
    expect(
      controller.formatValue(const <Object?>['', '第一条'], 'firstNonEmpty'),
      '第一条',
    );
    expect(controller.formatValue(1536, 'bytes'), '1.5 KB');
    expect(controller.formatValue(0.42, 'percent'), '42%');
    expect(controller.formatValue(null, 'text'), '');
  });

  test('不同动作可并发执行，同一动作调用会去重', () async {
    final dispatcher = _ControlledDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
    );
    final first = controller.dispatch(
      const PluginUiActionRef(action: 'test.a'),
    );
    final duplicate = controller.dispatch(
      const PluginUiActionRef(action: 'test.a'),
    );
    final second = controller.dispatch(
      const PluginUiActionRef(action: 'test.b'),
    );
    expect(controller.busy, isTrue);
    expect(controller.isBusy('test.a'), isTrue);
    expect(controller.isBusy('test.b'), isTrue);
    expect(dispatcher.calls, <String>['test.a', 'test.b']);
    await duplicate;

    dispatcher.pending['test.a']!.complete(const PluginActionResult());
    await first;
    expect(controller.busy, isTrue);
    dispatcher.pending['test.b']!.complete(const PluginActionResult());
    await second;
    expect(controller.busy, isFalse);
  });

  test('动作执行中 reporter 上报的进度合并到 state/form 并通知', () async {
    final dispatcher = _ControlledDispatcher();
    final toasts = <String>[];
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
      onToast: toasts.add,
    );
    var notified = 0;
    controller.addListener(() => notified++);
    final future = controller.dispatch(
      const PluginUiActionRef(action: 'test.scan'),
    );
    final reporter = dispatcher.reporters['test.scan']!;
    reporter.report(
      state: const <String, Object?>{'done': 2, 'total': 5},
      form: const <String, Object?>{'last': 'a'},
      toast: '扫描中',
    );
    expect(controller.state['done'], 2);
    expect(controller.form['last'], 'a');
    expect(toasts, <String>['扫描中']);
    expect(notified, greaterThan(0));
    dispatcher.pending['test.scan']!.complete(const PluginActionResult());
    await future;
    expect(controller.busy, isFalse);
  });

  test('ui.cancel 取消指定在途动作，取消后不再上报进度', () async {
    final dispatcher = _ControlledDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
    );
    final scan = controller.dispatch(
      const PluginUiActionRef(action: 'test.scan'),
    );
    final other = controller.dispatch(
      const PluginUiActionRef(action: 'test.other'),
    );
    final scanReporter = dispatcher.reporters['test.scan']!;
    final otherReporter = dispatcher.reporters['test.other']!;
    await controller.dispatch(
      const PluginUiActionRef(
        action: 'ui.cancel',
        params: <String, Object?>{'action': 'test.scan'},
      ),
    );
    expect(scanReporter.isCancelled, isTrue);
    expect(otherReporter.isCancelled, isFalse);
    scanReporter.report(state: const <String, Object?>{'done': 1});
    expect(controller.state['done'], isNull);
    dispatcher.pending['test.scan']!.complete(const PluginActionResult());
    dispatcher.pending['test.other']!.complete(const PluginActionResult());
    await Future.wait(<Future<void>>[scan, other]);
    expect(controller.busy, isFalse);
  });

  test('setFormListItem 写入列表项槽位', () {
    final controller = _controller(
      form: const <String, Object?>{
        'selected': <Object?>[false, true],
      },
    );
    controller.setFormListItem('selected', 0, const <String>[], true);
    expect(controller.form['selected'], <Object?>[true, true]);
    controller.setFormListItem('rows', 1, const <String>['name'], 'b');
    expect(controller.form['rows'], <Object?>[
      null,
      <String, Object?>{'name': 'b'},
    ]);
  });

  test('isVisible 支持 equals / exists / empty', () {
    final controller = _controller(
      state: const <String, Object?>{'ready': true, 'name': ''},
    );
    expect(
      controller.isVisible(
        const PluginUiCondition(
          path: 'state.ready',
          op: PluginUiConditionOp.equals,
          value: true,
        ),
      ),
      isTrue,
    );
    expect(
      controller.isVisible(
        const PluginUiCondition(
          path: 'state.missing',
          op: PluginUiConditionOp.exists,
          value: false,
        ),
      ),
      isTrue,
    );
    expect(
      controller.isVisible(
        const PluginUiCondition(
          path: 'state.name',
          op: PluginUiConditionOp.empty,
          value: true,
        ),
      ),
      isTrue,
    );
  });

  test('常驻 job 在动作返回后继续上报，并可按 job id 取消', () async {
    final dispatcher = _ControlledDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
    );
    final start = controller.dispatch(
      const PluginUiActionRef(action: 'scan.start'),
    );
    final reporter = dispatcher.reporters['scan.start']!;
    var cancelled = 0;
    final job = reporter.startJob('scan', onCancel: () => cancelled++)!;
    dispatcher.pending['scan.start']!.complete(
      PluginActionResult(state: <String, Object?>{'jobId': job.id}),
    );
    await start;
    expect(controller.state['jobId'], job.id);
    expect(controller.activeJobCount, 1);
    expect(controller.busy, isFalse);

    job.report(state: const <String, Object?>{'done': 1, 'total': 3});
    expect(controller.state['done'], 1);
    expect(controller.jobById(job.id), same(job));

    await controller.dispatch(
      PluginUiActionRef(
        action: 'ui.cancel',
        params: <String, Object?>{'job': job.id},
      ),
    );
    expect(job.isCancelled, isTrue);
    expect(cancelled, 1);
    expect(controller.activeJobCount, 0);
    job.report(state: const <String, Object?>{'done': 2});
    expect(controller.state['done'], 1);
    job.complete(state: const <String, Object?>{'done': 3});
    expect(controller.state['done'], 1);
  });

  test('job complete 合并最终状态，fail 写入错误并结束生命周期', () async {
    final dispatcher = _ControlledDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
    );
    final first = controller.dispatch(
      const PluginUiActionRef(action: 'scan.start'),
    );
    final firstReporter = dispatcher.reporters['scan.start']!;
    final job = firstReporter.startJob('scan')!;
    dispatcher.pending['scan.start']!.complete(const PluginActionResult());
    await first;

    job.complete(state: const <String, Object?>{'done': true}, toast: '扫描完成');
    expect(controller.state['done'], isTrue);
    expect(controller.activeJobCount, 0);
    job.fail('太晚了');
    expect(controller.error, isNull);

    final second = controller.dispatch(
      const PluginUiActionRef(action: 'scan.start'),
    );
    final secondReporter = dispatcher.reporters['scan.start']!;
    final secondJob = secondReporter.startJob('scan')!;
    dispatcher.pending['scan.start']!.complete(const PluginActionResult());
    await second;
    secondJob.fail('扫描失败', code: 'scan_failed');
    expect(controller.error, '扫描失败');
    expect(controller.activeJobCount, 0);
  });

  test('页面销毁时取消并清空全部常驻 job', () async {
    final dispatcher = _ControlledDispatcher();
    final controller = PluginUiController(
      pluginId: 'test',
      document: _document(),
      dispatcher: dispatcher,
    );
    final start = controller.dispatch(
      const PluginUiActionRef(action: 'scan.start'),
    );
    final reporter = dispatcher.reporters['scan.start']!;
    var cancelled = 0;
    final job = reporter.startJob('scan', onCancel: () => cancelled++)!;
    dispatcher.pending['scan.start']!.complete(const PluginActionResult());
    await start;
    expect(controller.activeJobCount, 1);
    controller.dispose();
    expect(cancelled, 1);
    expect(job.isCancelled, isTrue);
    expect(controller.activeJobCount, 0);
  });
}
