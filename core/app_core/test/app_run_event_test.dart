import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

AppInvokeSpec _spec(String id) {
  for (final contract in kAppRuntimeContracts) {
    for (final spec in contract.invokes) {
      if (spec.id == id) {
        return spec;
      }
    }
  }
  throw StateError('missing spec $id');
}

void main() {
  group('AppRunEventAdapter（运行事件归一）', () {
    test('OpenCode 事件：阶段与工具调用', () {
      final spec = _spec('opencode.run');
      final thinking = AppRunEventAdapter.parse(
        spec,
        '{"type":"step_start"}',
        1,
      );
      expect(thinking?.kind, 'phase');
      expect(thinking?.phase, 'thinking');

      final tool = AppRunEventAdapter.parse(
        spec,
        '{"type":"tool_use","part":{"tool":"bash"}}',
        2,
      );
      expect(tool?.kind, 'tool_call');
      expect(tool?.phase, 'tool_call');
      expect(tool?.tool, 'bash');
      expect(tool?.summary, 'bash');
    });

    test('WorkBuddy stream-json：阶段文本 / 工具调用 / 工具结果', () {
      final spec = _spec('workbuddy.run');
      final text = AppRunEventAdapter.parse(
        spec,
        '{"type":"assistant","message":{"content":[{"type":"text","text":"你好"}]}}',
        1,
      );
      expect(text?.kind, 'assistant_text');
      expect(text?.text, '你好');
      expect(text?.phase, 'working');

      final tool = AppRunEventAdapter.parse(
        spec,
        '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read"}]}}',
        2,
      );
      expect(tool?.kind, 'tool_call');
      expect(tool?.tool, 'Read');

      final result = AppRunEventAdapter.parse(
        spec,
        '{"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}',
        3,
      );
      expect(result?.kind, 'tool_result');
      expect(result?.summary, 'ok');
    });

    test('非事件行与非法 JSON 返回 null', () {
      final spec = _spec('workbuddy.run');
      expect(AppRunEventAdapter.parse(spec, 'plain output', 1), isNull);
      expect(AppRunEventAdapter.parse(spec, '{bad json', 1), isNull);
    });

    test('AppRunEvent 线协议往返', () {
      const event = AppRunEvent(
        seq: 3,
        kind: 'tool_call',
        phase: 'tool_call',
        tool: 'Read',
        summary: 'Read',
      );
      final parsed = AppRunEvent.tryParse(event.toJson());
      expect(parsed?.seq, 3);
      expect(parsed?.kind, 'tool_call');
      expect(parsed?.tool, 'Read');
    });
  });
}
