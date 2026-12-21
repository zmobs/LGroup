import 'dart:io';

import 'package:dobuilder_app_kit/data/agent_memory_store.dart';
import 'package:dobuilder_app_kit/models/llm_agent.dart';
import 'package:dobuilder_app_kit/models/llm_config.dart';
import 'package:dobuilder_app_kit/services/chat/agent_memory_distiller.dart';
import 'package:dobuilder_app_kit/services/llm/llm_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late AgentMemoryStore store;
  final config = LlmConfig(baseUrl: 'http://localhost:11434/v1', model: 'test');

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('agent_distill_');
    store = AgentMemoryStore(rootDirectory: temp);
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  AgentMemoryDistiller build(FakeLlm llm) => AgentMemoryDistiller(
    store: store,
    configLoader: () async => config,
    llm: llm,
  );

  group('shouldDistill 预筛', () {
    test('命中长期偏好信号', () {
      expect(AgentMemoryDistiller.shouldDistill('以后都用 tab 缩进'), isTrue);
      expect(AgentMemoryDistiller.shouldDistill('记住我不喝咖啡'), isTrue);
      expect(
        AgentMemoryDistiller.shouldDistill('from now on use English'),
        isTrue,
      );
    });

    test('普通任务不触发', () {
      expect(AgentMemoryDistiller.shouldDistill('帮我看下 git 状态'), isFalse);
      expect(AgentMemoryDistiller.shouldDistill('现在几点'), isFalse);
    });
  });

  group('parseFacts 解析', () {
    test('纯 JSON 数组', () {
      final facts = AgentMemoryDistiller.parseFacts('["用 tab","别问确认"]');
      expect(facts, ['用 tab', '别问确认']);
    });

    test('带代码块围栏与前后文字', () {
      const raw = '好的：\n```json\n["偏好暗色主题"]\n```\n以上。';
      final facts = AgentMemoryDistiller.parseFacts(raw);
      expect(facts, ['偏好暗色主题']);
    });

    test('非数组/非法内容返回空', () {
      expect(AgentMemoryDistiller.parseFacts('{"a":1}'), isEmpty);
      expect(AgentMemoryDistiller.parseFacts('没有结果'), isEmpty);
      expect(AgentMemoryDistiller.parseFacts(''), isEmpty);
    });

    test('跳过非字符串项并遵守上限', () {
      const raw = '["a", 42, "b", "c"]';
      expect(AgentMemoryDistiller.parseFacts(raw, 2), ['a', 'b']);
    });
  });

  group('distill 写入', () {
    test('提炼出的事实以 auto 来源写入并可读回', () async {
      final distiller = build(FakeLlm('["偏好用中文回复"]'));
      final written = await distiller.distill(
        instruction: '以后都这样',
        reply: '好的',
        scope: 'bot_a',
      );
      expect(written, 1);
      final entries = await store.load();
      expect(entries, hasLength(1));
      expect(entries.single.text, '偏好用中文回复');
      expect(entries.single.source, 'auto');
      expect(entries.single.scope, 'bot_a');
    });

    test('模型返回空数组时不写入', () async {
      final distiller = build(FakeLlm('[]'));
      expect(await distiller.distill(instruction: '记住这个', reply: '好'), 0);
      expect(await store.load(), isEmpty);
    });

    test('重复事实被去重，不重复写入', () async {
      await store.remember(text: '偏好用中文回复');
      final distiller = build(FakeLlm('["偏好 用中文回复"]'));
      await distiller.distill(instruction: '记住', reply: '好');
      expect(await store.load(), hasLength(1));
    });

    test('LLM 抛错时静默返回 0，不影响调用方', () async {
      final distiller = build(FakeLlm('', shouldThrow: true));
      expect(await distiller.distill(instruction: '记住', reply: '好'), 0);
      expect(await store.load(), isEmpty);
    });

    test('配置未就绪时不调用 LLM', () async {
      final llm = FakeLlm('["should not appear"]');
      final distiller = AgentMemoryDistiller(
        store: store,
        configLoader: () async => null,
        llm: llm,
      );
      expect(await distiller.distill(instruction: '记住', reply: '好'), 0);
      expect(llm.calls, 0);
      expect(await store.load(), isEmpty);
    });
  });
}

class FakeLlm extends LlmService {
  FakeLlm(this.reply, {this.shouldThrow = false});

  final String reply;
  final bool shouldThrow;
  int calls = 0;

  @override
  Future<String> complete({
    required LlmConfig config,
    required List<Map<String, String>> messages,
    int maxTokens = 700,
    double temperature = 0.2,
    String source = '',
    LlmAgentId? agent,
  }) async {
    calls++;
    if (shouldThrow) {
      throw StateError('boom');
    }
    return reply;
  }
}
