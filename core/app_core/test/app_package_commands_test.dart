import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  test('winget 安装 / 更新 / 卸载命令来自固定模板', () {
    expect(
      AppPackageCommands.install('winget', 'Git.Git', 'windows'),
      <String>[
        'winget',
        'install',
        '--id',
        'Git.Git',
        '-e',
        '--source',
        'winget',
        '--accept-source-agreements',
        '--accept-package-agreements',
        '--silent',
      ],
    );
    expect(
      AppPackageCommands.upgrade('winget', 'Git.Git', 'windows'),
      <String>[
        'winget',
        'upgrade',
        '--id',
        'Git.Git',
        '-e',
        '--source',
        'winget',
        '--accept-source-agreements',
        '--accept-package-agreements',
        '--silent',
      ],
    );
    expect(
      AppPackageCommands.uninstall('winget', 'Git.Git', 'windows'),
      <String>[
        'winget',
        'uninstall',
        '--id',
        'Git.Git',
        '-e',
        '--source',
        'winget',
        '--accept-source-agreements',
        '--silent',
      ],
    );
  });

  test('brew 与 npm 渠道按平台生成命令', () {
    expect(
      AppPackageCommands.install('brew', 'git', 'macos'),
      <String>['brew', 'install', 'git'],
    );
    expect(
      AppPackageCommands.upgrade('brew', 'git', 'macos'),
      <String>['brew', 'upgrade', 'git'],
    );
    expect(
      AppPackageCommands.uninstall('brew', 'git', 'macos'),
      <String>['brew', 'uninstall', 'git'],
    );

    expect(
      AppPackageCommands.install('npm', 'wrangler', 'windows'),
      <String>['npm.cmd', 'install', '-g', 'wrangler'],
    );
    expect(
      AppPackageCommands.upgrade('npm', 'wrangler', 'macos'),
      <String>['npm', 'install', '-g', 'wrangler@latest'],
    );
    expect(
      AppPackageCommands.uninstall('npm', 'wrangler', 'macos'),
      <String>['npm', 'uninstall', '-g', 'wrangler'],
    );
  });

  test('未知渠道或空包名不生成命令', () {
    expect(
      AppPackageCommands.install('choco', 'git', 'windows'),
      isEmpty,
    );
    expect(AppPackageCommands.upgrade('winget', '  ', 'windows'), isEmpty);
    expect(AppPackageCommands.uninstall('brew', '', 'macos'), isEmpty);
  });

  test('commandText 保留完整参数', () {
    expect(
      AppPackageCommands.text(<String>['brew', 'upgrade', 'git']),
      'brew upgrade git',
    );
  });

  test('渠道与命令的平台判定归一化，兼容 macOS/darwin/Win32', () {
    final brew = AppPackageRef.tryParse(<String, dynamic>{
      'channel': 'brew',
      'packageId': 'deskflow',
      'platforms': <dynamic>[' macOS '],
    });
    expect(brew, isNotNull);
    expect(brew!.platforms, <String>['macos']);
    expect(brew.supports('macos'), isTrue);
    expect(brew.supports('macOS'), isTrue);
    expect(brew.supports('darwin'), isTrue);
    expect(brew.supports('windows'), isFalse);

    final npm = AppPackageRef.tryParse(<String, dynamic>{
      'channel': 'npm',
      'packageId': 'wrangler',
      'platforms': <dynamic>['darwin', 'Win32'],
    });
    expect(npm!.platforms, <String>['macos', 'windows']);
    expect(npm.supports('mac'), isTrue);
    expect(npm.supports('win'), isTrue);

    expect(
      AppPackageCommands.install('npm', 'wrangler', 'Win32'),
      contains('npm.cmd'),
    );
    expect(
      AppPackageCommands.upgrade('npm', 'wrangler', 'darwin'),
      contains('npm'),
    );
    expect(
      AppPackageCommands.uninstall('npm', 'wrangler', ' macOS '),
      contains('npm'),
    );
  });
}
