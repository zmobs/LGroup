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

  /// 把一个分组整体改名；[to] 为空串表示移入「未分组」。
  ///
  /// 用一条 SQL 改完，不依赖页面当前加载的列表：搜索过滤时列表只是全集
  /// 的子集，按子集逐条更新会把同一个分组的账号拆成两组。分组只影响列表
  /// 组织，因此不动 `updated_at`。
  Future<int> moveGroup({required String from, required String to}) {
    return _db.update(
      'password_entries',
      <String, Object?>{'group_name': to},
      where: 'group_name = ?',
      whereArgs: [from],
    );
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
