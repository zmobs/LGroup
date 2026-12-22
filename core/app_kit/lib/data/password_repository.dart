import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/password_entry.dart';

class PasswordRepository {
  PasswordRepository(this._db);

  final Database _db;

  Future<List<PasswordEntry>> list({String query = ''}) async {
    final keyword = query.trim();
    final searchable = [
      'title',
      'group_name',
      'username',
      'phone',
      'email',
      'website',
      'notes',
      // options 是 JSON 数组文本，LIKE 可以按选项 key 或值命中对应凭据。
      'options',
    ];
    final rows = await _db.query(
      'password_entries',
      where: keyword.isEmpty
          ? null
          : '(${searchable.map((column) => '$column LIKE ?').join(' OR ')})',
      whereArgs: keyword.isEmpty
          ? null
          : List.filled(searchable.length, '%$keyword%'),
      orderBy: 'updated_at DESC',
    );
    return rows.map(PasswordEntry.fromMap).toList();
  }

  /// 按主键读取一条凭据；本机 CLI 查询只走这条路径，避免加载全表。
  Future<PasswordEntry?> findById(int id) async {
    final rows = await _db.query(
      'password_entries',
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return PasswordEntry.fromMap(rows.first);
  }

  Future<int> insert(PasswordEntry entry) {
    return _db.insert('password_entries', entry.toMap());
  }

  Future<void> update(PasswordEntry entry) async {
    await _db.update(
      'password_entries',
      entry.toMap(),
      where: 'id = ?',
      whereArgs: [entry.id],
    );
  }

  Future<void> delete(int id) async {
    await _db.delete('password_entries', where: 'id = ?', whereArgs: [id]);
  }

  /// 用户自建的分组名（含还没有任何凭据的空分组）。
  ///
  /// 兼容历史数据：老库没有 `vault_groups` 表，分组只写在
  /// `password_entries.group_name` 里，这里把两处并集返回，避免老分组在
  /// 升级后「消失」。
  Future<List<String>> groupNames() async {
    final rows = await _db.rawQuery('''
      SELECT name FROM vault_groups
      UNION
      SELECT DISTINCT group_name AS name FROM password_entries
      WHERE group_name != ''
    ''');
    final names = rows.map((row) => row['name'] as String).toList();
    names.sort();
    return names;
  }

  /// 新建一个空分组；同名分组已存在时抛异常（主键冲突）。
  Future<void> createGroup(String name) {
    return _db.insert('vault_groups', <String, Object?>{
      'name': name,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// 把一个分组整体改名；[to] 为空串表示删除分组、移入「未分组」。
  ///
  /// 用一条 SQL 改完，不依赖页面当前加载的列表：搜索过滤时列表只是全集
  /// 的子集，按子集逐条更新会把同一个分组的账号拆成两组。分组只影响列表
  /// 组织，因此不动 `updated_at`。同时同步 `vault_groups` 目录，让空分组
  /// 与组内凭据始终一致；目标分组重名时插入失败，整个事务回滚。
  Future<int> moveGroup({required String from, required String to}) {
    return _db.transaction((txn) async {
      if (to.isEmpty) {
        await txn.delete('vault_groups', where: 'name = ?', whereArgs: [from]);
      } else if (to != from) {
        // 先插目标再删源：目标已存在时抛异常并回滚，源分组不受影响。
        await txn.insert('vault_groups', <String, Object?>{
          'name': to,
          'created_at': DateTime.now().millisecondsSinceEpoch,
        });
        await txn.delete('vault_groups', where: 'name = ?', whereArgs: [from]);
      }
      return txn.update(
        'password_entries',
        <String, Object?>{'group_name': to},
        where: 'group_name = ?',
        whereArgs: [from],
      );
    });
  }

  Future<void> replaceAll(Iterable<PasswordEntry> entries) async {
    await _db.transaction((transaction) async {
      await transaction.delete('password_entries');
      for (final entry in entries) {
        await transaction.insert('password_entries', entry.toMap());
      }
    });
  }
}
