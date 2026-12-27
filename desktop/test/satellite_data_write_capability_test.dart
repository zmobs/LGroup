import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/agent/delegated_capability_roles.dart';
import 'package:lgroup_app_kit/services/chat/bot_capability_catalog.dart';
import 'package:lgroup_app_kit/services/chat/bot_write_policy.dart';
import 'package:lgroup_capability_core/capability_core.dart';
import 'package:lgroup_chat_core/lgroup_chat_core.dart';

/// 分身写能力的契约门禁：目录、canonical 映射、服务端白名单与写策略必须一致。
void main() {
  test('写能力目录与 canonical 映射一一对应且默认关闭', () {
    for (final id in kPrimaryDataWriteCapabilities) {
      expect(canonicalCapabilityId(id), id);
    }
    for (final id in <String>['vault.entry.create', 'library.import']) {
      final info = botCapabilityInfo(id);
      expect(info, isNotNull, reason: '缺少能力目录项：$id');
      expect(info!.enabledByDefault, isFalse, reason: '$id 必须默认关闭');
      expect(sharedCapabilitySpec(id), isNotNull, reason: '缺少共享 spec：$id');
      expect(sharedCapabilitySpec(id)!.write, isTrue);
      expect(kCanonicalCapabilityIds[id], canonicalCapabilityId(id));
      expect(isDelegatedHostCapability(id), isTrue);
    }
    expect(
      botCapabilityInfo('vault.entry.create')!.risk,
      BotCapabilityRisk.sensitive,
    );
    expect(botCapabilityInfo('library.import')!.risk, BotCapabilityRisk.write);
  });

  test('写策略：两项写能力始终需要本机确认', () {
    for (final id in <String>['vault.entry.create', 'library.import']) {
      expect(BotWritePolicy.alwaysConfirmActionIds.contains(id), isTrue);
      expect(BotWritePolicy.everyTimeConfirmActionIds.contains(id), isTrue);
      expect(BotWritePolicy.supportedApprovableActionIds.contains(id), isFalse);
    }
  });

  test('服务端数据写白名单与 chat_core 一致', () {
    final server = File(
      '${Directory.current.parent.path}/lg-server/src/room_data_write.ts',
    );
    if (!server.existsSync()) return; // 公开仓单独检出时跳过
    final source = server.readAsStringSync();
    for (final id in kPrimaryDataWriteCapabilities) {
      expect(source.contains("'$id'"), isTrue, reason: '服务端缺少白名单：$id');
    }
    for (final frame in <String>[
      DataWriteFrame.write,
      DataWriteFrame.writeResult,
      DataWriteFrame.uploadBegin,
      DataWriteFrame.uploadChunk,
      DataWriteFrame.uploadFinish,
      DataWriteFrame.uploadAck,
      DataWriteFrame.uploadResult,
      DataWriteFrame.terminalKeyGet,
      DataWriteFrame.terminalKeyResult,
    ]) {
      expect(source.contains("'$frame'"), isTrue, reason: '服务端缺少帧：$frame');
    }
  });
}
