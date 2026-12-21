import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_publish_core/dobuilder_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  group('normalizeServerUrl', () {
    test('补 scheme、去尾部斜杠', () {
      expect(
        normalizeServerUrl('chat.example.com/'),
        'https://chat.example.com',
      );
      expect(
        normalizeServerUrl(' http://127.0.0.1:8787/ '),
        'http://127.0.0.1:8787',
      );
    });

    test('空值与非 http(s) 返回空', () {
      expect(normalizeServerUrl(''), '');
      expect(normalizeServerUrl('ftp://example.com'), '');
    });
  });

  test('从 config.json 读数据目录与市场地址，令牌走文件', () async {
    final root = tempDir('config_root');
    final data = tempDir('config_data');
    final home = tempDir('config_home');
    addTearDown(() {
      root.deleteSync(recursive: true);
      data.deleteSync(recursive: true);
      home.deleteSync(recursive: true);
    });
    File('${root.path}/config.json').writeAsStringSync(
      jsonEncode(<String, Object?>{
        'dataDirectory': data.path,
        'plugins': <String, Object?>{
          'cloudflare_chat': <String, Object?>{
            'serverUrl': 'https://custom.example.com/',
          },
        },
      }),
    );
    final secretDir = Directory('${home.path}/.config/dobuilder');
    secretDir.createSync(recursive: true);
    File('${secretDir.path}/github_token')
        .writeAsStringSync('ghp_file_token\n');
    File('${secretDir.path}/market_token').writeAsStringSync('admin_file\n');

    final config = await PublishConfig.resolve(
      environment: <String, String>{},
      rootDirectory: root.path,
      homeDirectory: home,
    );
    expect(config.dataDirectory.path, data.path);
    expect(config.marketServerUrl, 'https://custom.example.com');
    expect(config.githubToken, 'ghp_file_token');
    expect(config.marketAdminToken, 'admin_file');
    expect(config.registryFile.parent.path, data.path);
    expect(config.registryFile.path, endsWith('plugin_repos.json'));
  });

  test('显式参数优先于环境变量', () async {
    final home = tempDir('config_home2');
    addTearDown(() => home.deleteSync(recursive: true));
    final config = await PublishConfig.resolve(
      environment: <String, String>{
        'DOBUILDER_GITHUB_TOKEN': 'ghp_env',
        'DOBUILDER_MARKET_ADMIN_TOKEN': 'admin_env',
        'DOBUILDER_SERVER_URL': 'https://env.example.com',
      },
      homeDirectory: home,
      dataDirectory: 'D:/tmp/data',
      serverUrl: 'https://explicit.example.com',
      githubToken: 'ghp_explicit',
      marketAdminToken: 'admin_explicit',
    );
    expect(config.githubToken, 'ghp_explicit');
    expect(config.marketAdminToken, 'admin_explicit');
    expect(config.marketServerUrl, 'https://explicit.example.com');
  });

  test('git credential 输出只取 password', () {
    expect(
      PublishConfig.parseGitCredentialOutput(
        'protocol=https\nhost=github.com\nusername=me\npassword=ghp_x\n\n',
      ),
      'ghp_x',
    );
    expect(
      PublishConfig.parseGitCredentialOutput(
        'protocol=https\nhost=github.com\n',
      ),
      isNull,
    );
    expect(PublishConfig.parseGitCredentialOutput('password=\n'), isNull);
  });

  test('没有令牌时不崩，留着让具体命令报凭据错误', () async {
    final home = tempDir('config_home3');
    addTearDown(() => home.deleteSync(recursive: true));
    final config = await PublishConfig.resolve(
      environment: <String, String>{},
      rootDirectory: home.path,
      homeDirectory: home,
      dataDirectory: 'D:/tmp/data2',
      useGitCredential: false,
    );
    expect(config.hasGitHubToken, isFalse);
    expect(config.hasMarketAdminToken, isFalse);
    expect(config.marketServerUrl, defaultMarketServerUrl);
  });
}
