import 'package:dobuilder_app_kit/data/diary_jsonc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('validateDiaryJsonc', () {
    test('合法 JSON 通过', () {
      expect(validateDiaryJsonc('{"a": 1, "b": [true, null, "x"]}'), isNull);
      expect(validateDiaryJsonc('[1, 2, 3]'), isNull);
      expect(validateDiaryJsonc('"scalar"'), isNull);
    });

    test('空白内容视为合法（编辑中）', () {
      expect(validateDiaryJsonc(''), isNull);
      expect(validateDiaryJsonc('  \n\t'), isNull);
    });

    test('行注释与块注释通过', () {
      const source = '{\n  // 行注释\n  "a": 1, /* 块注释 */\n  "b": 2\n}';
      expect(validateDiaryJsonc(source), isNull);
    });

    test('尾逗号通过', () {
      expect(validateDiaryJsonc('{"a": 1, "b": [1, 2,],}'), isNull);
      expect(validateDiaryJsonc('{\n  "a": 1,\n  // 注释\n}'), isNull);
    });

    test('字符串内的注释标记不受影响', () {
      expect(
        validateDiaryJsonc('{"url": "http://x", "s": "/* not comment */"}'),
        isNull,
      );
      expect(validateDiaryJsonc(r'{"s": "a\" // still inside"}'), isNull);
    });

    test('字符串内的逗号不能被当成尾逗号剥掉', () {
      expect(validateDiaryJsonc('{"s": ",]}"}'), isNull);
      expect(validateDiaryJsonc('{"s": ", }"}'), isNull);
    });

    test('缺少逗号时报错并定位到行', () {
      final error = validateDiaryJsonc('{\n  "a": 1\n  "b": 2\n}');
      expect(error, isNotNull);
      expect(error!.line, 3);
    });

    test('跨行块注释之后的错误行号正确', () {
      const source = '{\n  /* 注释\n     仍是注释 */\n  "a": x\n}';
      final error = validateDiaryJsonc(source);
      expect(error, isNotNull);
      expect(error!.line, 4);
    });

    test('未闭合字符串报错', () {
      final error = validateDiaryJsonc('{"a": "unclosed\n}');
      expect(error, isNotNull);
    });

    test('注释吞掉闭合括号时报错', () {
      final error = validateDiaryJsonc('{"a": 1 /* unclosed }');
      expect(error, isNotNull);
    });
  });

  group('formatDiaryJsonc', () {
    test('紧凑 JSON 排版成两空格缩进', () {
      expect(
        formatDiaryJsonc('{"a":1,"b":[1,2],"c":true}'),
        '{\n'
        '  "a": 1,\n'
        '  "b": [\n'
        '    1,\n'
        '    2\n'
        '  ],\n'
        '  "c": true\n'
        '}',
      );
    });

    test('空容器保持在一行', () {
      expect(
        formatDiaryJsonc('{"a":{},"b":[]}'),
        '{\n  "a": {},\n  "b": []\n}',
      );
    });

    test('保留注释与尾逗号且结果仍是合法 JSONC', () {
      const source = '{// 头\n"a":1,/* 说明 */\n"b":[1,2,],\n}';
      final formatted = formatDiaryJsonc(source);
      expect(formatted, contains('// 头'));
      expect(formatted, contains('/* 说明 */'));
      expect(formatted, contains('2,\n'));
      expect(validateDiaryJsonc(formatted), isNull);
    });

    test('字符串中的注释标记与转义内容原样保留', () {
      const source = r'{"url":"http://x","s":"a\" // b"}';
      final formatted = formatDiaryJsonc(source);
      expect(formatted, contains('"url": "http://x"'));
      expect(formatted, contains(r'"s": "a\" // b"'));
      expect(validateDiaryJsonc(formatted), isNull);
    });

    test('重复格式化结果不变', () {
      const source = '{\n  "a": 1,\n  // 注释\n  "b": [\n    1,\n    2\n  ]\n}';
      expect(formatDiaryJsonc(source), source);
      expect(formatDiaryJsonc(formatDiaryJsonc(source)), source);
    });

    test('空白内容格式化为空串，标量单独成行', () {
      expect(formatDiaryJsonc('  \n\t'), '');
      expect(formatDiaryJsonc('  [ 1 , 2 ] '), '[\n  1,\n  2\n]');
    });

    test('未写坏的中间状态也能排版，不抛异常', () {
      final formatted = formatDiaryJsonc('{"a": x, "b": ');
      expect(formatted, contains('"a": x'));
      expect(validateDiaryJsonc(formatted), isNotNull);
    });
  });
}
