import 'package:lgroup_app_kit/services/vault/vault_cli_usage.dart';
import 'package:lgroup_app_kit/widgets/vault_countdown.dart';
import 'package:lgroup_vault_access_core/vault_access_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

VaultShare _share(String id, String label, {bool secret = false}) {
  return VaultShare(
    id: id,
    entryId: 1,
    key: 'key-$id',
    label: label,
    secret: secret,
  );
}

void main() {
  test('formatVaultRemaining 覆盖天 / 小时 / 分秒与过期', () {
    expect(formatVaultRemaining(const Duration(days: 2, hours: 3)), '2 天 3 小时');
    expect(
      formatVaultRemaining(const Duration(hours: 1, minutes: 5)),
      '1 小时 05 分',
    );
    expect(
      formatVaultRemaining(const Duration(minutes: 2, seconds: 9)),
      '02:09',
    );
    expect(formatVaultRemaining(Duration.zero), '已过期');
    expect(formatVaultRemaining(const Duration(seconds: -1)), '已过期');
  });

  test('单字段提示直接给 get 命令，多字段先 list 再 get', () {
    final now = DateTime(2026, 12, 22, 10);
    final single = buildVaultLlmPrompt(
      executable: r'C:\tools\vault.exe',
      keypassPath: r'C:\data\kp_1.keypass',
      keypassId: 'kp_1',
      shares: <VaultShare>[_share('vsh_a1', 'GitHub · token')],
      expiresAt: now.add(const Duration(minutes: 30)),
      now: now,
    );
    expect(single, contains('分享 ID：kp_1'));
    expect(single, contains('剩余 30:00'));
    expect(single, contains('vsh_a1'));
    expect(single, contains(r'& "C:\tools\vault.exe" get vsh_a1 --json'));
    expect(single, contains(r'--keypass-file "C:\data\kp_1.keypass"'));
    expect(single, isNot(contains('<shareId>')));

    final multi = buildVaultLlmPrompt(
      executable: r'C:\tools\vault.exe',
      keypassPath: r'C:\data\kp_2.keypass',
      keypassId: 'kp_2',
      shares: <VaultShare>[
        _share('vsh_a1', 'GitHub · token'),
        _share('vsh_b2', 'OpenAI · key', secret: true),
      ],
      expiresAt: now.add(const Duration(minutes: 5)),
      now: now,
    );
    expect(multi, contains('可读字段：2 个'));
    expect(multi, contains('list --json'));
    expect(multi, contains('get <shareId> --json'));
    expect(multi, contains('vsh_b2'));
    expect(multi, isNot(contains('dbvk_')));
  });

  testWidgets('VaultCountdownText 活动时按秒倒计时，过期显示已过期', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultCountdownText(
            expiresAt: DateTime.now().add(const Duration(minutes: 2)),
          ),
        ),
      ),
    );
    expect(find.textContaining('剩余 '), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultCountdownText(
            expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
          ),
        ),
      ),
    );
    expect(find.text('已过期'), findsOneWidget);
  });
}
