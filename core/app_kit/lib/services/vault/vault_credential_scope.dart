import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../data/password_repository.dart';

/// 当前解锁会话的密码凭据仓库作用域。
///
/// [PasswordRepository] 只在保险箱解锁后存在，而 `BotCapabilities` 在应用
/// 启动时就要构造，所以用 attach / detach 的静态作用域桥接（与
/// `AutoBackupScheduler` 暴露 `backupService` 的接法一致）。锁箱时 detach，
/// 依赖它的机器人动作自然返回「未解锁」而不是崩溃。
class VaultCredentialScope {
  VaultCredentialScope._();

  static final VaultCredentialScope instance = VaultCredentialScope._();

  PasswordRepository? _repository;
  Database? _database;

  /// 解锁成功后挂上当前会话的仓库；重复解锁会覆盖旧引用。
  ///
  /// [database] 为当前解锁会话的 SQLCipher 连接，供插件专属存储与身份依据
  /// 仓库使用；测试只测密码凭据时可不传。
  void attach(PasswordRepository repository, {Database? database}) {
    _repository = repository;
    _database = database;
  }

  /// 锁箱 / 退出时摘掉引用，凭据读取随之不可用。
  void detach() {
    _repository = null;
    _database = null;
  }

  /// 当前会话的仓库；保险箱未解锁时为 null。
  PasswordRepository? get repository => _repository;

  /// 当前会话的数据库连接；保险箱未解锁时为 null。
  Database? get database => _database;
}
