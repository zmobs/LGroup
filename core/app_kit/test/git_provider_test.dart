import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/models/git_provider.dart';
import 'package:lgroup_app_kit/services/git/git_provider_catalog.dart';

void main() {
  group('gitHostFromRemoteUrl', () {
    test('解析 https / ssh / scp 形式', () {
      expect(gitHostFromRemoteUrl('https://github.com/a/b.git'), 'github.com');
      expect(
        gitHostFromRemoteUrl('ssh://git@gitlab.com:2222/a/b.git'),
        'gitlab.com',
      );
      expect(gitHostFromRemoteUrl('git@gitee.com:a/b.git'), 'gitee.com');
      expect(
        gitHostFromRemoteUrl('https://user@code.example.com/a/b'),
        'code.example.com',
      );
      expect(gitHostFromRemoteUrl(''), '');
      expect(gitHostFromRemoteUrl('not a url'), '');
    });
  });

  group('resolveGitProviderForRemote', () {
    test('默认目录识别 github / gitee / gitlab，未匹配回退 other', () {
      expect(
        resolveGitProviderForRemote(
          kGitProviders,
          'git@github.com:a/b.git',
        )?.label,
        'GitHub',
      );
      expect(
        resolveGitProviderForRemote(
          kGitProviders,
          'https://gitee.com/a/b.git',
        )?.label,
        'Gitee',
      );
      expect(
        resolveGitProviderForRemote(
          kGitProviders,
          'https://gitlab.com/a/b.git',
        )?.label,
        'GitLab',
      );
      expect(
        resolveGitProviderForRemote(
          kGitProviders,
          'https://git.example.com/a/b.git',
        )?.label,
        '其他',
      );
      expect(resolveGitProviderForRemote(kGitProviders, ''), isNull);
    });

    test('管理端配置的域名与停用开关生效，子域名可匹配', () {
      const providers = <GitProvider>[
        GitProvider(
          id: 'corp',
          label: '公司 GitLab',
          hosts: <String>['git.corp.com'],
        ),
        GitProvider(
          id: 'github',
          label: 'GitHub',
          hosts: <String>['github.com'],
          enabled: false,
        ),
        GitProvider(id: 'other', label: '其他'),
      ];
      expect(
        resolveGitProviderForRemote(
          providers,
          'https://git.corp.com/a/b.git',
        )?.label,
        '公司 GitLab',
      );
      expect(
        resolveGitProviderForRemote(
          providers,
          'https://sub.git.corp.com/a/b.git',
        )?.label,
        '公司 GitLab',
      );
      expect(
        resolveGitProviderForRemote(
          providers,
          'https://github.com/a/b.git',
        )?.label,
        '其他',
      );
    });
  });

  test('parseRemoteProviders 解析服务端条目并忽略 invalid / other 域名', () {
    final entries = GitProviderCatalog.parseRemoteProviders(<Object?>[
      <String, Object?>{
        'id': 'github',
        'label': 'GitHub',
        'hosts': <String>[' GitHub.com ', 'github.com'],
        'enabled': true,
        'sortOrder': 0,
      },
      <String, Object?>{
        'id': 'other',
        'label': '其他',
        'hosts': <String>['should-ignore.com'],
        'enabled': true,
        'sortOrder': 1,
      },
      <String, Object?>{'id': '', 'label': 'bad'},
    ]);
    expect(entries.length, 2);
    expect(entries[0].hosts, <String>['github.com']);
    expect(entries[1].hosts, isEmpty);
  });
}
