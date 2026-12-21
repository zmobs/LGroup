import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/agent_memory_store.dart';
import 'package:dobuilder_app_kit/services/chat/agent_memory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late AgentMemoryStore store;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('agent_memory_');
    store = AgentMemoryStore(rootDirectory: temp);
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  test('空目录读回空列表', () async {
    expect(await store.load(), isEmpty);
  });

  test('记住一条后可读回，字段完整', () async {
    await store.remember(text: '  项目约定用 tab 缩进  ', scope: 'bot_a');
    final entries = await store.load();
    expect(entries, hasLength(1));
    expect(entries.single.text, '项目约定用 tab 缩进');
    expect(entries.single.scope, 'bot_a');
    expect(entries.single.source, 'explicit');
    expect(entries.single.id, isNotEmpty);
  });

  test('同 scope 同文本视为更新，不产生重复', () async {
    await store.remember(text: '偏好简洁回复');
    await store.remember(text: '偏好 简洁回复');
    final entries = await store.load();
    expect(entries, hasLength(1));
    expect(entries.single.text, '偏好 简洁回复');
  });

  test('不同 scope 的同文本互不覆盖', () async {
    await store.remember(text: '使用中文', scope: 'bot_a');
    await store.remember(text: '使用中文', scope: 'bot_b');
    expect(await store.load(), hasLength(2));
  });

  test('空文本与超长文本处理', () async {
    await store.remember(text: '   ');
    expect(await store.load(), isEmpty);

    final long = '字' * (AgentMemoryEntry.maxTextLength + 50);
    await store.remember(text: long);
    final entries = await store.load();
    expect(entries.single.text.length, AgentMemoryEntry.maxTextLength);
  });

  test('forget 按 id 删除', () async {
    await store.remember(text: 'A');
    await store.remember(text: 'B');
    var entries = await store.load();
    final idA = entries.firstWhere((entry) => entry.text == 'A').id;
    await store.forget(idA);
    entries = await store.load();
    expect(entries.map((entry) => entry.text), ['B']);
  });

  test('损坏的 JSON 降级为空，不抛异常', () async {
    await store.file.writeAsString('{ broken json');
    expect(await store.load(), isEmpty);
  });

  test('未知字段与非法条目被跳过', () async {
    await store.file.writeAsString(
      jsonEncode(<String, Object?>{
        'version': 1,
        'entries': <Object?>[
          <String, Object?>{'text': '   '},
          <String, Object?>{'text': 42},
          <String, Object?>{
            'id': 'ok',
            'text': '有效',
            'scope': '',
            'source': 'auto',
            'createdAt': '2026-12-19T10:00:00Z',
          },
        ],
      }),
    );
    final entries = await store.load();
    expect(entries, hasLength(1));
    expect(entries.single.text, '有效');
  });

  group('AgentMemoryCompiler', () {
    late AgentMemoryCompiler compiler;

    setUp(() {
      compiler = AgentMemoryCompiler(store);
    });

    test('无记忆时返回空串', () async {
      expect(await compiler.compile(), '');
    });

    test('编译结果包含 heading 与条目', () async {
      await store.remember(text: '记住：先拉远端再改代码');
      final section = await compiler.compile();
      expect(section, contains('长期事实'));
      expect(section, contains('- 记住：先拉远端再改代码'));
    });

    test('只注入全局与当前 scope 的记忆', () async {
      await store.remember(text: '全局约定');
      await store.remember(text: 'A 专属', scope: 'bot_a');
      await store.remember(text: 'B 专属', scope: 'bot_b');

      final section = await compiler.compile(scope: 'bot_a');
      expect(section, contains('全局约定'));
      expect(section, contains('A 专属'));
      expect(section, isNot(contains('B 专属')));
    });

    test('token 预算为 0 时不注入', () async {
      await store.remember(text: '任意记忆');
      expect(await compiler.compile(tokenBudget: 0), '');
    });

    test('预算很小时超长条目被跳过', () async {
      await store.remember(text: '字' * 100);
      expect(await compiler.compile(tokenBudget: 10), '');
    });
  });

  group('shared 共享实例', () {
    test('同路径返回同一实例，不同路径返回不同实例', () async {
      final other = await Directory.systemTemp.createTemp(
        'agent_memory_other_',
      );
      try {
        final a = AgentMemoryStore.shared(rootDirectory: temp);
        final b = AgentMemoryStore.shared(rootDirectory: temp);
        final c = AgentMemoryStore.shared(rootDirectory: other);
        expect(identical(a, b), isTrue);
        expect(identical(a, c), isFalse);
      } finally {
        await other.delete(recursive: true);
      }
    });

    test('共享实例共用写队列，交叉写入不丢记忆', () async {
      final a = AgentMemoryStore.shared(rootDirectory: temp);
      final b = AgentMemoryStore.shared(rootDirectory: temp);
      await Future.wait(<Future<void>>[
        a.remember(text: '来自聊天页', scope: ''),
        b.remember(text: '来自远程代理', scope: 'bot_a'),
      ]);
      final entries = await a.load();
      expect(
        entries.map((entry) => entry.text),
        containsAll(<String>['来自聊天页', '来自远程代理']),
      );
    });
  });
}
