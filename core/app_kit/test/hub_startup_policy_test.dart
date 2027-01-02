import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/nav_sections.dart';
import 'package:lgroup_app_kit/services/hub/hub_startup_policy.dart';

void main() {
  test('固定 Hub 模式：使用 Hub 客户端并仅保留可选云端基础设施', () {
    const policy = HubStartupPolicy();

    expect(policy.useHubClient, isTrue);
    // 账号 / 应用市场 / 插件同步仍允许作为可选基础设施运行。
    expect(policy.startOptionalCloudInfra, isTrue);
  });

  test('Hub 模式聊天与分身相关分区不因云端账号未登录被阻断', () {
    const policy = HubStartupPolicy();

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
