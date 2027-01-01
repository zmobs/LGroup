import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:lgroup_app_kit/services/vault/vault_gateway.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Database db;
  late PasswordRepository repository;
  final gateway = VaultGateway.instance;

  PasswordEntry entry(String title, {String owner = ''}) {
    final now = DateTime(2026, 1, 1);
    return PasswordEntry(
      title: title,
      username: 'u',
      password: 'p',
      notes: '',
      ownerPlugin: owner,
      createdAt: now,
      updatedAt: now,
    );
  }

  setUp(() async {
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
    VaultCredentialScope.instance.attach(repository, database: db);
  });

  tearDown(() async {
    VaultCredentialScope.instance.detach();
    await db.close();
  });

  test('未解锁时所有入口返回 vault_locked', () async {
    VaultCredentialScope.instance.detach();
    expect(gateway.isUnlocked, isFalse);
    await expectLater(
      gateway.listEntries(VaultCaller.plugin('com.example.a')),
      throwsA(
        isA<VaultApiException>().having((e) => e.code, 'code', 'vault_locked'),
      ),
    );
    await expectLater(
      gateway.createSatelliteEntry(
        VaultCaller.satellite('term_sat'),
        <String, Object?>{'title': 'x'},
      ),
      throwsA(
        isA<VaultApiException>().having((e) => e.code, 'code', 'vault_locked'),
      ),
    );
  });

  test('插件只能看到并操作自己空间内的条目', () async {
    final userId = await repository.insert(entry('用户账号'));
    final otherId = await repository.insert(
      entry('别人插件', owner: 'com.example.b'),
    );
    final callerA = VaultCaller.plugin('com.example.a');
    final saved = await gateway.savePluginEntry(callerA, <String, Object?>{
      'title': '插件条目',
    });
    expect(saved.ownerPlugin, 'com.example.a');

    final listed = await gateway.listEntries(callerA);
    expect(listed.map((e) => e.id), <int?>[saved.id]);
    expect(await gateway.findEntry(callerA, userId), isNull);
    expect(await gateway.findEntry(callerA, otherId), isNull);
    expect(
      () => gateway.savePluginEntry(callerA, <String, Object?>{
        'id': otherId,
        'notes': '越权修改',
      }),
      throwsA(
        isA<VaultApiException>().having((e) => e.code, 'code', 'not_found'),
      ),
    );
    expect(
      () => gateway.deletePluginEntry(callerA, userId),
      throwsA(
        isA<VaultApiException>().having((e) => e.code, 'code', 'not_found'),
      ),
    );
    expect(await repository.findById(userId), isNotNull);
    expect(await repository.findById(otherId), isNotNull);
  });

  test('分身只能向自己的专属空间新增，不能读/改/删，也不进入插件空间', () async {
    final satellite = VaultCaller.satellite('term_sat');
    final created = await gateway.createSatelliteEntry(
      satellite,
      <String, Object?>{
        'title': '分身凭据',
        'username': 'sat',
        'options': <Object?>[
          <String, Object?>{'key': 'pin', 'value': '1234', 'secret': true},
        ],
      },
      approve: (_) async => true,
    );
    expect(created.ownerPlugin, 'satellite:term_sat');

    final plugin = VaultCaller.plugin('com.example.a');
    expect(await gateway.findEntry(plugin, created.id!), isNull);
    expect(await gateway.listEntries(plugin), isEmpty);
    expect(await gateway.findEntry(VaultCaller.cli(), created.id!), isNotNull);

    for (final call in <Future<Object?> Function()>[
      () => gateway.listEntries(satellite),
      () => gateway.findEntry(satellite, created.id!),
      () => gateway.deletePluginEntry(satellite, created.id!),
    ]) {
      await expectLater(
        call(),
        throwsA(
          isA<VaultApiException>().having((e) => e.code, 'code', 'forbidden'),
        ),
      );
    }
    await expectLater(
      gateway.createSatelliteEntry(satellite, <String, Object?>{
        'title': '非法选项',
        'options': <Object?>[
          <String, Object?>{'key': 'x', 'value': 'y', 'cliReadable': true},
        ],
      }, approve: (_) async => true),
      throwsA(
        isA<VaultApiException>().having(
          (e) => e.code,
          'code',
          'invalid_arguments',
        ),
      ),
    );
  });

  test('分身写入需要确认，拒绝时不落库', () async {
    final satellite = VaultCaller.satellite('term_sat');
    await expectLater(
      gateway.createSatelliteEntry(satellite, <String, Object?>{
        'title': '待确认',
      }, approve: (_) async => false),
      throwsA(isA<VaultApiException>().having((e) => e.code, 'code', 'denied')),
    );
    expect(await repository.list(), isEmpty);
  });

  test('用户级 CLI 可访问用户凭据，但新增条目归属用户而非插件/分身', () async {
    final pluginEntry = await repository.insert(
      entry('插件条目', owner: 'com.example.a'),
    );
    final cli = VaultCaller.cli('ctl');
    final listed = await gateway.listEntries(cli);
    expect(listed.map((e) => e.id), contains(pluginEntry));
    final now = DateTime(2026, 1, 2);
    final id = await gateway.addCliEntry(
      cli,
      PasswordEntry(
        title: 'CLI 条目',
        username: '',
        password: '',
        notes: '',
        ownerPlugin: 'satellite:forged',
        createdAt: now,
        updatedAt: now,
      ),
    );
    final saved = await repository.findById(id);
    expect(saved!.ownerPlugin, isEmpty);
    await gateway.deleteCliEntry(cli, id);
    expect(await repository.findById(id), isNull);
  });
}
