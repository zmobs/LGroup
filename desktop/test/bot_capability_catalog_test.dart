import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';

void main() {
  test('能力目录按领域完整分组且 id 不重复', () {
    final ids = <String>{};
    for (final info in kBotCapabilityCatalog) {
      expect(ids.add(info.id), isTrue, reason: '能力 id 重复：${info.id}');
      expect(info.label.trim(), isNotEmpty, reason: '${info.id} 缺少名称');
      expect(info.description.trim(), isNotEmpty, reason: '${info.id} 缺少说明');
    }

    final grouped = <String>{
      for (final domain in BotCapabilityDomain.values)
        for (final info in botCapabilitiesByDomain(domain)) info.id,
    };
    expect(grouped, ids);
    for (final domain in BotCapabilityDomain.values) {
      expect(
        botCapabilitiesByDomain(domain),
        isNotEmpty,
        reason: '${domain.label} 分组为空',
      );
    }
  });

  test('领域分组顺序与枚举声明顺序一致', () {
    var lastDomainIndex = -1;
    for (final info in kBotCapabilityCatalog) {
      final index = info.domain.index;
      expect(index, greaterThanOrEqualTo(lastDomainIndex));
      lastDomainIndex = index;
    }
  });
}
