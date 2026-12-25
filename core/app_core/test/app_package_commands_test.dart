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
}
