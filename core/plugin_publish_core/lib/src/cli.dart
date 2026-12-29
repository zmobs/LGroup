import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:path/path.dart' as p;

import 'config.dart';
import 'errors.dart';
import 'git_repository.dart';
import 'github_client.dart';
import 'market_client.dart';
import 'market_session.dart';
import 'plugin_pack.dart';
import 'plugin_package.dart';
import 'plugin_push.dart';
import 'plugin_repo_registry.dart';
import 'plugin_scaffold.dart';
import 'plugin_smoke.dart';
import 'plugin_test.dart';
import 'publish_broker_endpoint.dart';
import 'publisher.dart';
import 'sdk_assets_writer.dart';

/// 成功。
const int exitOk = 0;

/// 未分类内部错误。
const int exitUnexpected = 1;

/// 参数错误。
const int exitUsage = 2;

/// 凭据缺失/无效。
const int exitAuth = 3;

/// 网络或 GitHub 接口错误。
const int exitNetwork = 4;

/// Actions 构建失败/超时、git 失败。
const int exitBuild = 5;

/// Release 资产不合格。
const int exitReleaseInvalid = 6;

/// 市场状态冲突（登记/同步/上架）。
const int exitMarketConflict = 7;

/// 本地插件包校验失败。
const int exitPluginInvalid = 8;

/// 台账/市场里找不到对象。
const int exitNotFound = 9;

