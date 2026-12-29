import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/app_catalog_fixture.dart';

void main() {
  group('splitArgs 参数拆分', () {
    test('空格分隔的参数被拆成独立元素', () {
      expect(AppManagerService.splitArgs('/S /verysilent'), <String>[
        '/S',
        '/verysilent',
      ]);
    });

    test('双引号包裹的含空格路径保持为一个参数', () {
      expect(
        AppManagerService.splitArgs(r'/S /D="C:\Program Files\RustDesk"'),
        <String>['/S', r'/D=C:\Program Files\RustDesk'],
      );
    });

    test('Windows 路径里的反斜杠不被当成转义', () {
      expect(
        AppManagerService.splitArgs(r'/installpath:C:\Tools\RustDesk'),
        <String>[r'/installpath:C:\Tools\RustDesk'],
      );
    });

    test('引号内的转义引号被正确还原', () {
      expect(AppManagerService.splitArgs(r'/MSG="say \"hi\""'), <String>[
        '/MSG=say "hi"',
      ]);
    });

    test('多余空白与空串产生空列表', () {
      expect(AppManagerService.splitArgs('   '), isEmpty);
      expect(AppManagerService.splitArgs(''), isEmpty);
    });
  });

  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_apps_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('安装包配置按应用保存并读回，不串到其他应用', () async {
    final service = AppManagerService(dataDirectory);
    expect((await service.loadInstaller('rustdesk')).installerPath, isEmpty);

    await service.saveInstaller(
      'rustdesk',
      const AppInstallerConfig(
        installerPath: r'D:\packages\rustdesk.exe',
        silentArgs: '/S',
      ),
      platform: AppPlatforms.win64,
    );

    final loaded = await service.loadInstaller('rustdesk');
    expect(loaded.installerPath, r'D:\packages\rustdesk.exe');
    expect(loaded.silentArgs, '/S');
    expect((await service.loadInstaller('other')).installerPath, isEmpty);
  }, skip: !Platform.isWindows);

  test('运行选项按应用保存，且不覆盖安装包配置', () async {
    final service = AppManagerService(dataDirectory);
    expect(
      (await service.loadRuntimeOptions('workbuddy')).skipPermissions,
      isFalse,
    );

    await service.saveInstaller(
      'workbuddy',
      const AppInstallerConfig(installerPath: 'apps/installers/workbuddy.dmg'),
      platform: AppPlatforms.mac64,
    );
    await service.saveRuntimeOptions(
      'workbuddy',
      const AppRuntimeOptions(
        skipPermissions: true,
        resumeSession: true,
        sessionId: 'sess_123',
        workingDirectory: r'D:\workers\demo',
      ),
    );

    final options = await service.loadRuntimeOptions('workbuddy');
    expect(options.skipPermissions, isTrue);
    expect(options.resumeSession, isTrue);
    expect(options.sessionId, 'sess_123');
    expect(options.workingDirectory, r'D:\workers\demo');
    expect(
      (await service.loadInstaller(
        'workbuddy',
        platform: AppPlatforms.mac64,
      )).installerPath,
      'apps/installers/workbuddy.dmg',
    );
    expect(
      (await service.loadRuntimeOptions('rustdesk')).resumeSession,
      isFalse,
    );
  });

  test('同一个应用可以同时声明 win_64 与 mac_64 两个平台', () {
    final platforms = testCatalog().first.platforms.keys;
    expect(
      platforms,
      containsAll(<String>[AppPlatforms.win64, AppPlatforms.mac64]),
    );
  });

  test('应用目录包含 WorkBuddy，且只声明受支持的平台', () {
    final app = testCatalog().firstWhere((item) => item.id == 'workbuddy');
    expect(app.name, 'WorkBuddy');
    expect(app.pathCommand, 'codebuddy');
    expect(
      app.platforms.keys,
      containsAll(<String>[AppPlatforms.win64, AppPlatforms.mac64]),
    );
    final macDetect = app.platforms[AppPlatforms.mac64]!;
    expect(macDetect.cliPaths, isNotEmpty);
    expect(
      macDetect.cliPaths.every((path) => !path.toLowerCase().endsWith('.app')),
      isTrue,
    );
    final winDetect = app.platforms[AppPlatforms.win64]!;
    expect(winDetect.cliPaths, isNotEmpty);
    expect(
      winDetect.cliPaths.every((path) => !path.toLowerCase().endsWith('.exe')),
      isTrue,
    );
    final npm = app.installChannels
        .where((channel) => channel.id == 'npm')
        .toList();
    expect(npm, hasLength(1));
    expect(npm.single.commandFor(AppPlatforms.win64), <String>[
      'npm.cmd',
      'install',
      '-g',
      '@tencent-ai/codebuddy-code',
    ]);
    expect(npm.single.commandFor(AppPlatforms.mac64), <String>[
      'npm',
      'install',
      '-g',
      '@tencent-ai/codebuddy-code',
    ]);
  });

  test('桌面应用 Windows 声明 winget 在线渠道', () {
    final catalog = testCatalog();
    for (final id in <String>['wechat', 'trae_ide']) {
      final app = catalog.firstWhere((item) => item.id == id);
      expect(app.managedInstall, isTrue, reason: '$id 应可在线安装');
      expect(
        app.installChannelsFor(AppPlatforms.win64).map((channel) => channel.id),
        <String>['winget'],
        reason: '$id 的 Windows 渠道',
      );
    }
  });

  test('应用目录包含 Cloudflare Wrangler，并声明 npm 在线渠道', () {
    final app = testCatalog().firstWhere((item) => item.id == 'wrangler');
    expect(app.name, 'Cloudflare Wrangler');
    expect(app.pathCommand, 'wrangler');
    expect(app.invokes.map((spec) => spec.id), <String>[
      'wrangler.whoami',
      'wrangler.deploy',
    ]);
    final npm = app.installChannels
        .where((channel) => channel.id == 'npm')
        .toList();
    expect(npm, hasLength(1));
    expect(npm.single.commandFor(AppPlatforms.win64), <String>[
      'npm.cmd',
      'install',
      '-g',
      'wrangler',
    ]);
    expect(npm.single.commandFor(AppPlatforms.mac64), <String>[
      'npm',
      'install',
      '-g',
      'wrangler',
    ]);
    expect(
      app.installChannelsFor(AppPlatforms.win64).map((channel) => channel.id),
      <String>['npm'],
    );
    expect(
      app.installChannelsFor(AppPlatforms.mac64).map((channel) => channel.id),
      <String>['npm'],
    );
  });

  test('应用目录包含 Git，声明 winget / brew 在线渠道与只读调用', () {
    final app = testCatalog().firstWhere((item) => item.id == 'git');
    expect(app.name, 'Git');
    expect(app.pathCommand, 'git');
    expect(app.invokes.map((spec) => spec.id), <String>[
      'git.version',
      'git.status',
    ]);
    final win = app.platforms[AppPlatforms.win64]!;
    expect(win.detectPaths, contains(r'%ProgramFiles%\Git\cmd\git.exe'));
    final mac = app.platforms[AppPlatforms.mac64]!;
    expect(
      mac.detectPaths,
      contains('/Library/Developer/CommandLineTools/usr/bin/git'),
    );
    expect(app.installChannels.map((channel) => channel.id), <String>[
      'winget',
      'brew',
    ]);
    expect(
      app.installChannelsFor(AppPlatforms.win64).map((channel) => channel.id),
      <String>['winget'],
    );
    expect(
      app.installChannelsFor(AppPlatforms.mac64).map((channel) => channel.id),
      <String>['brew'],
    );
  });

  test('应用目录包含 TRAE CLI，声明官方脚本渠道与只读执行动作', () {
    final app = testCatalog().firstWhere((item) => item.id == 'traecli');
    expect(app.name, 'TRAE CLI（中国版）');
    expect(app.pathCommand, 'traecli');
    expect(app.invokes.map((spec) => spec.id), <String>['traecli.run']);
    final run = app.invokeSpec('traecli.run')!;
    expect(run.supportsProjectDirectory, isTrue);
    expect(run.argvTemplate, contains('exec'));
    expect(run.argvTemplate, contains('read-only'));
    final script = app.installChannels
        .where((channel) => channel.id == 'script')
        .toList();
    expect(script, hasLength(1));
    expect(
      app.installChannelsFor(AppPlatforms.win64).map((channel) => channel.id),
      <String>['script'],
    );
    expect(
      app.installChannelsFor(AppPlatforms.mac64).map((channel) => channel.id),
      <String>['script'],
    );
    expect(
      app.platforms[AppPlatforms.win64]!.detectPaths,
      contains(r'%LOCALAPPDATA%\Programs\TraeCLI\bin\traecli.cmd'),
    );
  });

  test('TRAE 中国版与国际版条目可同时存在且各有独立动作', () {
    final catalog = testCatalog();
    final cnCli = catalog.firstWhere((item) => item.id == 'traecli');
    final intlCli = catalog.firstWhere((item) => item.id == 'traecli_intl');
    expect(intlCli.name, 'TRAE CLI（国际版）');
    expect(intlCli.kind, AppKind.smart);
    expect(intlCli.invokes.map((spec) => spec.id), <String>[
      'traecli_intl.run',
    ]);
    expect(
      catalog.map((item) => item.id),
      containsAll(<String>['traecli', 'traecli_intl']),
    );
    expect(cnCli.invokes.map((spec) => spec.id), <String>['traecli.run']);

    final cnIde = catalog.firstWhere((item) => item.id == 'trae_ide');
    final intlIde = catalog.firstWhere((item) => item.id == 'trae_ide_intl');
    expect(cnIde.name, 'Trae CN（IDE）');
    expect(intlIde.name, 'Trae 国际版（IDE）');
    expect(intlIde.launchable, isTrue);
    expect(
      intlIde.platforms[AppPlatforms.mac64]!.detectPaths,
      contains('/Applications/Trae.app'),
    );
  });

  test('应用目录包含 Qoder CN，声明智能应用、winget/官方脚本渠道与远程会话动作', () {
    final app = testCatalog().firstWhere((item) => item.id == 'qodercn');
    expect(app.name, 'Qoder CN');
    expect(app.kind, AppKind.smart);
    expect(app.pathCommand, 'qoderclicn');
    expect(app.managedInstall, isTrue);
    expect(app.invokes.map((spec) => spec.id), <String>['qodercn.run']);
    final run = app.invokeSpec('qodercn.run')!;
    expect(run.remoteSession, isTrue);
    expect(run.supportsSessionResume, isTrue);
    expect(run.supportsProjectDirectory, isTrue);
    expect(run.argvTemplate, contains('dont_ask'));
    final script = app.installChannels
        .where((channel) => channel.id == 'script')
        .toList();
    expect(script, hasLength(1));
    expect(
      app.installChannelsFor(AppPlatforms.win64).map((channel) => channel.id),
      <String>['winget', 'script'],
    );
    expect(
      app.installChannelsFor(AppPlatforms.mac64).map((channel) => channel.id),
      <String>['script'],
    );
    // 检测只认真正的 CLI 二进制：entry 下的 .cmd 是 IDE 侧的分发壳，
    // 没装 CLI 时也存在，不能当作「已安装」。
    final winPaths = app.platforms[AppPlatforms.win64]!.detectPaths;
    expect(
      winPaths,
      contains(r'%USERPROFILE%\.qoder-cn\bin\qoderclicn\qoderclicn.exe'),
    );
    expect(
      winPaths,
      isNot(contains(r'%USERPROFILE%\.qoder-cn\entry\qodercn.cmd')),
    );
  });

  test('在线安装渠道在应用级只定义一次，命令按平台键给出', () {
    for (final app in testCatalog()) {
      final ids = <String>{};
      for (final channel in app.installChannels) {
        expect(channel.id, isNotEmpty, reason: '${app.id} 的渠道缺 id');
        expect(channel.label, isNotEmpty, reason: '${app.id} 的渠道缺 label');
        expect(
          ids.add(channel.id),
          isTrue,
          reason: '${app.id} 的渠道 ${channel.id} 重复声明',
        );
        expect(
          channel.commands,
          isNotEmpty,
          reason: '${app.id}/${channel.id} 没有任何平台命令',
        );
        for (final entry in channel.commands.entries) {
          expect(
            AppPlatforms.all,
            contains(entry.key),
            reason: '${app.id}/${channel.id} 出现未知平台键 ${entry.key}',
          );
          expect(
            app.platforms.keys,
            contains(entry.key),
            reason: '${app.id}/${channel.id} 声明了应用未适配的平台 ${entry.key}',
          );
          expect(
            entry.value,
            isNotEmpty,
            reason: '${app.id}/${channel.id}/${entry.key} 命令为空',
          );
          expect(
            channel.commandText(entry.key),
            isNotEmpty,
            reason: '确认弹窗要能展示完整命令',
          );
        }
      }
    }
  });

  test('应用页平台固定为 win_64 与 mac_64，Linux 仅用于无头调用', () {
    expect(AppPlatforms.all, <String>[AppPlatforms.win64, AppPlatforms.mac64]);
    final allowed = <String>{...AppPlatforms.all, AppPlatforms.linux64};
    for (final app in testCatalog()) {
      expect(app.platforms.keys, everyElement(isIn(allowed)));
    }
    expect(AppPlatforms.shortLabel(AppPlatforms.win64), 'Windows');
    expect(AppPlatforms.shortLabel(AppPlatforms.mac64), 'macOS');
    expect(AppPlatforms.shortLabel(AppPlatforms.linux64), 'Linux');
    expect(AppPlatforms.all, isNot(contains(AppPlatforms.linux64)));
  });

  test('同一应用可分别为 win_64 与 mac_64 保存安装包，互不覆盖', () async {
    final service = AppManagerService(dataDirectory);

    await service.saveInstaller(
      'rustdesk',
      const AppInstallerConfig(
        installerPath: r'C:\packages\rustdesk.exe',
        silentArgs: '/S',
      ),
      platform: AppPlatforms.win64,
    );
    await service.saveInstaller(
      'rustdesk',
      const AppInstallerConfig(installerPath: '/tmp/RustDesk.dmg'),
      platform: AppPlatforms.mac64,
    );

    final win = await service.loadInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
    );
    final mac = await service.loadInstaller(
      'rustdesk',
      platform: AppPlatforms.mac64,
    );
    expect(win.installerPath, r'C:\packages\rustdesk.exe');
    expect(win.silentArgs, '/S');
    expect(mac.installerPath, '/tmp/RustDesk.dmg');
  });

  test('旧版 windows / macos 平台键在读取时兼容', () async {
    final file = File(p.join(dataDirectory.path, 'apps', 'config.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, dynamic>{
        'rustdesk': <String, dynamic>{
          'windows': <String, dynamic>{
            'installer': r'C:\old\rustdesk.exe',
            'args': '/S',
          },
          'macos': <String, dynamic>{'installer': '/tmp/old.dmg'},
        },
      }),
    );
    final service = AppManagerService(dataDirectory);

    final win = await service.loadInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
    );
    final mac = await service.loadInstaller(
      'rustdesk',
      platform: AppPlatforms.mac64,
    );
    expect(win.installerPath, r'C:\old\rustdesk.exe');
    expect(mac.installerPath, '/tmp/old.dmg');
  });

  test('手动指定且存在的可执行文件会被直接采用', () async {
    final service = AppManagerService(dataDirectory);
    final executable = File(p.join(dataDirectory.path, 'rustdesk.exe'));
    await executable.writeAsString('stub');

    final resolved = await service.resolveExecutable(
      testCatalog().firstWhere((app) => app.id == 'rustdesk'),
      configuredPath: executable.path,
    );

    expect(resolved, executable.path);
  });

  test('受控调用定位可执行文件时优先 cliPaths，不回落到 GUI 入口', () async {
    final gui = File(p.join(dataDirectory.path, 'Demo.exe'))
      ..writeAsStringSync('');
    final cli = File(p.join(dataDirectory.path, 'demo-cli.cmd'))
      ..writeAsStringSync('');
    final app = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.win64: AppPlatformSpec(
          detectPaths: <String>[gui.path],
          cliPaths: <String>[cli.path],
        ),
      },
    );
    final service = AppManagerService(dataDirectory);

    expect(await service.resolveExecutable(app), gui.path);
    expect(await service.resolveExecutable(app, forInvoke: true), cli.path);
  }, skip: !Platform.isWindows);

  test('没有选择安装包时直接拒绝安装', () async {
    final service = AppManagerService(dataDirectory);
    final result = await service.install(
      testCatalog().firstWhere((app) => app.id == 'rustdesk'),
    );
    expect(result.ok, isFalse);
    expect(result.message, contains('还没有选择安装包'));
  });

  test('安装包文件不存在时给出明确提示', () async {
    final service = AppManagerService(dataDirectory);
    await service.saveInstaller(
      'rustdesk',
      AppInstallerConfig(
        installerPath: p.join(dataDirectory.path, 'missing.exe'),
      ),
      platform: AppPlatforms.win64,
    );
    final result = await service.install(
      testCatalog().firstWhere((app) => app.id == 'rustdesk'),
    );
    expect(result.ok, isFalse);
    expect(result.message, contains('安装包不存在'));
  }, skip: !Platform.isWindows);

  test('导入安装包会复制进仓库并保存相对路径', () async {
    final service = AppManagerService(dataDirectory);
    final source = File(
      p.join(dataDirectory.path, 'downloads', 'rustdesk.exe'),
    );
    await source.parent.create(recursive: true);
    await source.writeAsBytes(<int>[1, 2, 3, 4, 5]);

    final config = await service.importInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
      sourcePath: source.path,
      silentArgs: '/S',
    );

    expect(
      config.installerPath,
      'apps/installers/rustdesk/win_64/rustdesk.exe',
    );
    expect(config.sizeBytes, 5);
    expect(config.silentArgs, '/S');
    expect(service.isArchived(config), isTrue);
    final archived = File(service.resolveInstallerPath(config));
    expect(await archived.exists(), isTrue);
    expect(await archived.readAsBytes(), <int>[1, 2, 3, 4, 5]);
    // 复制而不是移动：用户的原文件保持不动。
    expect(await source.exists(), isTrue);

    final loaded = await service.loadInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
    );
    expect(loaded.installerPath, config.installerPath);
    expect(loaded.sizeBytes, 5);
  });

  test('换版本会清掉同平台旧包，清除安装包会删除归档', () async {
    final service = AppManagerService(dataDirectory);
    final first = File(p.join(dataDirectory.path, 'v1.exe'));
    await first.writeAsBytes(<int>[1]);
    await service.importInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
      sourcePath: first.path,
    );
    final second = File(p.join(dataDirectory.path, 'v2.exe'));
    await second.writeAsBytes(<int>[2, 3]);
    await service.importInstaller(
      'rustdesk',
      platform: AppPlatforms.win64,
      sourcePath: second.path,
    );

    final directory = Directory(
      p.join(dataDirectory.path, 'apps', 'installers', 'rustdesk', 'win_64'),
    );
    final names = <String>[
      for (final entity in await directory.list().toList())
        if (entity is File) p.basename(entity.path),
    ];
    expect(names, <String>['v2.exe']);

    await service.deleteInstaller('rustdesk', platform: AppPlatforms.win64);
    expect(await directory.exists(), isFalse);
    expect(
      (await service.loadInstaller(
        'rustdesk',
        platform: AppPlatforms.win64,
      )).installerPath,
      isEmpty,
    );
  });

  test('旧配置的外部绝对路径仍可解析，但不算已归档', () async {
    final service = AppManagerService(dataDirectory);
    const legacy = AppInstallerConfig(
      installerPath: r'D:\packages\rustdesk.exe',
    );

    expect(service.resolveInstallerPath(legacy), r'D:\packages\rustdesk.exe');
    expect(service.isArchived(legacy), isFalse);
  });

  test('配置即启用：有安装包或运行选项的应用进入账号名单', () async {
    final service = AppManagerService(dataDirectory);
    expect(await service.configuredInvokableAppIds(testCatalog()), isEmpty);

    await service.saveInstaller(
      'workbuddy',
      const AppInstallerConfig(installerPath: r'D:\packages\workbuddy.exe'),
      platform: AppPlatforms.win64,
    );
    expect(
      await service.configuredInvokableAppIds(testCatalog()),
      contains('workbuddy'),
    );

    await service.saveRuntimeOptions(
      'opencode',
      const AppRuntimeOptions(workingDirectory: r'D:\code\demo'),
    );
    expect(
      await service.configuredInvokableAppIds(testCatalog()),
      contains('opencode'),
    );

    // 只记录自动会话 id 不算用户配置，避免第一次调用就把应用“启用”。
    await service.saveRuntimeOptions(
      'wrangler',
      const AppRuntimeOptions(sessionId: 'sess_auto'),
    );
    expect(
      await service.configuredInvokableAppIds(testCatalog()),
      isNot(contains('wrangler')),
    );
  });

  test('配置保存后通知监听器，便于账号同步', () async {
    final service = AppManagerService(dataDirectory);
    final changed = <String>[];
    void listener(String appId) => changed.add(appId);
    service.addConfigListener(listener);

    await service.saveRuntimeOptions(
      'workbuddy',
      const AppRuntimeOptions(resumeSession: true),
    );
    expect(changed, <String>['workbuddy']);

    service.removeConfigListener(listener);
    await service.saveRuntimeOptions(
      'opencode',
      const AppRuntimeOptions(resumeSession: true),
    );
    expect(changed, <String>['workbuddy']);
  });
}
