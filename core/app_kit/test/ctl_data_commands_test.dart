import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_config.dart';
import 'package:lgroup_app_kit/data/diary_repository.dart';
import 'package:lgroup_app_kit/services/ctl/ctl_command_registry.dart';
import 'package:lgroup_app_kit/services/ctl/data_ctl_commands.dart';
import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';

Future<Map<String, Object?>> _run(
  CtlCommandRegistry registry,
  String name, {
  Map<String, Object?> args = const <String, Object?>{},
  bool confirmed = false,
  bool unlocked = true,
  Directory? dir,
}) {
  return registry.execute(
    name: name,
    args: args,
    confirmed: confirmed,
    force: false,
    dryRun: false,
    dataDirectory: dir ?? Directory.systemTemp,
    vaultUnlocked: unlocked,
    accountLoggedIn: false,
  );
}

void main() {
  test('diary save/get/list/search through registry', () async {
    final dataDir = await Directory.systemTemp.createTemp('lg_ctl_diary_');
    addTearDown(() => dataDir.delete(recursive: true));
    final diaryDir = Directory('${dataDir.path}/diary');
    final registry = CtlCommandRegistry()
      ..registerAll(
        buildDiaryCtlCommands(() => DiaryRepository(diaryDir), () => null),
      );
    expect(
      () => _run(
        registry,
        'diary.get',
        args: <String, Object?>{'date': '2026-12-27'},
        unlocked: false,
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.vaultLocked,
        ),
      ),
    );
    expect(
      () => _run(
        registry,
        'diary.save',
        args: <String, Object?>{'date': '2026-12-27', 'text': 'hello'},
      ),
      throwsA(
        isA<CtlException>().having(
          (e) => e.code,
          'code',
          CtlErrorCodes.confirmationRequired,
        ),
      ),
    );
    await _run(
      registry,
      'diary.save',
      args: <String, Object?>{'date': '2026-12-27', 'text': 'hello'},
      confirmed: true,
      dir: dataDir,
    );
    final got = await _run(
      registry,
      'diary.get',
      args: <String, Object?>{'date': '2026-12-27'},
      dir: dataDir,
    );
    expect(got['content'], contains('hello'));
    final listed = await _run(registry, 'diary.list', dir: dataDir);
    expect(listed['dates'], contains('2026-12-27'));
    final searched = await _run(
      registry,
      'diary.search',
      args: <String, Object?>{'keyword': 'hello'},
      dir: dataDir,
    );
    expect((searched['hits'] as List), isNotEmpty);
  });

  test('settings get/set safe keys', () async {
    final root = await Directory.systemTemp.createTemp('lg_ctl_cfg_');
    addTearDown(() => root.delete(recursive: true));
    final app = AppConfig(rootDirectory: root);
    final registry = CtlCommandRegistry()
      ..registerAll(buildSettingsCtlCommands(config: app));
    await _run(
      registry,
      'settings.set',
      args: <String, Object?>{'key': 'themeMode', 'value': 'dark'},
      confirmed: true,
    );
    final got = await _run(
      registry,
      'settings.get',
      args: <String, Object?>{'key': 'themeMode'},
    );
    expect(got['themeMode'], 'dark');
    expect(
      () => _run(
        registry,
        'settings.set',
        args: <String, Object?>{'key': 'themeMode', 'value': 'neon'},
        confirmed: true,
      ),
      throwsA(isA<CtlException>()),
    );
  });
}
