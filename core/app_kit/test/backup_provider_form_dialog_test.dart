import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/backup/backup_provider.dart';
import 'package:lgroup_app_kit/widgets/backup_provider_form_dialog.dart';

void main() {
  const descriptor = BackupProviderDescriptor(
    kind: 'tencent_cos',
    displayName: '腾讯 COS',
    description: '对象存储备份',
    fields: [
      BackupProviderField(key: 'bucket', label: 'Bucket'),
      BackupProviderField(key: 'secretKey', label: 'SecretKey', secret: true),
    ],
  );

  testWidgets('必填校验贴在输入框下方，通过后才返回配置', (tester) async {
    BackupProviderFormResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showBackupProviderFormDialog(
                  context,
                  descriptor: descriptor,
                  title: '添加腾讯 COS',
                  showDescription: true,
                );
              },
              child: const Text('打开表单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开表单'));
    await tester.pumpAndSettle();

    expect(find.text('对象存储备份'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.text('请填写Bucket'), findsOneWidget);
    expect(find.text('请填写SecretKey'), findsOneWidget);
    expect(result, isNull);
    expect(find.text('添加腾讯 COS'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField).at(0), 'my-bucket');
    await tester.enterText(find.byType(TextFormField).at(1), 'my-secret');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.config['bucket'], 'my-bucket');
    expect(result!.secrets['secretKey'], 'my-secret');
  });

  testWidgets('取消表单返回 null', (tester) async {
    BackupProviderFormResult? result;
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showBackupProviderFormDialog(
                  context,
                  descriptor: descriptor,
                  title: '添加腾讯 COS',
                );
                closed = true;
              },
              child: const Text('打开表单'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开表单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(closed, isTrue);
    expect(result, isNull);
  });
}
