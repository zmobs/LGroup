import 'dart:io';

import 'package:dobuilder_app_kit/core/agent_platforms.dart';
import 'package:dobuilder_app_kit/core/terminal_platforms.dart';
import 'package:flutter_test/flutter_test.dart';

/// 平台目录客户端/服务端各存一份，靠这条测试守住 id 集合一致。
///
/// 服务端是最终校验方；客户端只负责展示与置灰。任何一边新增平台而另一边
/// 忘了跟，都会在这里失败，而不是等到用户建名额时才暴露。
void main() {
  test('客户端平台目录与 server/src/platforms.ts 的 id 集合一致', () {
    // 服务端已拆到独立仓库（同级目录 ../lg-server）；公开仓单独检出时跳过。
    final serverFile = File('../lg-server/src/platforms.ts');
    if (!serverFile.existsSync()) {
      return;
    }
    final source = serverFile.readAsStringSync();
    final serverIds = <String>{
      for (final match in RegExp(r"id:\s*'([a-z]+)'").allMatches(source))
        match.group(1)!,
    };
    final clientIds = <String>{
      for (final platform in kAgentPlatforms) platform.id,
    };
    expect(clientIds, isNotEmpty);
    expect(clientIds, serverIds, reason: '客户端与服务端的平台目录必须保持同一组 id');
  });

  test('终端页展示的终端平台都在服务端目录里', () {
    final serverFile = File('../lg-server/src/platforms.ts');
    if (!serverFile.existsSync()) {
      return;
    }
    final source = serverFile.readAsStringSync();
    final serverIds = <String>{
      for (final match in RegExp(r"id:\s*'([a-z]+)'").allMatches(source))
        match.group(1)!,
    };
    // kTerminalPlatforms 是展示目录（含主终端/分身两种 role），可以只取
    // 服务端目录的子集，但绝不能出现服务端不认识、新建名额会被拒绝的 id。
    final displayIds = <String>{
      for (final platform in kTerminalPlatforms) platform.id,
    };
    expect(
      displayIds.difference(serverIds),
      isEmpty,
      reason: '展示目录里的平台 id 必须都能通过服务端 readPlatform 校验',
    );
  });
}
