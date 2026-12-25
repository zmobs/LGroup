import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/data/project_capabilities_manifest.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';

Future<Directory> _tempProject() async {
  return Directory.systemTemp.createTemp('dobuilder_capabilities_');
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

  test('没有清单时返回空能力集', () async {
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.isEmpty, isTrue);
  });

  test('支持裸列表与 {capabilities: []} 两种写法', () async {
    await _writeManifest(root, [
      {
        'id': 'pack',
        'kind': 'build',
        'script': {'path': '.dobuilder/pack.dart'},
        'artifacts': ['dist/*.zip'],
      },
    ]);
    final bare = await ProjectCapabilitiesManifest.read(root.path);
    expect(bare.items, hasLength(1));
    expect(bare.items.first.kind, CapabilityKind.build);
    expect(bare.items.first.primaryArtifact, 'dist/*.zip');

    await _writeManifest(root, {
      'version': 1,
      'capabilities': [
        {
          'id': 'serve',
          'kind': 'serve',
          'script': {'path': '.dobuilder/serve.dart'},
          'url': 'http://127.0.0.1:8080',
        },
      ],
    });
    final wrapped = await ProjectCapabilitiesManifest.read(root.path);
    expect(wrapped.items.single.id, 'serve');
    expect(wrapped.items.single.url, 'http://127.0.0.1:8080');
  });

  test('缺少脚本的构建能力会被丢弃', () async {
    await _writeManifest(root, [
      {
        'id': 'pack',
        'kind': 'build',
        'artifacts': ['dist/*.zip'],
      },
      {'id': 'debug', 'kind': 'build', 'scriptPath': '.dobuilder/debug.dart'},
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items.map((item) => item.id), ['debug']);
  });

  test('运行能力只填产物通配符也算有效', () async {
    await _writeManifest(root, [
      {
        'id': 'run',
        'kind': 'run',
        'artifacts': ['dist/client.exe'],
      },
      {'id': 'broken', 'kind': 'run'},
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items.map((item) => item.id), ['run']);
  });

  test('未知种类与重复 id 会被跳过', () async {
    await _writeManifest(root, [
      {'id': 'a', 'kind': 'unknown', 'url': 'http://x'},
      {'id': 'web', 'kind': 'open', 'url': 'http://127.0.0.1:1'},
      {'id': 'web', 'kind': 'open', 'url': 'http://127.0.0.1:2'},
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, hasLength(1));
    expect(capabilities.items.single.url, 'http://127.0.0.1:1');
  });

  test('清单路径指向工程根的 .dobuilder/capabilities.json', () {
    final expected = p.join(root.path, '.dobuilder', 'capabilities.json');
    expect(ProjectCapabilitiesManifest.pathFor(root.path), expected);
  });

  test('buildFor 只认构建能力', () {
    const build = ProjectCapability(
      id: 'pack',
      kind: CapabilityKind.build,
      script: CapabilityScript(path: '.dobuilder/pack.dart'),
      artifacts: ['dist/*.zip'],
    );
    const run = ProjectCapability(
      id: 'run',
      kind: CapabilityKind.run,
      buildId: 'pack',
    );
    const misreferenced = ProjectCapability(
      id: 'serve',
      kind: CapabilityKind.run,
      mode: RunMode.server,
      buildId: 'serve',
      script: CapabilityScript(path: '.dobuilder/serve.dart'),
    );
    const caps = ProjectCapabilities([build, run, misreferenced]);
    expect(caps.buildFor(run), same(build));
    expect(caps.buildFor(misreferenced), isNull);
  });

  test('裸列表写法不含 remoteVersion', () async {
    await _writeManifest(root, [
      {
        'id': 'pack',
        'kind': 'build',
        'script': {'path': '.dobuilder/pack.dart'},
      },
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.remoteVersion, isNull);
  });

  test('根节点 remoteVersion 会被解析', () async {
    await _writeManifest(root, {
      'version': 1,
      'remoteVersion': {
        'scheme': 'file',
        'url': 'https://inputstorycreator.pages.dev/version.json',
        'commitField': 'commit',
      },
      'capabilities': [
        {
          'id': 'build_web',
          'kind': 'build',
          'script': {'path': '.dobuilder/build_web.dart'},
          'artifacts': ['build/web/index.html'],
        },
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, hasLength(1));
    final remote = capabilities.remoteVersion;
    expect(remote, isNotNull);
    expect(remote!.scheme, RemoteVersionScheme.file);
    expect(remote.url, 'https://inputstorycreator.pages.dev/version.json');
  });

  test('只有 remoteVersion、无能力项时仍保留该配置', () async {
    await _writeManifest(root, {
      'version': 1,
      'remoteVersion': {
        'scheme': 'endpoint',
        'url': 'https://storyapi.inputstory.com/api/version',
      },
      'capabilities': [],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, isEmpty);
    expect(capabilities.remoteVersion, isNotNull);
    expect(capabilities.remoteVersion!.scheme, RemoteVersionScheme.endpoint);
  });

  test('serve 配 staticRoot 时无需脚本即可生效', () async {
    await _writeManifest(root, [
      {
        'id': 'serve_release',
        'kind': 'serve',
        'label': '运行 Release 网页',
        'staticRoot': 'build/web',
        'url': 'http://127.0.0.1:8080',
      },
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, hasLength(1));
    final serve = capabilities.items.single;
    expect(serve.kind, CapabilityKind.run);
    expect(serve.mode, RunMode.static);
    expect(serve.staticRoot, 'build/web');
    expect(serve.usesBuiltInServer, isTrue);
    expect(serve.isValid, isTrue);
  });

  test('serve 既没脚本也没 staticRoot 时仍被丢弃', () async {
    await _writeManifest(root, [
      {'id': 'serve_broken', 'kind': 'serve', 'url': 'http://127.0.0.1:8080'},
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, isEmpty);
  });

  test('非法 remoteVersion（公网 http）被忽略', () async {
    await _writeManifest(root, {
      'version': 1,
      'remoteVersion': {
        'scheme': 'file',
        'url': 'http://storyapi.inputstory.com/version.json',
      },
      'capabilities': [
        {
          'id': 'pack',
          'kind': 'build',
          'script': {'path': '.dobuilder/pack.dart'},
        },
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, hasLength(1));
    expect(capabilities.remoteVersion, isNull);
  });

  test('v2 lifecycle.build.environments 解析为多环境并合成构建能力', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'build': {
          'default': 'debug',
          'environments': {
            'debug': {
              'script': {
                'path': 'tool/build.dart',
                'arguments': ['--debug'],
              },
              'artifacts': ['build/web/index.html'],
              'vars': {'FLUTTER_MODE': 'debug'},
              'futureField': 'ignored',
            },
            'release': {
              'script': {
                'path': 'tool/build.dart',
                'arguments': ['--release'],
              },
              'artifacts': ['build/web/index.html'],
            },
          },
        },
      },
      'capabilities': [
        {'id': 'run', 'kind': 'run', 'environment': 'debug'},
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final build = capabilities.build;
    expect(build, isNotNull);
    expect(build!.defaultEnvironment, 'debug');
    expect(build.environments.keys.toList(), ['debug', 'release']);
    expect(build.environments['debug']!.vars, {'FLUTTER_MODE': 'debug'});
    expect(build.environments['release']!.script.arguments, ['--release']);
    // 构建能力合成进 items，供过渡期执行编排与 UI 使用。
    final buildIds = capabilities.items
        .where((item) => item.kind == CapabilityKind.build)
        .map((item) => item.id)
        .toList();
    expect(buildIds, ['build.debug', 'build.release']);
    // run 通过 environment 解析到 buildId，buildFor 能命中合成能力。
    final run = capabilities.items.firstWhere((item) => item.id == 'run');
    expect(run.environment, 'debug');
    expect(run.buildId, 'build.debug');
    expect(capabilities.buildFor(run)?.id, 'build.debug');
  });

  test('v2 lifecycle.deploy 解析为部署验证来源', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'build': {
          'default': 'release',
          'environments': {
            'release': {
              'script': {'path': 'tool/build.dart'},
              'artifacts': ['build/web/index.html'],
            },
          },
        },
        'deploy': {
          'scheme': 'file',
          'url': 'https://inputstorycreator.pages.dev/version.json',
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.remoteVersion, isNotNull);
    expect(capabilities.remoteVersion!.scheme, RemoteVersionScheme.file);
    expect(
      capabilities.remoteVersion!.url,
      'https://inputstorycreator.pages.dev/version.json',
    );
  });

  test('deploy.manualUrl 解析为手动部署入口，非法地址被忽略', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'file',
          'url': 'https://inputstorycreator.pages.dev/version.json',
          'manualUrl': 'https://github.com/zmobs/InputStoryServer/actions',
        },
      },
    });
    final parsed = await ProjectCapabilitiesManifest.read(root.path);
    expect(
      parsed.remoteVersion!.manualUrl,
      'https://github.com/zmobs/InputStoryServer/actions',
    );

    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'file',
          'url': 'https://inputstorycreator.pages.dev/version.json',
          'manualUrl': 'not a url',
        },
      },
    });
    final ignored = await ProjectCapabilitiesManifest.read(root.path);
    expect(ignored.remoteVersion, isNotNull);
    expect(ignored.remoteVersion!.manualUrl, isEmpty);
  });

  test('v2 只有 deploy、没有额外能力时仍保留部署验证', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'endpoint',
          'url': 'https://chat.laizutuan.com/api/version',
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items, isEmpty);
    expect(capabilities.remoteVersion, isNotNull);
    expect(
      capabilities.remoteVersion!.url,
      'https://chat.laizutuan.com/api/version',
    );
    expect(capabilities.deployEnabled, isTrue);
  });

  test('deploy.enabled 缺省为 true，显式 false 表示不部署', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'file',
          'url': 'https://inputstorycreator.pages.dev/version.json',
        },
      },
    });
    final enabled = await ProjectCapabilitiesManifest.read(root.path);
    expect(enabled.remoteVersion!.enabled, isTrue);
    expect(enabled.deployEnabled, isTrue);

    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'file',
          'url': 'https://inputstorycreator.pages.dev/version.json',
          'enabled': false,
        },
      },
    });
    final disabled = await ProjectCapabilitiesManifest.read(root.path);
    expect(disabled.remoteVersion!.enabled, isFalse);
    expect(disabled.deployEnabled, isFalse);
  });

  test('build.completion 缺省为只认默认环境，可配 any / all', () async {
    Map<String, Object?> manifest(String? completion) => {
      'version': 2,
      'lifecycle': {
        'build': {
          'default': 'debug',
          'completion': ?completion,
          'environments': {
            'debug': {
              'script': {
                'path': 'tool/build.dart',
                'arguments': ['debug'],
              },
            },
            'release': {
              'script': {
                'path': 'tool/build.dart',
                'arguments': ['release'],
              },
            },
          },
        },
      },
    };

    await _writeManifest(root, manifest(null));
    final fallback = (await ProjectCapabilitiesManifest.read(root.path)).build!;
    expect(fallback.completion, BuildCompletion.onlyDefault);

    await _writeManifest(root, manifest('any'));
    expect(
      (await ProjectCapabilitiesManifest.read(root.path)).build!.completion,
      BuildCompletion.any,
    );

    await _writeManifest(root, manifest('all'));
    expect(
      (await ProjectCapabilitiesManifest.read(root.path)).build!.completion,
      BuildCompletion.all,
    );
  });

  test('lifecycle.open.enabled 缺省开启，显式 false 关闭打开入口', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'open': {'enabled': false},
      },
      'capabilities': [
        {
          'id': 'run_debug',
          'kind': 'run',
          'label': '打开调试版',
          'environment': 'debug',
        },
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.openEnabled, isFalse);

    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {'build': {}},
      'capabilities': [
        {
          'id': 'run_debug',
          'kind': 'run',
          'label': '打开调试版',
          'environment': 'debug',
        },
      ],
    });
    final fallback = await ProjectCapabilitiesManifest.read(root.path);
    expect(fallback.openEnabled, isTrue);
  });

  test('run 能力可声明 stale 策略，缺省允许运行上次构建', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'build': {
          'default': 'debug',
          'environments': {
            'debug': {
              'script': {'path': 'tool/build.dart'},
              'artifacts': ['dist/*.exe'],
            },
          },
        },
      },
      'capabilities': [
        {
          'id': 'run_debug',
          'kind': 'run',
          'label': '运行调试版',
          'environment': 'debug',
        },
        {
          'id': 'verify_release',
          'kind': 'run',
          'label': '验证发布包',
          'environment': 'debug',
          'stale': 'block',
        },
        {
          'id': 'run_fresh',
          'kind': 'run',
          'label': '构建后运行',
          'environment': 'debug',
          'stale': 'build',
        },
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.byId('run_debug')!.stale, RunStalePolicy.warn);
    expect(capabilities.byId('verify_release')!.stale, RunStalePolicy.block);
    expect(capabilities.byId('run_fresh')!.stale, RunStalePolicy.build);
    // 默认值不写回清单。
    expect(
      capabilities.byId('run_debug')!.toJson().containsKey('stale'),
      isFalse,
    );
    expect(capabilities.byId('verify_release')!.toJson()['stale'], 'block');
    expect(capabilities.byId('run_fresh')!.toJson()['stale'], 'build');
  });

  test('v2 未配置 deploy 时 remoteVersion 为空（默认视为部署成功）', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'build': {
          'default': 'debug',
          'environments': {
            'debug': {
              'script': {'path': 'tool/build.dart'},
            },
          },
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.remoteVersion, isNull);
    expect(capabilities.build, isNotNull);
  });

  test('v1 单个构建能力反向产出默认构建环境', () async {
    await _writeManifest(root, {
      'version': 1,
      'capabilities': [
        {
          'id': 'pack',
          'kind': 'build',
          'script': {'path': '.dobuilder/pack.dart'},
          'artifacts': ['dist/*.zip'],
        },
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final build = capabilities.build;
    expect(build, isNotNull);
    expect(build!.defaultEnvironment, 'pack');
    expect(build.environments['pack']!.artifacts, ['dist/*.zip']);
    // items 仍保留原构建能力（行为不变）。
    expect(capabilities.items.map((item) => item.id).toList(), ['pack']);
  });

  test('v1 多个构建能力映射为多个具名环境', () async {
    await _writeManifest(root, [
      {
        'id': 'build_debug',
        'kind': 'build',
        'scriptPath': '.dobuilder/debug.dart',
      },
      {
        'id': 'build_release',
        'kind': 'build',
        'scriptPath': '.dobuilder/release.dart',
      },
    ]);
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final build = capabilities.build;
    expect(build, isNotNull);
    expect(build!.environments.keys.toList(), ['build_debug', 'build_release']);
    expect(build.defaultEnvironment, 'build_debug');
  });

  test('v3 deploy 容器解析为 verify + manualUrl', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {
          'manualUrl': 'https://github.com/o/r/actions',
          'verify': {
            'scheme': 'file',
            'url': 'https://example.com/version.json',
          },
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.deployment, isNotNull);
    expect(capabilities.remoteVersion, isNotNull);
    expect(capabilities.remoteVersion!.url, 'https://example.com/version.json');
    expect(capabilities.manualUrl, 'https://github.com/o/r/actions');
    expect(capabilities.deployEnabled, isTrue);
  });

  test('v3 lifecycle.deploy 只有 manualUrl 时也算已配置', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'deploy': {'manualUrl': 'https://github.com/o/r/actions'},
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.deployment, isNotNull);
    expect(capabilities.remoteVersion, isNull);
    expect(capabilities.manualUrl, 'https://github.com/o/r/actions');
  });

  test('v3 构建环境声明 runner github 合成远程构建能力', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'build': {
          'environments': {
            'release-gh': {
              'runner': 'github',
              'github': {
                'repo': 'owner/repo',
                'workflow': 'build.yml',
                'artifact': 'app',
                'inputs': {'flavor': 'release'},
              },
              'artifacts': ['dist/release/*.exe'],
            },
          },
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final remote = capabilities.items.where((item) => item.isRemoteBuild);
    expect(remote, hasLength(1));
    expect(remote.first.id, 'build.release-gh');
    expect(remote.first.github!.repo, 'owner/repo');
    expect(remote.first.github!.inputs['flavor'], 'release');
    expect(remote.first.script, isNull);
    // 切执行方式 / 改 inputs 都体现在构建签名里。
    final other = ProjectCapability(
      id: 'build.release-gh',
      kind: CapabilityKind.build,
      environment: 'release-gh',
      runner: BuildRunner.github,
      github: const GitHubBuildConfig(
        repo: 'owner/repo',
        workflow: 'build.yml',
        artifact: 'app',
        inputs: {'flavor': 'debug'},
      ),
    );
    expect(remote.first.buildSignature, isNot(other.buildSignature));
  });

  test('v3 github 构建缺 artifact 时被丢弃', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'build': {
          'environments': {
            'broken': {
              'runner': 'github',
              'github': {'workflow': 'build.yml'},
            },
          },
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.items.where((item) => item.isRemoteBuild), isEmpty);
  });

  test('v3 run 能力仍按 environment 解析到远程构建环境', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'build': {
          'environments': {
            'release-gh': {
              'runner': 'github',
              'github': {'workflow': 'build.yml', 'artifact': 'app'},
              'artifacts': ['dist/app.exe'],
            },
          },
        },
      },
      'capabilities': [
        {'id': 'verify', 'kind': 'run', 'environment': 'release-gh'},
      ],
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final run = capabilities.byId('verify')!;
    expect(run.buildId, 'build.release-gh');
    final build = capabilities.buildFor(run);
    expect(build, isNotNull);
    expect(build!.isRemoteBuild, isTrue);
  });

  test('v2 平铺 deploy 仍能被包装成部署容器', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'deploy': {
          'scheme': 'file',
          'url': 'https://example.com/version.json',
          'manualUrl': 'https://github.com/o/r/actions',
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.deployment, isNotNull);
    expect(capabilities.remoteVersion!.url, 'https://example.com/version.json');
    expect(capabilities.manualUrl, 'https://github.com/o/r/actions');
  });

  test('v3 lifecycle.artifacts 解析为显式平台与 artifact 目标', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'artifacts': {
          'source': 'github-actions',
          'repo': 'owner/repo',
          'ref': 'main',
          'workflow': 'build-agents.yml',
          'targets': [
            {'platform': 'windows', 'artifact': 'agent-windows'},
            {'platform': 'macos', 'artifact': 'agent-macos'},
            {'platform': 'linux', 'artifact': 'agent-linux'},
          ],
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    final artifacts = capabilities.artifacts;
    expect(artifacts, isNotNull);
    expect(artifacts!.source, ArtifactSource.githubActions);
    expect(artifacts.workflow, 'build-agents.yml');
    expect(artifacts.repo, 'owner/repo');
    expect(artifacts.ref, 'main');
    expect(artifacts.targets.map((target) => target.platform), [
      'windows',
      'macos',
      'linux',
    ]);
    expect(artifacts.targets.map((target) => target.artifact), [
      'agent-windows',
      'agent-macos',
      'agent-linux',
    ]);
  });

  test('v2 lifecycle.artifacts 同样能被解析', () async {
    await _writeManifest(root, {
      'version': 2,
      'lifecycle': {
        'artifacts': {
          'workflow': 'build.yml',
          'targets': [
            {'platform': 'linux', 'artifact': 'agent-linux'},
          ],
        },
      },
    });
    final capabilities = await ProjectCapabilitiesManifest.read(root.path);
    expect(capabilities.artifacts, isNotNull);
    expect(capabilities.artifacts!.targets.single.artifact, 'agent-linux');
  });

  test('lifecycle.artifacts 的非法声明与重复平台会被忽略', () async {
    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'artifacts': {
          'workflow': 'build.yml',
          'targets': [
            {'platform': 'windows', 'artifact': 'agent-windows'},
            {'platform': 'windows', 'artifact': 'agent-windows-2'},
            {'platform': '', 'artifact': 'agent-macos'},
            {'platform': 'linux'},
          ],
        },
      },
    });
    final parsed = await ProjectCapabilitiesManifest.read(root.path);
    expect(parsed.artifacts, isNotNull);
    expect(parsed.artifacts!.source, ArtifactSource.githubActions);
    expect(parsed.artifacts!.targets, hasLength(1));
    expect(parsed.artifacts!.targets.single.artifact, 'agent-windows');

    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'artifacts': {'workflow': 'build.yml'},
      },
    });
    final missingTargets = await ProjectCapabilitiesManifest.read(root.path);
    expect(missingTargets.artifacts, isNull);

    await _writeManifest(root, {
      'version': 3,
      'lifecycle': {
        'artifacts': {
          'source': 'gitlab',
          'workflow': 'build.yml',
          'targets': [
            {'platform': 'windows', 'artifact': 'app'},
          ],
        },
      },
    });
    final unknownSource = await ProjectCapabilitiesManifest.read(root.path);
    expect(unknownSource.artifacts, isNull);
  });
}
