import 'dart:io';

import 'package:dobuilder_app_kit/data/diary_repository.dart';
import 'package:dobuilder_app_kit/models/terminal_slot.dart';
import 'package:dobuilder_app_kit/services/data_query/data_query_executor.dart';
import 'package:dobuilder_app_kit/services/data_query/diary_query_executor.dart';
import 'package:dobuilder_app_kit/services/data_query/terminal_set_authorizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  late DiaryRepository repository;
  late DiaryQueryExecutor executor;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('diary_query_');
    repository = DiaryRepository(directory);
    executor = DiaryQueryExecutor(
      repository: repository,
      authorize: (id) async => id == 'allowed',
      maxEntries: 3,
      maxContentChars: 40,
      maxScanDays: 2,
    );
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<void> writeEntry(String date, String content) async {
    await repository.save(date, content);
  }

  Future<void> writeLegacy(String date, String content) async {
    await File(p.join(directory.path, '$date.md')).writeAsString(content);
  }

  test('未授权 / 空发起方一律 denied，且不读日记', () async {
    await writeEntry('2026-12-10', '# 秘密\n内容');
    for (final id in <String>['', 'stranger']) {
      final result = await executor.query(op: 'list', requesterTerminalId: id);
      expect(result, <String, Object?>{
        'ok': false,
        'code': DataQueryErrorCodes.denied,
      });
    }
  });

  test('list 按日期倒序、限条数、取标题，不返回本地路径', () async {
    await writeEntry('2026-12-08', '# 周一\nA');
    await writeLegacy('2026-12-09', '# 周二\nB');
    await writeEntry('2026-12-10', '无标题正文\nC');
    await writeEntry('2026-12-11', '# 周四\nD');

    final result = await executor.query(
      op: 'list',
      requesterTerminalId: 'allowed',
      args: <String, dynamic>{'limit': 99},
    );
    expect(result['ok'], isTrue);
    expect(result['count'], 3);
    expect(result['truncated'], isTrue);
    final entries = result['entries'] as List;
    expect(entries.map((e) => (e as Map)['id']).toList(), <String>[
      '2026-12-11',
      '2026-12-10',
      '2026-12-09',
    ]);
    expect((entries[1] as Map)['title'], '无标题正文');
    expect(result.toString(), isNot(contains(directory.path)));
  });

  test('get 带日期校验、正文截断与 not_found', () async {
    await writeEntry('2026-12-10', '# 标题\n${'x' * 80}');

    final ok = await executor.query(
      op: 'get',
      requesterTerminalId: 'allowed',
      args: <String, dynamic>{'id': '2026-12-10'},
    );
    expect(ok['ok'], isTrue);
    expect(ok['id'], '2026-12-10');
    expect(ok['truncated'], isTrue);
    expect((ok['content'] as String).length, 40);

    for (final bad in <Object?>['../2026-12-10', 'd_1', '2026-13-40', 42]) {
      expect(
        await executor.query(
          op: 'get',
          requesterTerminalId: 'allowed',
          args: <String, dynamic>{'id': bad},
        ),
        <String, Object?>{'ok': false, 'code': DataQueryErrorCodes.notFound},
      );
    }

    expect(
      await executor.query(
        op: 'get',
        requesterTerminalId: 'allowed',
        args: <String, dynamic>{'id': '2026-01-01'},
      ),
      <String, Object?>{'ok': false, 'code': DataQueryErrorCodes.notFound},
    );
  });

  test('search 大小写不敏感、给摘要、受扫描天数与条数限制', () async {
    await writeLegacy('2026-12-08', '# 旧\nDOBUILDER 命中');
    await writeEntry('2026-12-09', '# 昨\nDobuilder yesterday');
    await writeEntry('2026-12-10', '# 今\ndobuilder today');

    final result = await executor.query(
      op: 'search',
      requesterTerminalId: 'allowed',
      args: <String, dynamic>{'keyword': 'dobuilder', 'limit': 1},
    );
    expect(result['ok'], isTrue);
    expect(result['count'], 1);
    expect(result['truncated'], isTrue);
    final hits = result['hits'] as List;
    expect((hits.single as Map)['id'], '2026-12-10');
    expect((hits.single as Map)['snippet'], contains('dobuilder'));

    final badKeyword = await executor.query(
      op: 'search',
      requesterTerminalId: 'allowed',
      args: <String, dynamic>{'keyword': '  '},
    );
    expect(badKeyword['code'], DataQueryErrorCodes.notFound);
  });

  test('search 覆盖资料条目的额外文档', () async {
    await writeEntry('2026-12-09', '# 前天\n没有关键词');
    await writeEntry('2026-12-10', '# 今天\n正文里没有');
    final pageDirectory = Directory(
      p.join(directory.path, '2026-12-10', 'pages', 'pg_s1'),
    );
    await pageDirectory.create(recursive: true);
    await File(p.join(pageDirectory.path, 'content.md'))
        .writeAsString('<!-- page id="pg_s1" title="资料条目" -->\n主文档\n');
    await File(p.join(pageDirectory.path, '说明.md'))
        .writeAsString('# 说明\n寻找 关键X 内容');

    final result = await executor.query(
      op: 'search',
      requesterTerminalId: 'allowed',
      args: <String, dynamic>{'keyword': '关键x'},
    );
    expect(result['ok'], isTrue);
    expect(result['count'], 1);
    final hit = (result['hits'] as List).single as Map;
    expect(hit['date'], '2026-12-10');
    expect(hit['title'], '资料条目');
    expect(hit['doc'], '说明.md');
    expect(hit['segment'], 'pg_s1');
  });

  test('未声明的 op 收敛成 invalid_op，目录缺失不抛异常', () async {
    expect(
      await executor.query(op: 'backup', requesterTerminalId: 'allowed'),
      <String, Object?>{'ok': false, 'code': DataQueryErrorCodes.invalidOp},
    );
    // 目录被删掉后 entryDates 仍安全返回空集，不抛异常。
    await directory.delete(recursive: true);
    expect(
      await executor.query(op: 'list', requesterTerminalId: 'allowed'),
      <String, Object?>{
        'ok': true,
        'entries': <Object?>[],
        'count': 0,
        'truncated': false,
      },
    );
  });
  test('名额授权：已认领、未撤销且非本机才进允许集合', () {
    TerminalSlot slot(String id, {DateTime? revoked}) => TerminalSlot(
      id: 'slot_$id',
      label: id,
      platform: 'ohos',
      isPrimary: false,
      terminalId: id,
      online: revoked == null,
      status: revoked == null
          ? TerminalSlotStatus.online
          : TerminalSlotStatus.revoked,
      revokedAt: revoked,
    );

    expect(
      allowedTerminalIdsFromSlots(<TerminalSlot>[
        slot('worker'),
        slot('self'),
        slot('gone', revoked: DateTime(2026)),
        slot(''),
      ], 'self'),
      <String>{'worker'},
    );
  });

  test('授权器：空 id 拒绝、名额读取失败时沿用快照、失效后重读', () async {
    var calls = 0;
    var allowed = <String>{'worker'};
    var fail = false;
    var now = DateTime(2026, 12, 10, 12);
    final authorizer = TerminalSetAuthorizer(
      loadAllowed: () async {
        calls++;
        if (fail) {
          throw StateError('offline');
        }
        return allowed;
      },
      clock: () => now,
    );

    expect(await authorizer.allows(''), isFalse);
    expect(calls, 0);
    expect(await authorizer.allows('worker'), isTrue);
    expect(await authorizer.allows('worker'), isTrue);
    expect(calls, 1); // TTL 内命中缓存

    now = now.add(const Duration(minutes: 2));
    fail = true;
    expect(await authorizer.allows('worker'), isTrue); // 读失败沿用旧快照
    expect(calls, 2);

    fail = false;
    allowed = <String>{'next'};
    authorizer.invalidate();
    expect(await authorizer.allows('worker'), isFalse);
    expect(await authorizer.allows('next'), isTrue);
    expect(calls, 3);
  });
}
