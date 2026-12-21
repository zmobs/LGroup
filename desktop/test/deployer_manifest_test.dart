import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/data/project_capabilities_manifest.dart';

Future<Directory> _tempProject() async {
  return Directory.systemTemp.createTemp('dobuilder_deployer_manifest_');
}

Future<void> _writeManifest(Directory root, Object json) async {
  final file = File(ProjectCapabilitiesManifest.pathFor(root.path));
  await file.parent.create(recursive: true);
  await file.writeAsString(jsonEncode(json));
}

void main() {
  late Directory root;

  setUp(() async {
    root = await _tempProject();
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('lifecycle.deploy.deployer 解析进部署容器，凭据被剥离', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {
          'manualUrl': 'https://deploy.example.com',
          'deployer': {
            'id': 'ssh-scp',
            'environment': 'release',
            'remotePath': '/var/www/app',
            'host': 'deploy.example.com',
            'password': 'should-not-persist',
            'config': {'port': 22, 'privateKey': 'k'},
          },
        },
      },
      'capabilities': <Object>[],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final deployment = capabilities.deployment;
    expect(deployment, isNotNull);
    final target = deployment!.target;
    expect(target, isNotNull);
    expect(target!.id, 'ssh-scp');
    expect(target.environment, 'release');
    expect(target.remotePath, '/var/www/app');
    expect(target.config['host'], 'deploy.example.com');
    expect(target.config['port'], '22');
    expect(target.config.containsKey('password'), isFalse);
    expect(target.config.containsKey('privateKey'), isFalse);
    expect(deployment.isConfigured, isTrue);
  });

  test('只有 deployer、没有 verify / manualUrl 时部署容器仍成立', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {
          'deployer': {'id': 'docker', 'registry': 'reg.example.com'},
        },
      },
      'capabilities': <Object>[],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final deployment = capabilities.deployment;
    expect(deployment, isNotNull);
    expect(deployment!.manualUrl, '');
    expect(deployment.verify, isNull);
    expect(deployment.target!.id, 'docker');
  });

  test('未知部署器只丢该字段，其余部署配置保留', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {
          'manualUrl': 'https://deploy.example.com',
          'deployer': {'id': 'ftp', 'host': 'h'},
        },
      },
      'capabilities': <Object>[],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final deployment = capabilities.deployment;
    expect(deployment, isNotNull);
    expect(deployment!.target, isNull);
    expect(deployment.manualUrl, 'https://deploy.example.com');
    expect(deployment.isConfigured, isTrue);
  });

  test('没有 deploy.deployer 的旧清单行为不变', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {'manualUrl': 'https://deploy.example.com'},
      },
      'capabilities': <Object>[],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.deployment!.target, isNull);
  });
}
