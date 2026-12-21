import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/js_console/js_console_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/fake_js_engine.dart';

void main() {
  late Directory tempDirectory;
  late AppConfig config;
  late FakeJsEngine engine;
  late JsConsoleService service;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('js_console_test_');
    config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'cfg')),
    );
    engine = FakeJsEngine();
    service = JsConsoleService(config: config, engineFactory: () => engine);
  });

  tearDown(() async {
    service.dispose();
    await service.historyWrite;
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  List<String> textsOf(JsConsoleLineKind kind) => [
    for (final line in service.lines)
      if (line.kind == kind) line.text,
  ];

  test('prints the value of an expression', () {
    service.submit('1 + 1');

    expect(textsOf(JsConsoleLineKind.input), ['1 + 1']);
    expect(textsOf(JsConsoleLineKind.output), ['<<1 + 1>>']);
    expect(
      engine.evaluated.last,
      contains('__inspect('),
      reason: '表达式应该交给 __inspect 格式化',
    );
  });

  test('does not print a value for statements', () {
    service.submit('const rate = 0.06');

    expect(textsOf(JsConsoleLineKind.input), ['const rate = 0.06']);
    expect(textsOf(JsConsoleLineKind.output), isEmpty);
    expect(engine.evaluated.last, 'const rate = 0.06');
  });

  test('surfaces engine errors', () {
    service.submit('bad');

    expect(textsOf(JsConsoleLineKind.error), contains('SyntaxError: bad'));
  });

  test('keeps console output before the result', () {
    service.submit('console.log("hi")');

    final kinds = [for (final line in service.lines) line.kind];
    expect(kinds, [
      JsConsoleLineKind.input,
      JsConsoleLineKind.output,
      JsConsoleLineKind.output,
    ]);
    expect(service.lines[1].text, 'hi');
    expect(service.lines[2].text, startsWith('<<'));
  });

  test('continues reading until brackets close', () {
    service.submit('if (true) {');

    expect(service.isContinuation, isTrue);
    expect(service.prompt, '...');
    expect(textsOf(JsConsoleLineKind.input), isEmpty);

    service.submit('console.log(1)');
    expect(service.isContinuation, isTrue);

    service.submit('}');
    expect(service.isContinuation, isFalse);
    expect(textsOf(JsConsoleLineKind.input), [
      'if (true) {\nconsole.log(1)\n}',
    ]);
  });

  test('blank line finishes a continuation block', () {
    service.submit('const data = [1, 2');
    expect(service.isContinuation, isTrue);

    service.submit('');
    expect(service.isContinuation, isFalse);
    expect(textsOf(JsConsoleLineKind.input), ['const data = [1, 2']);
  });

  test('remembers commands for history', () {
    service.submit('1 + 1');
    service.submit('2 + 2');
    service.submit('1 + 1');

    expect(service.history, ['2 + 2', '1 + 1']);
  });

  test('loads persisted history once', () async {
    await config.writeConsoleHistory(['Math.sqrt(123)', '123 + 456']);

    final other = JsConsoleService(
      config: config,
      engineFactory: FakeJsEngine.new,
    );
    addTearDown(other.dispose);

    await other.loadHistory();
    expect(other.history, ['Math.sqrt(123)', '123 + 456']);
  });

  test('reports a missing engine instead of crashing', () async {
    final broken = JsConsoleService(
      config: config,
      engineFactory: () => throw StateError('dll missing'),
    );
    addTearDown(broken.dispose);

    broken.submit('1 + 1');

    expect(
      broken.lines
          .where((line) => line.kind == JsConsoleLineKind.error)
          .single
          .text,
      contains('JS 引擎不可用'),
    );
    await broken.historyWrite;
  });

  test('reset disposes the engine and clears pending input', () {
    service.submit('1 + 1');
    service.submit('if (true) {');
    service.resetSession();

    expect(engine.disposed, isTrue);
    expect(service.isContinuation, isFalse);
    expect(service.lines.last.kind, JsConsoleLineKind.notice);

    final next = FakeJsEngine();
    service.dispose();
    service = JsConsoleService(config: config, engineFactory: () => next);
    service.submit('1');
    expect(next.evaluated, isNotEmpty);
  });

  test('clear removes all output', () {
    service.submit('1 + 1');
    service.clear();

    expect(service.lines, isEmpty);
  });

  group('needsMoreInput', () {
    test('detects open brackets', () {
      expect(needsMoreInput('if (true) {'), isTrue);
      expect(needsMoreInput('[1, 2'), isTrue);
      expect(needsMoreInput('({a: 1'), isTrue);
      expect(needsMoreInput('if (true) {}'), isFalse);
    });

    test('detects open strings and comments', () {
      expect(needsMoreInput('"abc'), isTrue);
      expect(needsMoreInput("'abc"), isTrue);
      expect(needsMoreInput('`abc'), isTrue);
      expect(needsMoreInput('/* comment'), isTrue);
      expect(needsMoreInput('// comment'), isFalse);
    });

    test('ignores brackets inside strings and comments', () {
      expect(needsMoreInput('"("'), isFalse);
      expect(needsMoreInput('// ('), isFalse);
      expect(needsMoreInput('/* ) */ 1'), isFalse);
    });
  });
}