/// `pluginctl` 入口：解析参数、装配客户端、把结果翻译成 JSON/人读输出与退出码。
Future<int> runPluginPublishCli(
  List<String> argv, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  PublishConfig? config,
  GitHubApi? github,
  MarketApi? market,
  GitApi Function(Directory directory)? gitFactory,
  Future<void> Function(Duration duration)? sleeper,
  Future<String> Function(String message)? prompt,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;
  final parsed = _parseArgs(argv);
  final json = parsed.flags.contains('json');

  void emitOk(Object? data) {
    if (json) {
      stdoutSink.writeln(
        jsonEncode(<String, Object?>{'ok': true, 'data': data}),
      );
    } else {
      _printHuman(parsed.command, data, stdoutSink);
    }
  }

  int emitError(Object error) {
    final (code, message, exitCode) = _describeError(error);
    if (json) {
      stdoutSink.writeln(
        jsonEncode(<String, Object?>{
          'ok': false,
          'code': code,
          'error': message,
        }),
      );
    } else {
      stderrSink.writeln('错误：$message');
    }
    return exitCode;
  }

  final command = parsed.command;
  if (command == null || command.isEmpty) {
    stdoutSink.writeln(_usage);
    return exitUsage;
  }
  if (command == 'help' || parsed.flags.contains('help')) {
    stdoutSink.writeln(_usage);
    return exitOk;
  }
  final unknown = <String>{
    for (final key in parsed.options.keys)
      if (!_valueOptions.contains(key)) '--$key',
    for (final key in parsed.flags)
      if (!_booleanFlags.contains(key)) '--$key',
  };
  if (unknown.isNotEmpty) {
    stdoutSink.writeln(
      json
          ? jsonEncode(<String, Object?>{
              'ok': false,
              'code': 'usage',
              'error': '未知选项：${unknown.join('、')}',
            })
          : '错误：未知选项：${unknown.join('、')}（用 pluginctl help 看用法）',
    );
    return exitUsage;
  }

  // validate 只读本地文件，不应该因为配置/令牌/网络问题失败。
  if (command == 'validate') {
    final dir = _positionalOr(parsed, 0, parsed.options['dir']);
    if (dir.isEmpty) {
      stdoutSink.writeln(
        json
            ? jsonEncode(<String, Object?>{
                'ok': false,
                'code': 'usage',
                'error': 'validate 需要插件目录：pluginctl validate <目录>',
              })
            : '错误：validate 需要插件目录：pluginctl validate <目录>',
      );
      return exitUsage;
    }
    try {
      final package = await loadPluginPackage(Directory(dir));
      if (json) {
        stdoutSink.writeln(
          jsonEncode(<String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              'plugin': package.manifest.toJson(),
              'uiOk': true,
              'renderOk': package.renderChecked,
            },
          }),
        );
      } else {
        stdoutSink.writeln(
          '✓ ${package.manifest.name} ${package.manifest.version}'
          '（${package.manifest.id}）：'
          '${package.renderChecked ? 'manifest / ui / render' : 'manifest / ui'}'
          ' 校验通过',
        );
      }
      return exitOk;
    } on Object catch (error) {
      return emitError(error);
    }
  }

  // pack 只读本地文件并把 zip 写到本地目录，不需要配置/令牌/网络。
  if (command == 'pack') {
    final dir = _positionalOr(parsed, 0, parsed.options['dir']);
    final version = (parsed.options['version'] ?? '').trim();
    if (dir.isEmpty || version.isEmpty) {
      stdoutSink.writeln(
        json
            ? jsonEncode(<String, Object?>{
                'ok': false,
                'code': 'usage',
                'error': 'pack 需要插件目录与版本：pluginctl pack <目录> --version 1.0.0',
              })
            : '错误：pack 需要插件目录与版本：pluginctl pack <目录> --version 1.0.0',
      );
      return exitUsage;
    }
    try {
      final result = await packPluginPackage(
        directory: Directory(dir),
        version: version,
      );
      final outOption = (parsed.options['out'] ?? '').trim();
      final outDirectory = Directory(
        outOption.isNotEmpty ? outOption : p.join(dir, 'dist'),
      );
      await outDirectory.create(recursive: true);
      final zipFile = File(p.join(outDirectory.path, result.fileName));
      await zipFile.writeAsBytes(result.bytes, flush: true);
      final shaFile = File('${zipFile.path}.sha256');
      await shaFile.writeAsString(
        packSha256Sidecar(result.sha256),
        flush: true,
      );
      if (json) {
        stdoutSink.writeln(
          jsonEncode(<String, Object?>{
            'ok': true,
            'data': <String, Object?>{
              ...result.toJson(),
              'zip': zipFile.path,
              'sha256File': shaFile.path,
            },
          }),
        );
      } else {
        stdoutSink.writeln(
          '✓ 已打包 ${zipFile.path}（${result.size} 字节，sha256=${result.sha256}）',
        );
      }
      return exitOk;
    } on Object catch (error) {
      return emitError(error);
    }
  }

  // test 只读本地插件与运行 Node 测试，不解析凭据、不访问网络。
  if (command == 'test') {
    final all = parsed.flags.contains('all');
    final requireTests = parsed.flags.contains('require-tests');
    final updateSnapshots = parsed.flags.contains('update-snapshots');
    final directories = <Directory>[];
    if (all) {
      final explicit = (parsed.options['plugin-root'] ?? '').trim();
      final candidates = <String>[
        if (explicit.isNotEmpty) explicit,
        p.join(Directory.current.path, '..', 'lg-plugin'),
        p.join(Directory.current.path, '..', '..', 'lg-plugin'),
      ];
      final rootPath = candidates.firstWhere(
        (candidate) => File(p.join(candidate, 'README.md')).existsSync(),
        orElse: () => '',
      );
      if (rootPath.isEmpty) {
        stdoutSink.writeln(
          json
              ? jsonEncode(<String, Object?>{
                  'ok': false,
                  'code': 'usage',
                  'error': 'test --all 找不到插件仓库：用 --plugin-root <目录> 指定',
                })
              : '错误：test --all 找不到插件仓库：用 --plugin-root <目录> 指定',
        );
        return exitUsage;
      }
      final root = Directory(rootPath);
      final entries = root.listSync().whereType<Directory>().where((entry) {
        return File(p.join(entry.path, 'manifest.json')).existsSync();
      }).toList()..sort((a, b) => a.path.compareTo(b.path));
      directories.addAll(entries);
      if (directories.isEmpty) {
        stdoutSink.writeln(
          json
              ? jsonEncode(<String, Object?>{
                  'ok': false,
                  'code': 'not_found',
                  'error': '插件仓库里没有带 manifest.json 的插件目录：$rootPath',
                })
              : '错误：插件仓库里没有带 manifest.json 的插件目录：$rootPath',
        );
        return exitNotFound;
      }
    } else {
      final dir = _positionalOr(parsed, 0, parsed.options['dir']).trim();
      if (dir.isEmpty) {
        stdoutSink.writeln(
          json
              ? jsonEncode(<String, Object?>{
                  'ok': false,
                  'code': 'usage',
                  'error': 'test 需要插件目录：pluginctl test <目录> [--all --plugin-root <目录>]',
                })
              : '错误：test 需要插件目录：pluginctl test <目录> [--all --plugin-root <目录>]',
        );
        return exitUsage;
      }
      directories.add(Directory(dir));
    }
    try {
      final reports = <Map<String, Object?>>[];
      for (final directory in directories) {
        final report = await runPluginTestSuite(
          directory,
          requireTests: requireTests,
          updateSnapshots: updateSnapshots,
        );
        reports.add(report.toJson());
      }
      emitOk(<String, Object?>{'count': reports.length, 'plugins': reports});
      return exitOk;
    } on Object catch (error) {
      return emitError(error);
    }
  }

  // docs / sdk 只读本地元数据或写本地文件，不解析凭据、不访问网络。
  if (command == 'docs') {
    final filter = _positionalOr(parsed, 0, parsed.options['group']).trim();
    final format = (parsed.options['format'] ?? 'md').trim().toLowerCase();
    if (format != 'md' && format != 'json') {
      stdoutSink.writeln(
        json
            ? jsonEncode(<String, Object?>{
                'ok': false,
                'code': 'usage',
                'error': 'docs --format 只支持 md / json',
              })
            : '错误：docs --format 只支持 md / json',
      );
      return exitUsage;
    }
    final actions = <PluginHostActionSpec>[
      for (final spec in kPluginHostActions)
        if (filter.isEmpty || spec.id.contains(filter) || spec.group == filter)
          spec,
    ];
    if (actions.isEmpty) {
      stdoutSink.writeln(
        json
            ? jsonEncode(<String, Object?>{
                'ok': false,
                'code': 'not_found',
                'error': '没有匹配的 Host API：$filter',
              })
            : '没有匹配的 Host API：$filter',
      );
      return exitNotFound;
    }
    if (format == 'json' || json) {
      stdoutSink.writeln(
        jsonEncode(<String, Object?>{
          'ok': true,
          'data': <String, Object?>{
            'schemaVersion': kPluginSdkSchemaVersion,
            'apiVersion': PluginManifest.supportedApiVersion,
            'actions': <Object?>[for (final spec in actions) spec.toJson()],
          },
        }),
      );
    } else {
      stdoutSink.writeln(buildHostApiMarkdown(filter: filter));
    }
    return exitOk;
  }

  if (command == 'sdk') {
    final out = (parsed.options['out'] ?? '').trim();
    final target = out.isNotEmpty ? out : _defaultTemplateDirectory();
    if (target == null || target.isEmpty) {
      stdoutSink.writeln(
        json
            ? jsonEncode(<String, Object?>{
                'ok': false,
                'code': 'usage',
                'error': '找不到 plugin-template，请用 --out <目录> 指定',
              })
            : '错误：找不到 plugin-template，请用 --out <目录> 指定',
      );
      return exitUsage;
    }
    try {
      final result = await writePluginSdkAssets(Directory(target));
      if (json) {
        stdoutSink.writeln(
          jsonEncode(<String, Object?>{'ok': true, 'data': result.toJson()}),
        );
      } else {
        stdoutSink.writeln('✓ SDK 资产已写入 ${result.outputDirectory}');
        for (final file in result.files) {
          stdoutSink.writeln('  $file');
        }
      }
      return exitOk;
    } on Object catch (error) {
      return emitError(error);
    }
  }

  GitHubClient? createdGitHub;
  MarketClient? createdMarket;
  MarketSessionManager? createdSession;
  try {
    final localShip = command == 'ship' && !parsed.flags.contains('github');
    var resolved =
        config ??
        await PublishConfig.resolve(
          environment: environment,
          dataDirectory: parsed.options['data-dir'],
          serverUrl: parsed.options['server'],
          githubApiBase: parsed.options['github-api'],
          useGitCredential: !localShip,
        );
    final timeoutSeconds = int.tryParse(parsed.options['timeout'] ?? '');
    final pollSeconds = int.tryParse(parsed.options['poll'] ?? '');
    if (timeoutSeconds != null || pollSeconds != null) {
      resolved = resolved.copyWith(
        buildTimeout: timeoutSeconds == null
            ? null
            : Duration(seconds: timeoutSeconds.clamp(10, 6 * 3600)),
        pollInterval: pollSeconds == null
            ? null
            : Duration(seconds: pollSeconds.clamp(1, 120)),
      );
    }

    final gh =
        github ??
        (createdGitHub = GitHubClient(
          token: resolved.githubToken ?? '',
          apiBase: resolved.githubApiBase,
          timeout: resolved.requestTimeout,
        ));
    // 市场发布优先级：管理台本机代理（有登录态、无长期凭据）→ 本机 owner
    // 会话（pluginctl login，受限 scope）→ 服务端应急 ADMIN_TOKEN。
    final explicitServer = (parsed.options['server'] ?? '').trim().isNotEmpty;
    final broker = market == null && !explicitServer
        ? await PublishBrokerEndpoint.discover(resolved.dataDirectory)
        : null;
    final home = resolved.homeDirectory;
    final signedIn = home != null && market == null && broker == null
        ? await (createdSession = MarketSessionManager(
            store: MarketSessionStore(homeDirectory: home),
            timeout: resolved.requestTimeout,
          )).load()
        : false;
    final mk =
        market ??
        (createdMarket = MarketClient(
          serverUrl: broker?.proxyUrl ?? resolved.marketServerUrl,
          adminToken:
              broker?.keypass ??
              (signedIn ? '' : (resolved.marketAdminToken ?? '')),
          tokenProvider: broker == null && signedIn
              ? createdSession!.accessToken
              : null,
          timeout: resolved.requestTimeout,
        ));
    final registry = PluginRepoRegistry(resolved.registryFile);
    final resolveGit =
        gitFactory ?? (Directory directory) => GitRepository(directory);
    final publisher = PluginPublisher(
      github: gh,
      market: mk,
      registry: registry,
      config: resolved,
      gitFactory: resolveGit,
      sleeper: sleeper,
    );

    switch (command) {
      case 'init':
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        final dir = (parsed.options['dir'] ?? '').trim();
        if (id.isEmpty || dir.isEmpty) {
          throw const PluginPublishException(
            'init 需要插件 id 与目标目录：'
            'pluginctl init com.example.demo --dir ./plugins/com.example.demo',
            code: 'usage',
            exitCode: 2,
          );
        }
        final templatePath = (parsed.options['from'] ?? '').trim().isNotEmpty
            ? parsed.options['from']!.trim()
            : _defaultTemplateDirectory();
        if (templatePath == null || templatePath.isEmpty) {
          throw const PluginPublishException(
            '找不到插件模板：用 --from <plugin-template 目录> 指定',
            code: 'usage',
            exitCode: 2,
          );
        }
        final scaffold = await initPluginDirectory(
          pluginId: id,
          target: Directory(dir),
          template: Directory(templatePath),
          name: parsed.options['name'],
          description: parsed.options['description'],
          version: (parsed.options['version'] ?? '1.0.0').trim(),
          force: parsed.flags.contains('force'),
        );
        emitOk(scaffold.toJson());
        return exitOk;

      case 'clone':
        final arg = _positionalOr(parsed, 0, parsed.options['id']);
        final dir = (parsed.options['dir'] ?? '').trim();
        if (dir.isEmpty) {
          throw const PluginPublishException(
            'clone 需要目标目录：'
            'pluginctl clone <id|owner/repo> --dir ./plugins/com.example.demo',
            code: 'usage',
            exitCode: 2,
          );
        }
        final rawRepo = (parsed.options['repo'] ?? '').trim().isNotEmpty
            ? parsed.options['repo']
            : arg.contains('/')
            ? arg
            : (await registry.find(arg))?.repo;
        final repo = normalizeRepo(rawRepo);
        if (repo == null) {
          throw PluginPublishException(
            '不知道要克隆哪个仓库：$arg；给 --repo owner/name，或先 release 一次写台账',
            code: 'usage',
            exitCode: 2,
          );
        }
        await GitRepository.clone(
          'https://github.com/$repo.git',
          Directory(dir),
        );
        emitOk(<String, Object?>{'repo': repo, 'directory': dir});
        return exitOk;

      case 'push':
        final dir = _positionalOr(parsed, 0, parsed.options['dir']);
        if (dir.isEmpty) {
          throw const PluginPublishException(
            'push 需要插件目录：pluginctl push ./plugins/com.example.demo',
            code: 'usage',
            exitCode: 2,
          );
        }
        final pushed = await pushPluginDirectory(
          directory: Directory(dir),
          gitFactory: resolveGit,
          repo: parsed.options['repo'],
          message: parsed.options['message'],
          branch: (parsed.options['branch'] ?? 'main').trim(),
        );
        emitOk(pushed.toJson());
        return exitOk;

      case 'release':
        final dir = _positionalOr(parsed, 0, parsed.options['dir']);
        final version = (parsed.options['version'] ?? '').trim();
        if (dir.isEmpty || version.isEmpty) {
          throw const PluginPublishException(
            'release 需要目录与版本：pluginctl release <目录> --version 1.0.0',
            code: 'usage',
            exitCode: 2,
          );
        }
        final outcome = await publisher.release(
          directory: dir,
          version: version,
          repo: parsed.options['repo'],
          expectedTargets: _targets(parsed.options['targets']),
          pushTag: !parsed.flags.contains('no-push'),
          wait: !parsed.flags.contains('no-wait'),
          allowDirty: parsed.flags.contains('allow-dirty'),
          verifyBytes: parsed.flags.contains('verify-bytes'),
          workflowName: parsed.options['workflow'],
        );
        emitOk(outcome.toJson());
        return exitOk;

      case 'publish':
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        final version = (parsed.options['version'] ?? '').trim();
        if (id.isEmpty || version.isEmpty) {
          throw const PluginPublishException(
            'publish 需要插件 id 与版本：'
            'pluginctl publish <id> --version 1.0.0 [--dir <目录>]',
            code: 'usage',
            exitCode: 2,
          );
        }
        final outcome = await publisher.publish(
          pluginId: id,
          version: version,
          tag: parsed.options['tag'],
          repo: parsed.options['repo'],
          name: parsed.options['name'],
          description: parsed.options['description'],
          directory: parsed.options['dir'],
        );
        emitOk(outcome.toJson());
        return exitOk;

      case 'ship':
        final dir = _positionalOr(parsed, 0, parsed.options['dir']);
        final version = (parsed.options['version'] ?? '').trim();
        if (dir.isEmpty || version.isEmpty) {
          throw const PluginPublishException(
            'ship 需要目录与版本：pluginctl ship <目录> --version 1.0.0',
            code: 'usage',
            exitCode: 2,
          );
        }
        if (parsed.flags.contains('github')) {
          final outcome = await publisher.ship(
            directory: dir,
            version: version,
            repo: parsed.options['repo'],
            expectedTargets: _targets(parsed.options['targets']),
            pushTag: !parsed.flags.contains('no-push'),
            wait: !parsed.flags.contains('no-wait'),
            allowDirty: parsed.flags.contains('allow-dirty'),
            verifyBytes: parsed.flags.contains('verify-bytes'),
            workflowName: parsed.options['workflow'],
          );
          emitOk(outcome.toJson());
        } else {
          final outcome = await publisher.shipLocal(
            directory: dir,
            version: version,
            repo: parsed.options['repo'],
          );
          emitOk(outcome.toJson());
        }
        return exitOk;

      case 'repo':
        final sub = parsed.subcommand;
        if (sub != 'create') {
          throw const PluginPublishException(
            'repo 只支持 create：pluginctl repo create <id> --owner <账号/组织>',
            code: 'usage',
            exitCode: 2,
          );
        }
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        final owner = (parsed.options['owner'] ?? '').trim();
        if (id.isEmpty || owner.isEmpty) {
          throw const PluginPublishException(
            'repo create 需要插件 id 与 --owner：'
            'pluginctl repo create com.example.demo --owner my-org',
            code: 'usage',
            exitCode: 2,
          );
        }
        final name = (parsed.options['name'] ?? id).trim();
        final template =
            (parsed.options['template'] ?? '$owner/dobuilder-plugin-template')
                .trim();
        final repo = await gh.createFromTemplate(
          owner: owner,
          name: name,
          templateRepo: template,
          privateRepo: !parsed.flags.contains('public'),
          description: (parsed.options['description'] ?? '').trim(),
        );
        await registry.upsert(
          PluginRepoRecord(
            id: id,
            repo: repo.fullName,
            name: id,
            description: (parsed.options['description'] ?? '').trim(),
            marketStatus: 'registered',
          ),
        );
        emitOk(<String, Object?>{
          'pluginId': id,
          'repo': repo.fullName,
          'htmlUrl': repo.htmlUrl,
          'template': template,
        });
        return exitOk;

      case 'revoke':
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        final version = (parsed.options['version'] ?? '').trim();
        if (id.isEmpty || version.isEmpty) {
          throw const PluginPublishException(
            'revoke 需要 id 与版本：'
            'pluginctl revoke <id> --version 1.0.0 --reason "..."',
            code: 'usage',
            exitCode: 2,
          );
        }
        await mk.revoke(
          id: id,
          version: version,
          reason: parsed.options['reason'] ?? '',
        );
        final record = await registry.find(id);
        if (record != null) {
          await registry.upsert(
            record.copyWith(marketStatus: 'revoked', marketVersion: ''),
          );
        }
        emitOk(<String, Object?>{
          'pluginId': id,
          'version': version,
          'revoked': true,
        });
        return exitOk;

      case 'login':
        final manager = createdSession;
        if (manager == null) {
          throw const PluginPublishException(
            '无法保存登录态：当前配置没有用户目录（~/.config/dobuilder）',
            code: 'usage',
            exitCode: 2,
          );
        }
        final emailOption = (parsed.options['email'] ?? '').trim();
        final email = emailOption.isNotEmpty
            ? emailOption
            : (await _readPrompt(prompt, 'owner 账号邮箱：')).trim();
        if (!email.contains('@')) {
          throw const PluginPublishException(
            '邮箱无效：pluginctl login --email you@example.com',
            code: 'usage',
            exitCode: 2,
          );
        }
        var code = (parsed.options['code'] ?? '').trim();
        if (code.isEmpty) {
          code = (await _readPrompt(prompt, '认证器验证码：')).trim();
        }
        if (code.isEmpty) {
          throw const PluginPublishException(
            '缺少认证器验证码：交互输入，或用 --code 传入 6 位验证码',
            code: 'usage',
            exitCode: 2,
          );
        }
        final session = await manager.login(
          serverUrl: resolved.marketServerUrl,
          email: email,
          code: code,
        );
        emitOk(<String, Object?>{
          'email': session.email,
          'server': session.serverUrl,
          'refreshExpiresAt': session.refreshExpiresAt.toIso8601String(),
          'savedTo': manager.store.file.path,
        });
        return exitOk;

      case 'logout':
        final manager = createdSession;
        if (manager == null) {
          throw const PluginPublishException(
            '无法读取登录态：当前配置没有用户目录（~/.config/dobuilder）',
            code: 'usage',
            exitCode: 2,
          );
        }
        final wasSignedIn = await manager.load();
        await manager.logout();
        emitOk(<String, Object?>{
          'loggedOut': true,
          'wasSignedIn': wasSignedIn,
        });
        return exitOk;

      case 'smoke':
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        if (id.isEmpty) {
          throw const PluginPublishException(
            'smoke 需要插件 id：pluginctl smoke <id> [--version 1.0.0]',
            code: 'usage',
            exitCode: 2,
          );
        }
        final version = (parsed.options['version'] ?? '').trim();
        final target = (parsed.options['target'] ?? '').trim();
        // smoke 只读市场公开接口，不走管理台短期代理口令，避免口令过期影响发布后校验。
        final smokeMarket =
            market ??
            MarketClient(
              serverUrl: resolved.marketServerUrl,
              timeout: resolved.requestTimeout,
            );
        try {
          final result = await runMarketSmoke(
            market: smokeMarket,
            serverUrl: resolved.marketServerUrl,
            pluginId: id,
            expectedVersion: version.isEmpty ? null : version,
            target: target.isEmpty ? null : target,
          );
          emitOk(result);
          return exitOk;
        } finally {
          if (market == null) {
            (smokeMarket as MarketClient).close();
          }
        }
      case 'status':
        final id = _positionalOr(parsed, 0, parsed.options['id']);
        final statuses = await publisher.status(
          pluginId: id.isEmpty ? null : id,
        );
        emitOk(<String, Object?>{
          'count': statuses.length,
          'plugins': <Object?>[for (final item in statuses) item.toJson()],
        });
        return exitOk;

      case 'doctor':
        final report = await publisher.doctor();
        final checks = <DoctorCheck>[
          DoctorCheck(
            name: 'publish_broker',
            ok: broker != null,
            detail: broker != null
                ? '管理台本机代理可用（127.0.0.1:${broker.port}，短期 CLI 口令）'
                : '未检测到管理台代理：可在管理台「CLI」分区生成口令，或用 pluginctl login 回退',
          ),
          ...report.checks,
        ];
        final merged = DoctorReport(checks);
        emitOk(merged.toJson());
        return merged.ok ? exitOk : exitUnexpected;

      default:
        throw PluginPublishException(
          '未知命令：$command（用 pluginctl help 看用法）',
          code: 'usage',
          exitCode: 2,
        );
    }
  } on Object catch (error) {
    return emitError(error);
  } finally {
    createdSession?.close();
    createdGitHub?.close();
    createdMarket?.close();
  }
}

