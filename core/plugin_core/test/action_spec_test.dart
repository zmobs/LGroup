import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

void main() {
  test('动作描述符给出 canonical id 与别名', () {
    const descriptor = PluginActionDescriptor(
      pluginId: 'logs',
      actionId: 'tail',
      label: '读取日志',
      description: '读取运行日志尾部。',
      parameters: <String, dynamic>{'type': 'object'},
    );
    expect(descriptor.id, 'logs.tail');
    expect(descriptor.canonicalId, 'plugin.logs.tail');
  });

  test('兼容性按角色与平台判定', () {
    const descriptor = PluginActionDescriptor(
      pluginId: 'logs',
      actionId: 'tail',
      label: '读取日志',
      description: '读取运行日志尾部。',
      parameters: <String, dynamic>{'type': 'object'},
      compatibility: PluginCompatibility(
        roles: <PluginRole>{PluginRole.satellite},
        platforms: <String>{'windows'},
      ),
    );
    expect(
      descriptor.supports(role: PluginRole.satellite, platformId: 'windows'),
      isTrue,
    );
    expect(
      descriptor.supports(role: PluginRole.primary, platformId: 'windows'),
      isFalse,
    );
    expect(
      descriptor.supports(role: PluginRole.satellite, platformId: 'macos'),
      isFalse,
    );
  });

  test('JSON 视图含兼容性，便于两端比对', () {
    const descriptor = PluginActionDescriptor(
      pluginId: 'network',
      actionId: 'public_ip',
      label: '查看公网 IP',
      description: '查询公网出口 IP。',
      parameters: <String, dynamic>{'type': 'object'},
      write: true,
    );
    final json = descriptor.toJson();
    expect(json['pluginId'], 'network');
    expect(json['actionId'], 'public_ip');
    expect(json['write'], isTrue);
    expect(json['compatibility'], isA<Map<String, Object?>>());
  });
}
