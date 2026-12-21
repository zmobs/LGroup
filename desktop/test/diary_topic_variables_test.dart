import 'package:dobuilder_app_kit/data/diary_topic_variables.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('变量定义解析与序列化', () {
    test('名称、单位、小数位往返保留', () {
      final definitions = TopicVariables.parseDefinitions('杯数:杯:0,花费:元:2');
      expect(definitions, hasLength(2));
      expect(definitions[0].name, '杯数');
      expect(definitions[0].unit, '杯');
      expect(definitions[0].scale, 0);
      expect(definitions[1].name, '花费');
      expect(definitions[1].unit, '元');
      expect(definitions[1].scale, 2);
      expect(TopicVariables.serializeDefinitions(definitions), '杯数:杯:0,花费:元:2');
    });

    test('单位为空仍占位置，序列化保留空段', () {
      final definitions = TopicVariables.parseDefinitions('次数::0');
      expect(definitions.single.unit, '');
      expect(TopicVariables.serializeDefinitions(definitions), '次数::0');
    });

    test('坏项跳过：小数位非法、缺段、超上限', () {
      final definitions = TopicVariables.parseDefinitions(
        '杯数:杯:0,坏:杯:9,缺段,花费:元:2',
      );
      expect(definitions.map((d) => d.name), ['杯数', '花费']);
    });

    test('空串解析为空列表', () {
      expect(TopicVariables.parseDefinitions(''), isEmpty);
    });
  });

  group('定点数解析', () {
    test('整数、负数、带正号、纯小数都按小数位缩放', () {
      expect(TopicVariables.parseValue('2', 0), 2);
      expect(TopicVariables.parseValue('2', 2), 200);
      expect(TopicVariables.parseValue('-35.5', 2), -3550);
      expect(TopicVariables.parseValue('+0.5', 2), 50);
      expect(TopicVariables.parseValue('.5', 2), 50);
      expect(TopicVariables.parseValue('0', 2), 0);
    });

    test('超出小数位或非法格式返回 null', () {
      expect(TopicVariables.parseValue('0.123', 2), isNull);
      expect(TopicVariables.parseValue('abc', 2), isNull);
      expect(TopicVariables.parseValue('1.2.3', 2), isNull);
      expect(TopicVariables.parseValue('', 2), isNull);
      expect(TopicVariables.parseValue('--1', 2), isNull);
    });

    test('负零归一为正零', () {
      expect(TopicVariables.parseValue('-0', 2), 0);
      expect(TopicVariables.parseValue('-0.00', 2), 0);
    });
  });

  group('格式化展示', () {
    test('按小数位补零并附单位', () {
      expect(TopicVariables.format(3, 0, unit: '杯'), '3 杯');
      expect(TopicVariables.format(-3550, 2, unit: '元'), '-35.50 元');
      expect(TopicVariables.format(50, 2), '0.50');
      expect(TopicVariables.format(-7, 0, unit: '次'), '-7 次');
    });

    test('零不显示负号', () {
      expect(TopicVariables.format(0, 2, unit: '元'), '0.00 元');
    });
  });

  group('增量解析与汇总', () {
    late List<TopicVariable> definitions;

    setUp(() {
      definitions = TopicVariables.parseDefinitions('杯数:杯:0,花费:元:2');
    });

    test('按主题变量定义缩放，保留正负号', () {
      final deltas = TopicVariables.parseDeltas('杯数:2,花费:-35.5', definitions);
      expect(deltas, hasLength(2));
      expect(deltas[0].name, '杯数');
      expect(deltas[0].scaledValue, 2);
      expect(deltas[1].name, '花费');
      expect(deltas[1].scaledValue, -3550);
    });

    test('未定义变量与超精度值被拒绝并记入 rejected', () {
      final rejected = <String>[];
      final deltas = TopicVariables.parseDeltas(
        '杯数:2,未定义:5,花费:0.123',
        definitions,
        rejected: rejected,
      );
      expect(deltas.map((d) => d.name), ['杯数']);
      expect(rejected, ['未定义:5', '花费:0.123']);
    });

    test('同名增量只保留最后一个', () {
      final deltas = TopicVariables.parseDeltas('杯数:2,杯数:1', definitions);
      expect(deltas, hasLength(1));
      expect(deltas.single.scaledValue, 1);
    });

    test('汇总精确：10 条 +0.1 金额等于 1.00，无浮点误差', () {
      final deltas = <TopicDelta>[];
      for (var i = 0; i < 10; i++) {
        deltas.addAll(TopicVariables.parseDeltas('花费:0.1', definitions));
      }
      final totals = TopicVariables.sumByVariable(deltas);
      expect(totals['花费'], 100);
      expect(TopicVariables.format(totals['花费']!, 2, unit: '元'), '1.00 元');
    });

    test('正负混合：两杯与两笔支出汇总', () {
      final deltas = [
        ...TopicVariables.parseDeltas('杯数:2,花费:-35.5', definitions),
        ...TopicVariables.parseDeltas('杯数:1,花费:-18', definitions),
      ];
      final totals = TopicVariables.sumByVariable(deltas);
      expect(TopicVariables.format(totals['杯数']!, 0, unit: '杯'), '3 杯');
      expect(TopicVariables.format(totals['花费']!, 2, unit: '元'), '-53.50 元');
    });

    test('序列化按名字排序，往返稳定', () {
      final deltas = TopicVariables.parseDeltas('花费:-18,杯数:2', definitions);
      final serialized = TopicVariables.serializeDeltas(deltas, definitions);
      expect(serialized, '杯数:2,花费:-18.00');
      final reparsed = TopicVariables.parseDeltas(serialized, definitions);
      expect(TopicVariables.sumByVariable(reparsed)['花费'], -1800);
      expect(TopicVariables.serializeDeltas(reparsed, definitions), serialized);
    });
  });
}
