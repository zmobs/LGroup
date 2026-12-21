import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/models/deployer.dart';

void main() {
  group('部署器注册表', () {
    test('内置 ssh-scp / docker / cloud', () {
      expect(DeployerSpec.isKnown('ssh-scp'), isTrue);
      expect(DeployerSpec.isKnown('docker'), isTrue);
      expect(DeployerSpec.isKnown('cloud'), isTrue);
      expect(DeployerSpec.isKnown('ftp'), isFalse);
    });

    test('id 忽略大小写与空白', () {
      expect(DeployerSpec.find(' SSH-SCP ')?.id, 'ssh-scp');
    });

    test('四阶段契约：detect 必在，rollback 按部署器可选', () {
      for (final spec in kDeployerSpecs.values) {
        expect(spec.phases, contains(DeployPhase.detect));
        expect(spec.phases, contains(DeployPhase.transfer));
        expect(spec.phases, contains(DeployPhase.activate));
      }
      expect(
        kDeployerSpecs['docker']!.phases,
        isNot(contains(DeployPhase.rollback)),
      );
    });

    test('凭据键不在可声明配置里', () {
      for (final spec in kDeployerSpecs.values) {
        for (final key in spec.credentialKeys) {
          expect(spec.configKeys, isNot(contains(key)));
        }
      }
    });
  });

  group('P3 未实现口径', () {
    test('所有内置部署器都还没有执行实现', () {
      for (final id in kDeployerSpecs.keys) {
        expect(isDeployerImplemented(id), isFalse);
        expect(DeployerSpec.find(id)!.implemented, isFalse);
      }
    });

    test('拒绝文案带中文名', () {
      expect(
        deployerNotImplementedMessage('ssh-scp'),
        contains('SSH / SCP 上传'),
      );
      expect(deployerNotImplementedMessage('ssh-scp'), contains('尚未实现'));
    });
  });

  group('DeployTarget.parse', () {
    test('解析目标与嵌套配置', () {
      final parsed = DeployTarget.parse({
        'id': 'ssh-scp',
        'environment': 'release',
        'remotePath': '/var/www/app',
        'host': 'deploy.example.com',
        'config': {'port': 22, 'service': 'app'},
      });
      final target = parsed.target!;
      expect(target.id, 'ssh-scp');
      expect(target.environment, 'release');
      expect(target.remotePath, '/var/www/app');
      expect(target.config['host'], 'deploy.example.com');
      expect(target.config['port'], '22');
      expect(target.config['service'], 'app');
      expect(target.isValid, isTrue);
      expect(parsed.rejectedCredentialKeys, isEmpty);
    });

    test('凭据键一律剥离，不静默接受', () {
      final parsed = DeployTarget.parse({
        'id': 'ssh-scp',
        'host': 'h',
        'password': 'p@ss',
        'privateKey': '-----BEGIN-----',
        'config': {'passphrase': 'x', 'apiKey': 'k'},
      });
      final keys = parsed.rejectedCredentialKeys;
      expect(
        keys,
        containsAll(['password', 'privateKey', 'passphrase', 'apiKey']),
      );
      final target = parsed.target!;
      expect(target.config.keys, contains('host'));
      expect(target.config.keys, isNot(contains('password')));
      expect(target.config.keys, isNot(contains('apiKey')));
    });

    test('未知或缺失 id 返回 null', () {
      expect(DeployTarget.parse({'id': 'ftp'}).target, isNull);
      expect(DeployTarget.parse({'host': 'h'}).target, isNull);
      expect(DeployTarget.parse('ssh-scp').target, isNull);
    });

    test('toJson 不含凭据', () {
      final target = DeployTarget.parse({
        'id': 'docker',
        'remotePath': 'reg/app',
        'registry': 'reg.example.com',
        'token': 't',
      }).target!;
      final json = target.toJson();
      expect(json['id'], 'docker');
      expect((json['config'] as Map).containsKey('token'), isFalse);
      expect(json.toString().contains('"t"'), isFalse);
    });
  });
}
