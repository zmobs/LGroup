import 'package:dobuilder_app_kit/services/capability/device_capability_catalog.dart';
import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 主力端能力手册由设备快照合并而来。这里守住平台兼容性的两个维度：
/// 第一维 hostRoles 来自设备角色（主终端 / 分身），第二维 platforms 来自设备平台。
/// 历史上合并逻辑只取「第一条可用的 spec」，把这两个维度一起丢了。
ChatDeviceStatus _device({
  required String id,
  required ChatDeviceKind kind,
  required String platform,
  required List<String> capabilities,
  List<ChatCapabilitySpec>? capabilitySpecs,
  bool online = true,
}) {
  return ChatDeviceStatus(
    terminalId: id,
    botId: '$id-bot',
    name: id,
    kind: kind,
    platform: platform,
    online: online,
    capabilities: capabilities,
    capabilitySpecs:
        capabilitySpecs ??
        <ChatCapabilitySpec>[
          for (final capability in capabilities)
            ChatCapabilitySpec(id: capability, description: '$capability 说明'),
        ],
  );
}

Map<String, dynamic> _specOf(List<Map<String, dynamic>> catalog, String id) {
  return catalog.firstWhere(
        (entry) => (entry['spec'] as Map)['id'] == id,
      )['spec']
      as Map<String, dynamic>;
}

void main() {
  test('合并后的能力带两个兼容性维度：角色与主终端/分身、平台', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'mac-mini',
        kind: ChatDeviceKind.satellite,
        platform: 'macos',
        capabilities: const <String>['os.info'],
      ),
    ]);
    final spec = _specOf(catalog, 'os.info');
    final restored = CapabilitySpec.fromJson(spec);
    expect(restored.hostRoles, <CapabilityHostRole>{
      CapabilityHostRole.satellite,
    });
    expect(restored.platforms, <String>{'macos'});
  });

  test('同一能力多台设备上报时，两个维度都取并集', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'mac-mini',
        kind: ChatDeviceKind.satellite,
        platform: 'macos',
        capabilities: const <String>['os.info'],
      ),
      _device(
        id: 'linux-nas',
        kind: ChatDeviceKind.satellite,
        platform: 'linux',
        capabilities: const <String>['os.info'],
      ),
      _device(
        id: 'win-main',
        kind: ChatDeviceKind.primary,
        platform: 'windows',
        capabilities: const <String>['os.info'],
      ),
    ]);
    // 按 id 去重后应只有一条。
    expect(catalog, hasLength(1));
    final restored = CapabilitySpec.fromJson(_specOf(catalog, 'os.info'));
    expect(restored.hostRoles, CapabilityHostRole.values.toSet());
    expect(restored.platforms, <String>{'macos', 'linux', 'windows'});
  });

  test('web 端不执行 cube 能力，不计入适用端；无平台时不写 platforms', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'web-console',
        kind: ChatDeviceKind.web,
        platform: '',
        capabilities: const <String>['os.info'],
      ),
    ]);
    final spec = _specOf(catalog, 'os.info');
    final restored = CapabilitySpec.fromJson(spec);
    expect(restored.hostRoles, isEmpty, reason: 'web 不是 cube 执行端');
    expect(restored.platforms, isEmpty, reason: '设备没上报平台时不臆造');
  });

  test('能力自声明平台优先于设备平台，平台不匹配时标为不可用', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'win-main',
        kind: ChatDeviceKind.primary,
        platform: 'windows',
        capabilities: const <String>['os.info'],
        capabilitySpecs: const <ChatCapabilitySpec>[
          ChatCapabilitySpec(
            id: 'os.info',
            description: '设备信息',
            platforms: <String>['macos'],
          ),
        ],
      ),
    ]);
    final entry = catalog.single;
    final availability = entry['availability'] as Map;
    expect(availability['available'], isFalse);
    expect(availability['reason'], CapabilityErrorCodes.unsupportedPlatform);
    expect(availability['hint'], contains('不支持'));
    final restored = CapabilitySpec.fromJson(
      entry['spec'] as Map<String, dynamic>,
    );
    expect(restored.platforms, <String>{'macos'});
  });

  test('多台设备上报同一能力时，自声明并集覆盖设备平台反推', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'mac-mini',
        kind: ChatDeviceKind.satellite,
        platform: 'macos',
        capabilities: const <String>['os.info'],
        capabilitySpecs: const <ChatCapabilitySpec>[
          ChatCapabilitySpec(
            id: 'os.info',
            description: '设备信息',
            platforms: <String>['macos', 'windows'],
          ),
        ],
      ),
      _device(
        id: 'linux-nas',
        kind: ChatDeviceKind.satellite,
        platform: 'linux',
        capabilities: const <String>['os.info'],
        capabilitySpecs: const <ChatCapabilitySpec>[
          ChatCapabilitySpec(id: 'os.info', description: '设备信息'),
        ],
      ),
    ]);
    expect(catalog, hasLength(1));
    final restored = CapabilitySpec.fromJson(
      catalog.single['spec'] as Map<String, dynamic>,
    );
    expect(restored.platforms, <String>{'macos', 'windows'});
  });

  test('离线设备仍出现在目录里，只是标为不可用；兼容性维度照常保留', () {
    final catalog = capabilityCatalogFromDevices(<ChatDeviceStatus>[
      _device(
        id: 'mac-mini',
        kind: ChatDeviceKind.satellite,
        platform: 'macos',
        capabilities: const <String>['os.info'],
        online: false,
      ),
    ]);
    final entry = catalog.single;
    expect((entry['availability'] as Map)['available'], isFalse);
    final restored = CapabilitySpec.fromJson(
      entry['spec'] as Map<String, dynamic>,
    );
    expect(restored.hostRoles, <CapabilityHostRole>{
      CapabilityHostRole.satellite,
    });
  });
}
