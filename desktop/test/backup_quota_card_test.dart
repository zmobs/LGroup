import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/widgets/backup_quota_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows total, used, free and a usage bar', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BackupQuotaCard(
            quota: const BaiduDriveQuota(
              total: 1073741824,
              used: 536870912,
              free: 536870912,
            ),
            loading: false,
            error: null,
            onRefresh: () {},
          ),
        ),
      ),
    );

    expect(find.text('网盘空间'), findsOneWidget);
    expect(find.textContaining('已用 512 MB'), findsOneWidget);
    expect(find.textContaining('共 1.0 GB'), findsOneWidget);
    expect(find.textContaining('剩余 512 MB'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  testWidgets('shows refresh failure and expiry warning', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BackupQuotaCard(
            quota: const BaiduDriveQuota(
              total: 100,
              used: 100,
              free: 0,
              expireSoon: true,
            ),
            loading: false,
            error: '请求过于频繁',
            onRefresh: () {},
          ),
        ),
      ),
    );

    expect(find.textContaining('容量查询失败：请求过于频繁'), findsOneWidget);
    expect(find.text('7 天内有容量到期'), findsOneWidget);
  });
}