Future<String> _readPrompt(
  Future<String> Function(String message)? prompt,
  String message,
) {
  if (prompt != null) {
    return prompt(message);
  }
  stdout.write(message);
  return Future<String>.value((stdin.readLineSync() ?? '').trim());
}

String _positionalOr(_ParsedArgs parsed, int index, String? fallback) {
  if (parsed.positional.length > index &&
      parsed.positional[index].trim().isNotEmpty) {
    return parsed.positional[index].trim();
  }
  return (fallback ?? '').trim();
}

Set<String> _targets(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return const <String>{};
  }
  return <String>{
    for (final item in raw.split(','))
      if (item.trim().isNotEmpty) item.trim(),
  };
}

String? _defaultTemplateDirectory() {
  for (final candidate in <String>[
    'plugin-template',
    '../plugin-template',
    '../../plugin-template',
  ]) {
    final directory = Directory(candidate);
    if (directory.existsSync()) {
      return directory.path;
    }
  }
  final fromEnv = Platform.environment['DOBUILDER_PLUGIN_TEMPLATE']?.trim();
  if (fromEnv != null &&
      fromEnv.isNotEmpty &&
      Directory(fromEnv).existsSync()) {
    return fromEnv;
  }
  return null;
}

(String, String, int) _describeError(Object error) {
  if (error is PluginPublishException) {
    return (error.code, error.message, error.exitCode);
  }
  if (error is GitHubException) {
    final exit = switch (error.code) {
      'auth' => exitAuth,
      'network' => exitNetwork,
      'not_found' => exitNotFound,
      _ => exitNetwork,
    };
    return (error.code, error.message, exit);
  }
  if (error is MarketException) {
    final exit = switch (error.code) {
      'auth' => exitAuth,
      'network' => exitNetwork,
      'not_found' => exitNotFound,
      'conflict' => exitMarketConflict,
      _ => exitMarketConflict,
    };
    return (error.code, error.message, exit);
  }
  if (error is GitException) {
    return (error.code, error.message, exitBuild);
  }
  if (error is FileSystemException) {
    return ('io_error', '$error', exitUnexpected);
  }
  return ('internal', '$error', exitUnexpected);
}

