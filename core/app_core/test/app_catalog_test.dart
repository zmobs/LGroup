import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/catalog_fixture.dart';

void main() {
  final apps = catalogFixture();

  test('应用目录 id 唯一，微信可启动并声明 winget 渠道、WorkBuddy 声明 npm 渠道', () {
    final ids = apps.map((app) => app.id).toList();
    expect(ids.toSet(), hasLength(ids.length));
    final wechat = AppCatalog.findApp(apps, 'wechat');
    expect(wechat, isNotNull);
    expect(wechat!.launchable, isTrue);
    expect(wechat.managedInstall, isTrue);
    expect(wechat.installChannels.map((channel) => channel.id), <String>[
      'winget',
    ]);
    // WorkBuddy 的「打开」是聊天室里最常见的意图之一，必须能落到 app.open；
    // 否则模型只能硬凑 app.invoke → workbuddy.run，然后因为缺 instruction 失败。
    final workbuddy = AppCatalog.findApp(apps, 'workbuddy');
    expect(workbuddy, isNotNull);
    expect(workbuddy!.launchable, isTrue);
    // 官方 CLI 以 npm 包分发，在线安装即可让 workbuddy.run 可用。
    expect(workbuddy.managedInstall, isTrue);
    expect(workbuddy.installChannels.map((channel) => channel.id), <String>[
      'npm',
    ]);
    expect(
      workbuddy
          .installChannelsFor(AppPlatforms.win64)
          .map((channel) => channel.id),
      <String>['npm'],
    );
  });

  test('只有显式适配远程应用会话的动作才能进入', () {
    // 远程应用会话要的是「自带模型、接受文本输入输出、能续接会话」的 CLI；
    // 当前 WorkBuddy、OpenCode 与 Qoder CN 的 run 动作显式声明 remoteSession。
    final remoteSessions = <String>[
      for (final app in apps)
        for (final spec in app.invokes)
          if (spec.remoteSession) spec.id,
    ];
    expect(
      remoteSessions,
      containsAll(<String>['workbuddy.run', 'opencode.run', 'qodercn.run']),
    );
    expect(remoteSessions, isNot(contains('wrangler.deploy')));
    expect(remoteSessions, isNot(contains('git.status')));
    expect(remoteSessions, isNot(contains('traecli.run')));
    final workbuddy = AppCatalog.findApp(
      apps,
      'workbuddy',
    )!.invokeSpec('workbuddy.run')!;
    final opencode = AppCatalog.findApp(
      apps,
      'opencode',
    )!.invokeSpec('opencode.run')!;
    final qodercn = AppCatalog.findApp(
      apps,
      'qodercn',
    )!.invokeSpec('qodercn.run')!;
    expect(workbuddy.remoteSession, isTrue);
    expect(workbuddy.supportsSessionResume, isTrue);
    expect(workbuddy.supportsProjectDirectory, isTrue);
    expect(opencode.remoteSession, isTrue);
    expect(opencode.supportsSessionResume, isTrue);
    expect(opencode.supportsProjectDirectory, isTrue);
    expect(opencode.resumeFlag, '--session');
    expect(qodercn.remoteSession, isTrue);
    expect(qodercn.supportsSessionResume, isTrue);
    expect(qodercn.supportsProjectDirectory, isTrue);
    expect(qodercn.resumeFlag, '--resume');
  });

  test('launchableApps 只列 declare 了当前平台的应用', () {
    final mac = AppCatalog.launchableApps(apps, platform: AppPlatforms.mac64);
    expect(mac.map((app) => app.id), contains('wechat'));
    expect(mac.map((app) => app.id), contains('workbuddy'));
    final windows = AppCatalog.launchableApps(
      apps,
      platform: AppPlatforms.win64,
    );
    expect(windows.map((app) => app.id), contains('wechat'));
    expect(windows.map((app) => app.id), contains('workbuddy'));
    expect(
      AppCatalog.launchableApps(apps, platform: 'unknown_platform'),
      isEmpty,
    );
  });

  test('应用目录平台键映射成能力契约的平台 id', () {
    expect(AppPlatforms.wireIdFor(AppPlatforms.win64), 'windows');
    expect(AppPlatforms.wireIdFor(AppPlatforms.mac64), 'macos');
    expect(AppPlatforms.wireIdFor('linux'), isNull);
    final wechat = AppCatalog.findApp(apps, 'wechat')!;
    expect(wechat.supportedPlatforms, <String>{'windows', 'macos'});
    final all = AppCatalog.supportedPlatforms(apps);
    // 桌面应用覆盖 windows / macos；受管 CLI 应用（如 rsync）可额外声明 linux。
    expect(all, containsAll(<String>['windows', 'macos']));
    expect(all, contains('linux'));
    expect(AppCatalog.supportedPlatforms(const <ManagedApp>[]), isEmpty);
  });

  test('detect 认可本机手动指定的安装位置', () async {
    final directory = await Directory.systemTemp.createTemp('app_core_detect_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final binary = File(p.join(directory.path, 'demo-tool'))
      ..writeAsStringSync('');
    final app = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: const <String, AppPlatformSpec>{
        AppPlatforms.mac64: AppPlatformSpec(detectPaths: <String>[]),
      },
    );
    final missing = await AppCatalog.detect(app, platform: AppPlatforms.mac64);
    expect(missing.installed, isFalse);

    final found = await AppCatalog.detect(
      app,
      platform: AppPlatforms.mac64,
      configuredPath: binary.path,
    );
    expect(found.installed, isTrue);
    expect(found.location, binary.path);
  });

  test('受控调用声明 cliPaths 时不回落到 GUI 安装路径', () async {
    final directory = await Directory.systemTemp.createTemp('app_core_cli_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final gui = File(p.join(directory.path, 'Demo.app'))..writeAsStringSync('');
    final cli = File(p.join(directory.path, 'demo-cli'))..writeAsStringSync('');
    final app = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.mac64: AppPlatformSpec(
          detectPaths: <String>[gui.path],
          cliPaths: <String>[cli.path],
        ),
      },
    );
    final launched = await AppCatalog.resolveExecutable(
      app,
      platform: AppPlatforms.mac64,
    );
    expect(launched, gui.path);
    final invoked = await AppCatalog.resolveExecutable(
      app,
      platform: AppPlatforms.mac64,
      forInvoke: true,
    );
    expect(invoked, cli.path);

    final missingCli = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.mac64: AppPlatformSpec(
          detectPaths: <String>[gui.path],
          cliPaths: <String>[p.join(directory.path, 'missing-cli')],
        ),
      },
    );
    expect(
      await AppCatalog.resolveExecutable(
        missingCli,
        platform: AppPlatforms.mac64,
        forInvoke: true,
      ),
      isNull,
    );
  });

  test('app.open 只启动 launchable 应用，macOS 走 open -a', () async {
    final directory = await Directory.systemTemp.createTemp('app_core_open_');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final appPath = Directory(p.join(directory.path, 'Demo.app'))
      ..createSync(recursive: true);
    final app = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.mac64: AppPlatformSpec(
          detectPaths: <String>[appPath.path],
        ),
      },
      launchable: true,
    );
    final calls = <List<String>>[];
    final result = await AppCatalog.open(
      app,
      platform: AppPlatforms.mac64,
      launcher: (executable, arguments) async {
        calls.add(<String>[executable, ...arguments]);
      },
    );
    expect(result.ok, isTrue);
    expect(calls.single, <String>['open', '-a', appPath.path]);
  });

  test('受控调用无独立 CLI 时回落到内置智能体 CLI', () async {
    final directory = await Directory.systemTemp.createTemp(
      'app_core_bundled_',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final gui = File(p.join(directory.path, 'WorkBuddy.exe'))
      ..writeAsStringSync('');
    final bundled = File(
      p.join(directory.path, 'versions', '5.13.2', 'cli', 'bin', 'codebuddy'),
    )..createSync(recursive: true);
    bundled.writeAsStringSync('#!/usr/bin/env node\n');
    final app = ManagedApp(
      id: 'workbuddy',
      name: 'WorkBuddy',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.win64: AppPlatformSpec(
          detectPaths: <String>[gui.path],
          cliPaths: <String>[p.join(directory.path, 'missing.cmd')],
        ),
      },
      bundledAgentPaths: const <String>[
        '{appDir}/versions/*/cli/bin/codebuddy',
      ],
    );

    final resolved = await AppCatalog.resolveExecutable(
      app,
      platform: AppPlatforms.win64,
      forInvoke: true,
    );

    expect(resolved, bundled.path);
    expect(AppCatalog.isNodeScript(resolved!), isTrue);
  });

  test('旧目录缓存缺 cliPaths 时，内置智能体 CLI 仍优先于 GUI 安装路径', () async {
    final directory = await Directory.systemTemp.createTemp(
      'app_core_bundled_stale_',
    );
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final gui = File(p.join(directory.path, 'WorkBuddy.exe'))
      ..writeAsStringSync('');
    final bundled = File(
      p.join(directory.path, 'versions', '5.13.2', 'cli', 'bin', 'codebuddy'),
    )..createSync(recursive: true);
    bundled.writeAsStringSync('#!/usr/bin/env node\n');
    final app = ManagedApp(
      id: 'workbuddy',
      name: 'WorkBuddy',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.win64: AppPlatformSpec(detectPaths: <String>[gui.path]),
      },
      bundledAgentPaths: const <String>[
        '{appDir}/versions/*/cli/bin/codebuddy',
      ],
    );

    final resolved = await AppCatalog.resolveExecutable(
      app,
      platform: AppPlatforms.win64,
      forInvoke: true,
    );

    expect(resolved, bundled.path);
  });

  test('未声明 launchable 或未安装时 app.open 返回规范失败', () async {
    const app = ManagedApp(
      id: 'demo',
      name: 'Demo',
      description: 'demo',
      platforms: <String, AppPlatformSpec>{
        AppPlatforms.mac64: AppPlatformSpec(detectPaths: <String>[]),
      },
    );
    final notLaunchable = await AppCatalog.open(
      app,
      platform: AppPlatforms.mac64,
    );
    expect(notLaunchable.ok, isFalse);
    expect(notLaunchable.message, contains('没有开放启动动作'));

    final missing = await AppCatalog.open(
      const ManagedApp(
        id: 'demo',
        name: 'Demo',
        description: 'demo',
        platforms: <String, AppPlatformSpec>{
          AppPlatforms.mac64: AppPlatformSpec(
            detectPaths: <String>['/definitely/not/installed/Demo.app'],
          ),
        },
        launchable: true,
      ),
      platform: AppPlatforms.mac64,
      launcher: (_, _) async => fail('未安装时不应启动进程'),
    );
    expect(missing.ok, isFalse);
    expect(missing.message, contains('未找到'));
  });
}
