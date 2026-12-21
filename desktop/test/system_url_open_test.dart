import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/system_url_open.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<String> calls;
  late ProcessResult next;

  Future<ProcessResult> runner(
    String executable,
    List<String> arguments,
  ) async {
    calls.add('$executable ${arguments.join(' ')}');
    return next;
  }

  setUp(() {
    calls = <String>[];
    next = ProcessResult(0, 0, '', '');
  });

  SystemUrlOpener build({String platform = 'windows'}) =>
      SystemUrlOpener(runner: runner, platform: platform);

  test('只接受 http / https / mailto，拒绝本地文件与脚本协议', () {
    expect(SystemUrlOpener.validate('https://example.com'), isNull);
    expect(SystemUrlOpener.validate('http://example.com/a?b=1'), isNull);
    expect(SystemUrlOpener.validate('mailto:a@b.com'), isNull);

    expect(SystemUrlOpener.validate(''), contains('请提供'));
    expect(SystemUrlOpener.validate('ftp://example.com'), contains('只支持'));
    expect(SystemUrlOpener.validate('file:///C:/secret.txt'), contains('只支持'));
    expect(SystemUrlOpener.validate('javascript:alert(1)'), contains('只支持'));
    expect(SystemUrlOpener.validate('data:text/html,x'), contains('只支持'));
    expect(SystemUrlOpener.validate('https://'), contains('缺少域名'));
    expect(SystemUrlOpener.validate('https://a b.com'), contains('空白'));
    expect(SystemUrlOpener.validate('mailto:'), contains('缺少收件人'));
    expect(
      SystemUrlOpener.validate('https://example.com/${'a' * 2100}'),
      contains('最多'),
    );
  });

  test('Windows 走 rundll32 FileProtocolHandler', () async {
    final result = await build().open('https://example.com/docs');

    expect(result.ok, isTrue);
    expect(calls.single, contains('rundll32.exe'));
    expect(calls.single, contains('url.dll,FileProtocolHandler'));
    expect(calls.single, contains('https://example.com/docs'));
  });

  test('macOS / Linux 走 open / xdg-open', () async {
    await build(platform: 'macos').open('https://example.com');
    expect(calls.single, startsWith('open '));

    await build(platform: 'linux').open('https://example.com');
    expect(calls.last, startsWith('xdg-open '));
  });

  test('非法网址不执行任何命令', () async {
    final result = await build().open('file:///etc/passwd');

    expect(result.ok, isFalse);
    expect(calls, isEmpty);
  });

  test('系统拒绝时把 stderr 带回来', () async {
    next = ProcessResult(0, 1, '', '没有默认浏览器');
    final result = await build(platform: 'linux').open('https://example.com');

    expect(result.ok, isFalse);
    expect(result.message, contains('没有默认浏览器'));
    expect(result.exitCode, 1);
  });

  test('未知平台明确拒绝', () async {
    final result = await build(platform: 'freebsd').open('https://example.com');
    expect(result.ok, isFalse);
    expect(result.message, contains('不支持'));
    expect(calls, isEmpty);
  });
}
