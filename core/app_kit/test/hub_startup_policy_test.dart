import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/services/hub/hub_startup_policy.dart';

void main() {
  test('Hub 模式不启动旧云端代理、账号聊天驱动、云端监督器与旧 LAN 直连', () {
    const policy = HubStartupPolicy(hubEnabled: true);

    expect(policy.useHubClient, isTrue);
    expect(policy.startRemoteBotAgent, isFalse);
    expect(policy.startAccountChatDriver, isFalse);
    expect(policy.startLegacyCloudNetworkSupervisor, isFalse);
    expect(policy.startLegacyLanDirectCoordinator, isFalse);
    expect(policy.attachCloudChatToAccountStore, isFalse);
    expect(policy.registerCloudSessionMetrics, isFalse);
    expect(policy.registerSharedRoomChannel, isFalse);
    // 账号 / 应用市场 / 插件同步仍允许作为可选基础设施运行。
    expect(policy.startOptionalCloudInfra, isTrue);
  });

  test('Hub 模式聊天与分身相关分区不因云端账号未登录被阻断', () {
    const policy = HubStartupPolicy(hubEnabled: true);

    for (final id in const <NavSectionId>[
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.terminalPlatforms,
    ]) {
      expect(
        policy.sectionRequiresCloudAccount(requiresAccount: true, id: id),
        isFalse,
        reason: '$id 应走 Hub / peer Link，而不是云端账号门禁',
      );
    }
    // 不需要账号的分区仍不需要；云端旧房间入口保持原语义。
    expect(
      policy.sectionRequiresCloudAccount(
        requiresAccount: false,
        id: NavSectionId.diary,
      ),
      isFalse,
    );
    expect(
      policy.sectionRequiresCloudAccount(
        requiresAccount: true,
        id: NavSectionId.cloudRooms,
      ),
      isTrue,
    );
  });

  test('显式 hub.enabled=false 时旧云端模式启动行为不回归', () {
    const policy = HubStartupPolicy(hubEnabled: false);

    expect(policy.useHubClient, isFalse);
    expect(policy.startRemoteBotAgent, isTrue);
    expect(policy.startAccountChatDriver, isTrue);
    expect(policy.startLegacyCloudNetworkSupervisor, isTrue);
    expect(policy.startLegacyLanDirectCoordinator, isTrue);
    expect(policy.attachCloudChatToAccountStore, isTrue);
    expect(policy.registerCloudSessionMetrics, isTrue);
    expect(policy.registerSharedRoomChannel, isTrue);
    expect(policy.startOptionalCloudInfra, isTrue);
    for (final id in const <NavSectionId>[
      NavSectionId.cloud,
      NavSectionId.satelliteDialog,
      NavSectionId.terminalPlatforms,
    ]) {
      expect(
        policy.sectionRequiresCloudAccount(requiresAccount: true, id: id),
        isTrue,
      );
    }
  });

  test('可选云端基础设施不可达只记录错误，不向上抛、不阻塞 Hub', () async {
    Object? seenError;
    StackTrace? seenStack;
    final stopwatch = Stopwatch()..start();

    await runOptionalCloudInfra(
      () async => throw const SocketException('cloud unreachable'),
      onError: (error, stackTrace) {
        seenError = error;
        seenStack = stackTrace;
      },
    );

    stopwatch.stop();
    expect(seenError, isA<SocketException>());
    expect(seenStack, isNotNull);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('可选云端基础设施成功路径正常完成', () async {
    var ran = false;
    Object? seenError;

    await runOptionalCloudInfra(() async {
      ran = true;
    }, onError: (error, _) => seenError = error);

    expect(ran, isTrue);
    expect(seenError, isNull);
  });
}
