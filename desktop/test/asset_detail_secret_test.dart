import 'package:dobuilder_app_kit/data/app_database.dart';
import 'package:dobuilder_app_kit/data/password_repository.dart';
import 'package:dobuilder_app_kit/models/password_entry.dart';
import 'package:do_builder/screens/asset_detail_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 密码凭据里的「密钥项」：多行 PEM 默认收起、默认不开放给 CLI，保存前拦住被截断的内容。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  const pem =
      '-----BEGIN RSA PRIVATE KEY-----\n'
      'MIIEowIBAAKCAQEA\n'
      '-----END RSA PRIVATE KEY-----';

  Future<
    ({PasswordRepository repository, PasswordEntry entry, List<bool> finished})
  >
  prepare(WidgetTester tester, {String secret = pem}) async {
    // 表单很长，默认 800×600 的测试窗口会把「自定义选项」挤到屏幕外，
    // 点击会被判为 miss；给一个够高的视口，交互才落在真实位置上。
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);
    final entry = PasswordEntry(
      title: 'GitHub App',
      username: 'DoBuilder2',
      password: '',
      notes: '',
      options: [
        PasswordOption(key: 'private_key', value: secret, secret: true),
      ],
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    // 先落一行，页面保存走的是 update；更新一条不存在的记录看不出效果。
    final id = await repository.insert(entry);
    final stored = entry.copyWith(id: id);
    final finished = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssetDetailView(
            repository: repository,
            entry: stored,
            onBack: () {},
            onFinished: () => finished.add(true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (repository: repository, entry: stored, finished: finished);
  }

  Finder secretField() => find.byWidgetPredicate(
    (widget) =>
        widget is TextField &&
        (widget.decoration?.hintText?.startsWith('粘贴 PEM') ?? false),
  );

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('密钥项默认收起，内容不出现在界面上', (tester) async {
    await prepare(tester);

    expect(find.text('密钥'), findsOneWidget);
    expect(find.textContaining('已收起'), findsOneWidget);
    // 收起时连输入框都不建，别人看屏幕看不到私钥内容。
    expect(find.textContaining('BEGIN RSA PRIVATE KEY'), findsNothing);

    await tapVisible(tester, find.text('展开编辑'));
    expect(secretField(), findsOneWidget);
    expect(find.textContaining('BEGIN RSA PRIVATE KEY'), findsOneWidget);
  });

  testWidgets('被截断的 PEM 保存时被拦住，不写库', (tester) async {
    final env = await prepare(tester);

    await tapVisible(tester, find.text('展开编辑'));
    await tester.enterText(
      secretField(),
      '-----BEGIN RSA PRIVATE KEY-----\nMIIEow',
    );
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    final save = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('缺少'), findsWidgets);
    expect(env.finished, isEmpty);
    // 库里仍是原来那份完整密钥，被截断的内容没有落盘。
    final stored = (await env.repository.list()).single;
    expect(stored.options.single.value, pem);
  });

  testWidgets('完整 PEM 可以保存，密钥项仍保留 secret 标记', (tester) async {
    final env = await prepare(tester);

    await tapVisible(tester, find.text('展开编辑'));
    await tester.enterText(secretField(), '  $pem\r\n');
    await tester.pump();
    // 输入框获得焦点后光标一直闪，pumpAndSettle 永远等不到静止；先取消焦点。
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    final save = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    for (var index = 0; index < 20; index++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(env.finished, isNotEmpty);
    final saved = (await env.repository.list()).single;
    expect(saved.options.single.secret, isTrue);
    // 保存前统一换行并去掉首尾空白。
    expect(saved.options.single.value, pem);
  });

  testWidgets('密钥项开启 CLI 读取后保存为 cliReadable', (tester) async {
    final env = await prepare(tester);

    await tapVisible(
      tester,
      find.byTooltip('允许 CLI 用 5 分钟 secret keypass 读取这个密钥项'),
    );
    expect(find.text('密钥 · CLI 可读'), findsOneWidget);

    final save = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    await tester.tap(save);
    for (var index = 0; index < 20; index++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(env.finished, isNotEmpty);
    final saved = (await env.repository.list()).single;
    expect(saved.options.single.secret, isTrue);
    expect(saved.options.single.cliReadable, isTrue);
  });
}
