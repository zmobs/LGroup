import 'dart:io';

import 'package:dobuilder_chat_core/dobuilder_chat_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只读查询领域名单在 chat_core 与 server 两处必须一致。
///
/// 无头 worker 侧的 `kDataQueryDomains` 已随内核迁到 dobuilder-agent-worker，
/// 那边另有一条断言守住「agent 直接复用 chat_core 常量」。
void main() {
  test('worker DATA_QUERY_OPS 的 key 与 chat_core 一致', () {
    // 服务端已拆到独立仓库（同级目录 ../lg-server）；公开仓单独检出时跳过。
    final serverFile = File('../lg-server/src/room.ts');
    if (!serverFile.existsSync()) {
      return;
    }
    final source = serverFile.readAsStringSync();
    final block = RegExp(r'const DATA_QUERY_OPS[^{]*\{([\s\S]*?)\};')
        .firstMatch(source);
    expect(block, isNotNull, reason: '找不到 DATA_QUERY_OPS 定义');
    final keys = <String>{
      for (final match in RegExp(
        r'^\s*([a-z]+):',
        multiLine: true,
      ).allMatches(block!.group(1)!))
        match.group(1)!,
    };
    expect(keys, kPrimaryDataQueryDomains);
  });
}