void _printHuman(String? command, Object? data, StringSink out) {
  final map = data is Map<String, Object?> ? data : const <String, Object?>{};
  switch (command) {
    case 'test':
      final plugins = map['plugins'];
      if (plugins is List) {
        for (final raw in plugins) {
          if (raw is! Map) {
            continue;
          }
          final tests = raw['tests'];
          final skipped = tests is Map && tests['skipped'] == true;
          out.writeln(
            '✓ ${raw['id']} ${raw['version']}：'
            '${raw['renderChecked'] == true ? 'manifest / ui / render' : 'manifest / ui'}'
            ' / 声明一致 / 打包往返 / '
            '${skipped ? '无 tests/*.test.mjs（跳过）' : 'Node 测试通过'}',
          );
        }
      }
      return;
    case 'validate':
      final plugin = map['plugin'];
      if (plugin is Map) {
        out.writeln(
          '✓ ${plugin['name']} ${plugin['version']}（${plugin['id']}）'
          '：${map['renderOk'] == true ? 'manifest / ui / render' : 'manifest / ui'}'
          ' 校验通过',
        );
      } else {
        out.writeln('✓ 插件包校验通过');
      }
      return;
    case 'release':
      out.writeln('✓ tag ${map['tag']} 已推送；仓库 ${map['repo']}');
      final run = map['run'];
      if (run is Map) {
        out.writeln(
          '  Actions run ${run['id']}：${run['conclusion']} ${run['htmlUrl']}',
        );
      }
      final release = map['release'];
      if (release is Map) {
        out.writeln('  Release：${release['htmlUrl']}');
      }
      out.writeln('  资产：${_assetSummary(map['verification'])}');
      return;
    case 'publish':
      out.writeln(
        '✓ 市场已上架 ${map['pluginId']} ${map['version']}'
        '（登记：${map['registered'] == true ? '新建' : '已存在'}）',
      );
      final sync = map['sync'];
      if (sync is Map) {
        out.writeln('  市场产物：${_artifactSummary(sync['artifacts'])}');
      }
      final resolved = map['resolved'];
      if (resolved is Map) {
        out.writeln('  resolve：${resolved['version']} 可用');
      }
      return;
    case 'ship':
      if (map['mode'] == 'local') {
        out.writeln('✓ 本地打包并上架 ${map['pluginId']} ${map['version']}');
        out.writeln(
          '  产物：${map['fileName']}（${map['target']}，${map['size']} 字节，'
          'sha256=${map['sha256']}）',
        );
        final publish = map['publish'];
        if (publish is Map) {
          out.writeln(
            '  市场 ${publish['pluginId']} ${publish['version']}：已上架'
            '（登记：${publish['registered'] == true ? '新建' : '已存在'}）',
          );
        }
        return;
      }
      final release = map['release'];
      final publish = map['publish'];
      out.writeln('✓ 发布完成');
      if (release is Map) {
        out.writeln(
          '  Release ${release['tag']}：${_assetSummary(release['verification'])}',
        );
      }
      if (publish is Map) {
        out.writeln('  市场 ${publish['pluginId']} ${publish['version']}：已上架');
      }
      return;
    case 'init':
      out.writeln('✓ 已创建插件目录 ${map['directory']}');
      out.writeln('  模板：${map['template']}');
      final manifest = map['manifest'];
      if (manifest is Map) {
        out.writeln(
          '  ${manifest['id']} ${manifest['name']} ${manifest['version']}',
        );
      }
      return;
    case 'clone':
      out.writeln('✓ 已克隆 ${map['repo']} → ${map['directory']}');
      return;
    case 'push':
      out.writeln(
        '✓ 已推送 ${map['repo']} 分支 ${map['branch']}'
        '${map['initialized'] == true ? '（新初始化）' : ''}'
        '：${map['commit']}',
      );
      return;
    case 'repo':
      out.writeln('✓ 已创建仓库 ${map['repo']}：${map['htmlUrl']}');
      out.writeln('  模板：${map['template']}');
      return;
    case 'smoke':
      out.writeln(
        '✓ 市场包冒烟通过 ${map['pluginId']} ${map['version']}'
        '（${map['target']}，sha256=${map['sha256']}，'
        '${(map['files'] as List?)?.length ?? 0} 个文件）',
      );
      return;
    case 'revoke':
      out.writeln('✓ 已撤销 ${map['pluginId']} ${map['version']}');
      return;
    case 'status':
      final plugins = map['plugins'];
      if (plugins is! List || plugins.isEmpty) {
        out.writeln('没有发布台账记录（先 release 一次）');
        return;
      }
      out.writeln(
        'ID                          TAG       MARKET    LOCAL     NOTE',
      );
      for (final raw in plugins) {
        if (raw is! Map) {
          continue;
        }
        out.writeln(
          '${_pad('${raw['id']}', 27)} ${_pad('${raw['latestTag']}', 9)} '
          '${_pad('${raw['marketVersion']}', 9)} '
          '${_pad(raw['localInstalledVersion'] == '' ? '-' : '${raw['localInstalledVersion']}', 9)} '
          '${raw['error'] != '' ? raw['error'] : (raw['repo'] != '' ? raw['repo'] : '本地直传')}',
        );
      }
      return;
    case 'doctor':
      final checks = map['checks'];
      if (checks is List) {
        for (final raw in checks) {
          if (raw is! Map) {
            continue;
          }
          out.writeln(
            '${raw['ok'] == true ? '[ok]' : '[!!]'} ${raw['name']}：${raw['detail']}',
          );
        }
      }
      out.writeln(map['ok'] == true ? '自检通过' : '自检有失败项');
      return;
    default:
      out.writeln(jsonEncode(data));
  }
}

String _assetSummary(Object? verification) {
  if (verification is! Map) {
    return '未校验';
  }
  final targets = verification['targets'];
  if (targets is List && targets.isNotEmpty) {
    return '${targets.join(', ')}（SHA256 旁路通过）';
  }
  return '见 JSON';
}

String _artifactSummary(Object? artifacts) {
  if (artifacts is! List) {
    return '无';
  }
  return <String>[
    for (final raw in artifacts)
      if (raw is Map) '${raw['platform']}-${raw['arch']}',
  ].join(', ');
}

String _pad(String value, int width) {
  if (value.length >= width) {
    return value;
  }
  return value.padRight(width);
}

const Set<String> _booleanFlags = <String>{
  'json',
  'help',
  'all',
  'no-push',
  'no-wait',
  'allow-dirty',
  'verify-bytes',
  'private',
  'public',
  'github',
  'force',
  'require-tests',
  'update-snapshots',
};
const Set<String> _valueOptions = <String>{
  'data-dir',
  'server',
  'github-api',
  'timeout',
  'poll',
  'dir',
  'version',
  'repo',
  'tag',
  'id',
  'name',
  'description',
  'owner',
  'template',
  'workflow',
  'targets',
  'target',
  'reason',
  'from',
  'branch',
  'message',
  'out',
  'format',
  'group',
  'email',
  'code',
  'plugin-root',
};

class _ParsedArgs {
  _ParsedArgs({
    required this.command,
    required this.subcommand,
    required this.positional,
    required this.options,
    required this.flags,
  });

  final String? command;
  final String? subcommand;
  final List<String> positional;
  final Map<String, String> options;
  final Set<String> flags;
}

_ParsedArgs _parseArgs(List<String> argv) {
  final positional = <String>[];
  final options = <String, String>{};
  final flags = <String>{};
  String? command;
  String? subcommand;
  for (var index = 0; index < argv.length; index++) {
    final argument = argv[index];
    if (argument.startsWith('--')) {
      final body = argument.substring(2);
      final equals = body.indexOf('=');
      if (equals >= 0) {
        options[body.substring(0, equals)] = body.substring(equals + 1);
        continue;
      }
      if (_booleanFlags.contains(body)) {
        flags.add(body);
        continue;
      }
      final hasValue =
          index + 1 < argv.length && !argv[index + 1].startsWith('--');
      if (hasValue) {
        options[body] = argv[++index];
      } else {
        flags.add(body);
      }
      continue;
    }
    if (command == null) {
      command = argument;
    } else if (command == 'repo' && subcommand == null) {
      subcommand = argument;
    } else {
      positional.add(argument);
    }
  }
  return _ParsedArgs(
    command: command,
    subcommand: subcommand,
    positional: positional,
    options: options,
    flags: flags,
  );
}

const String _usage = '''
插件发布 CLI（纯 Dart，调用插件市场；GitHub 仅原生构建插件可选；不 import Flutter）

用法：pluginctl <命令> [选项]

命令：
  validate <目录>                 用 plugin_core 校验 manifest / ui / cleanup
  test <目录>                     校验 + 声明一致性 + 运行 tests/*.test.mjs
  test --all --plugin-root <目录> 批量跑插件仓库内全部插件测试
  pack <目录> --version 1.0.0     本地打平台无关 zip + .sha256（无需网络/令牌）
  docs [分组|动作]                查看 Host API 目录（默认 Markdown）
  sdk [--out <目录>]              生成 manifest/ui JSON Schema、plugin.d.ts 与 Host API 文档
  init <id> --dir <目录>          复制 plugin-template 并改写 manifest
  login --email <邮箱>            owner 账号 + 认证器验证码登录市场（本机记住 refresh）
  logout                          退出登录并吊销本机会话
  ship <目录> --version 1.0.0     本地打包 → 市场登记/上传/上架（默认，日常用这一条）
  ship <目录> --version 1.0.0 --github
                                  GitHub Release 路径：release + publish（原生构建插件）
  publish <id> --version 1.0.0    同步 GitHub tag 到市场；加 --dir <目录> 则本地直传
  release <目录> --version 1.0.0  GitHub 路径（可选）：建/推 tag → 等 Actions → 校验
  repo create <id> --owner <o>    从模板仓库新建插件仓库（默认私有，可选）
  clone <id|owner/repo> --dir <目录>
                                  克隆插件仓库到本地（可选）
  push <目录> [--repo owner/name] 提交并推送本地插件目录（可选）
  smoke <id> [--version 1.0.0]    发布后冒烟：市场解析→下载→校验→解包校验
  status [id] [--all]             台账 / GitHub Release / 市场 / 本机安装态
  revoke <id> --version 1.0.0     撤销市场版本
  doctor                          凭据、网络、数据目录、git 自检

选项：
  --out <目录>            pack 输出目录（默认 <插件目录>/dist）；sdk 输出目录
  --format md|json        docs 输出格式，默认 md
  --group <分组>          docs 只显示某个分组（如 sqlite）
  --github                ship 使用 GitHub Release 路径（默认本地打包直传）
  --repo owner/name       插件仓库（可选；本地直传可留空）
  --dir <目录>            插件目录（publish 本地直传、push 等命令用）
  --plugin-root <目录>    test --all 的插件仓库根目录
  --all                   test 时枚举插件仓库内全部插件
  --require-tests         test 时缺少 tests/*.test.mjs 直接失败
  --update-snapshots      test 时更新 tests/snapshots 下的树快照
  --from <目录>           init 用的本地模板目录（默认找 plugin-template）
  --force                 init 允许覆盖非空目录
  --message <文本>        push 的提交信息
  --branch <分支>         push 初始化/推送用的分支，默认 main
  --tag <id>-v<ver>       市场同步用的 tag（默认 <插件id>-v<version>；本地直传为 local）
  --targets windows-x64,macos-arm64
                           期望的 Release 产物（默认至少一个 zip；--github 路径）
  --target windows-x64    smoke 使用的平台/架构（默认当前平台）
  --template owner/name   repo create 的模板仓库（默认 <owner>/dobuilder-plugin-template）
  --workflow <名称片段>   多个 Actions run 时按名称筛选（--github 路径）
  --no-push               只建 tag，不推送（配合 --no-wait 做预检）
  --no-wait               推送后不等 Actions（Release 需要已存在）
  --allow-dirty           允许工作区有未提交改动（不建议）
  --verify-bytes          下载 zip 复核 SHA256（默认只校验 .sha256 格式）
  --timeout <秒>          等 Actions 的超时，默认 1800
  --poll <秒>             轮询间隔，默认 10
  --json                  机器可读：{"ok":true,"data":…} / {"ok":false,"code":…}
  --data-dir <目录>       覆盖数据目录（台账 plugin_repos.json 所在处）
  --server <url>          市场 Worker 地址（默认读 config.json / chat.laizutuan.com）
  --email <邮箱>          login 的 owner 账号（不给则交互输入）
  --code <6位验证码>      login 的认证器验证码（一次性；不给则交互输入）

凭据（不接受命令行参数）：
  GitHub（仅 release / publish 的 GitHub 路径 / ship --github 需要）：
          DOBUILDER_GITHUB_TOKEN → GH_TOKEN → ~/.config/dobuilder/github_token
          → git credential fill（系统 Git 凭据，GIT_TERMINAL_PROMPT=0）
  市场（pack 不需要；ship / publish / revoke 需要）：
          默认用 pluginctl login 保存的本机 owner 会话（~/.config/dobuilder/market_session.json）；
          应急才用 DOBUILDER_MARKET_ADMIN_TOKEN → ~/.config/dobuilder/market_token，
          且服务端必须显式设置 MARKET_ALLOW_ADMIN_TOKEN=1

退出码：0 成功、2 参数、3 凭据、4 网络、5 构建/git、6 Release 不合格、
        7 市场冲突、8 插件包不合格、9 找不到、1 其它。
''';
