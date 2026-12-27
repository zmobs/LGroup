import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

import '../../core/app_logger.dart';

typedef CtlHandler = Future<Map<String, Object?>> Function(
  CtlInvokeContext context,
);

typedef CtlVaultGrantValidator = Future<void> Function(
  String? token, {
  required bool requireWrite,
});

class CtlCommand {
  const CtlCommand({required this.descriptor, required this.handler});

  final CtlCommandDescriptor descriptor;
  final CtlHandler handler;
}

class CtlInvokeContext {
  const CtlInvokeContext({
    required this.dataDirectory,
    required this.args,
    required this.confirmed,
    required this.force,
    required this.dryRun,
    required this.vaultUnlocked,
    required this.accountLoggedIn,
  });

  final Directory dataDirectory;
  final Map<String, Object?> args;
  final bool confirmed;
  final bool force;
  final bool dryRun;
  final bool vaultUnlocked;
  final bool accountLoggedIn;

  String? stringArg(String key) =>
      args[key] is String ? args[key]! as String : null;
  int? intArg(String key) => args[key] is int ? args[key]! as int : null;
  bool boolArg(String key, {bool fallback = false}) =>
      args[key] is bool ? args[key]! as bool : fallback;
  List<String> positional() {
    final raw = args['positional'];
    if (raw is! List) {
      return const <String>[];
    }
    return <String>[
      for (final item in raw)
        if (item is String) item,
    ];
  }
}

/// 主终端本机 CLI 命令注册表：校验、风险确认、解锁/登录前置与异常归一。
class CtlCommandRegistry {
  final Map<String, CtlCommand> _commands = <String, CtlCommand>{};

  CtlVaultGrantValidator? _vaultGrantValidator;

  void setVaultGrantValidator(CtlVaultGrantValidator? validator) {
    _vaultGrantValidator = validator;
  }

  void register(CtlCommand command) {
    final d = command.descriptor;
    final pattern = RegExp(r'^[a-z][a-zA-Z0-9]*\.[a-z][a-zA-Z0-9.]*$');
    if (!pattern.hasMatch(d.name)) {
      throw StateError('Ctl 命令名不合法：${d.name}');
    }
    if (d.summary.trim().isEmpty) {
      throw StateError('Ctl 命令缺少摘要：${d.name}');
    }
    if (_commands.containsKey(d.name)) {
      throw StateError('Ctl 命令重复注册：${d.name}');
    }
    _commands[d.name] = command;
  }

  void registerAll(Iterable<CtlCommand> commands) {
    for (final command in commands) {
      register(command);
    }
  }

  void unregisterAll(Iterable<String> names) {
    for (final name in names) {
      _commands.remove(name);
    }
  }

  bool contains(String name) => _commands.containsKey(name);

  List<CtlCommandDescriptor> descriptors() => <CtlCommandDescriptor>[
    for (final c in _commands.values) c.descriptor,
  ];

  CtlCommandDescriptor? descriptorOf(String name) =>
      _commands[name]?.descriptor;

  Future<Map<String, Object?>> execute({
    required String name,
    required Map<String, Object?> args,
    required bool confirmed,
    required bool force,
    required bool dryRun,
    required Directory dataDirectory,
    required bool vaultUnlocked,
    required bool accountLoggedIn,
    String? grantToken,
  }) async {
    final command = _commands[name];
    if (command == null) {
      throw CtlException(CtlErrorCodes.unknownCommand, '未知命令：$name');
    }
    final d = command.descriptor;
    final invalid = validateCtlArgs(d.params, args);
    if (invalid != null) {
      throw CtlException(CtlErrorCodes.invalidArgs, invalid);
    }
    if (d.requiresUnlock && !vaultUnlocked) {
      throw const CtlException(
        CtlErrorCodes.vaultLocked,
        '保险箱尚未解锁',
        hint: '请先在 LGroup 界面解锁保险箱，再重试该命令',
      );
    }
    if (d.requiresAccount && !accountLoggedIn) {
      throw const CtlException(
        CtlErrorCodes.accountRequired,
        '尚未登录账号：敏感 CLI 需要登录状态下由用户授权',
      );
    }
    if (d.requiresVaultGrant) {
      final validator = _vaultGrantValidator;
      if (validator == null) {
        throw const CtlException(CtlErrorCodes.notReady, '敏感 CLI 授权校验尚未就绪');
      }
      await validator(grantToken, requireWrite: d.risk != CtlRisk.read);
    }
    if (d.risk != CtlRisk.read) {
      if (!(dryRun && d.supportsDryRun)) {
        if (!confirmed) {
          throw const CtlException(
            CtlErrorCodes.confirmationRequired,
            '该命令为写入/高危操作，需要确认',
            hint: '确认执行请加 --yes；高危命令还需 --force',
          );
        }
        if (d.risk == CtlRisk.destructive && !force) {
          throw const CtlException(
            CtlErrorCodes.confirmationRequired,
            '高危命令需要 --yes --force',
          );
        }
      }
    }
    final context = CtlInvokeContext(
      dataDirectory: dataDirectory,
      args: args,
      confirmed: confirmed,
      force: force,
      dryRun: dryRun,
      vaultUnlocked: vaultUnlocked,
      accountLoggedIn: accountLoggedIn,
    );
    try {
      return await command.handler(context);
    } on CtlException {
      rethrow;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Ctl',
        '命令执行失败 $name',
        error: error,
        stackTrace: stackTrace,
      );
      throw const CtlException(CtlErrorCodes.internal, '命令执行失败');
    }
  }
}
