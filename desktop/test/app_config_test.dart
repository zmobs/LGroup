import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/core/vault_key_guard.dart';
import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/data/app_paths.dart';
import 'package:dobuilder_app_kit/models/llm_agent.dart';
import 'package:dobuilder_app_kit/models/llm_config.dart';
import 'package:dobuilder_app_kit/models/llm_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDirectory;

  setUp(() async {
    VaultKeyGuard.unlock('test-master-password');
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_config_');
  });

  tearDown(() async {
    VaultKeyGuard.clear();
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('writes and reads a custom data directory', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final dataDirectory = Directory(p.join(tempDirectory.path, 'custom_data'));

    expect(await config.readDataDirectory(), isNull);
    await config.writeDataDirectory(dataDirectory.path);

    expect(
      await config.readDataDirectory(),
      p.normalize(p.absolute(dataDirectory.path)),
    );
  });

  test('stores trace data directories per app', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final first = p.join(tempDirectory.path, 'trace_data');
    final second = p.join(tempDirectory.path, 'trace_cache');

    expect(await config.readTraceDataDirectories('opencode'), isEmpty);
    await config.writeTraceDataDirectories('opencode', [first, second, first]);

    expect(await config.readTraceDataDirectories('opencode'), [
      p.normalize(p.absolute(first)),
      p.normalize(p.absolute(second)),
    ]);
    expect(await config.readTraceDataDirectories('other'), isEmpty);

    await config.writeTraceDataDirectories('other', [second]);
    expect(await config.readTraceDataDirectories('opencode'), hasLength(2));
    expect(await config.readTraceDataDirectories('other'), [
      p.normalize(p.absolute(second)),
    ]);
  });

  test('stores trace reinstall commands per app', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );

    expect(await config.readTraceReinstallCommand('opencode'), isNull);
    await config.writeTraceReinstallCommand(
      'opencode',
      '  npm i -g opencode-ai@latest  ',
    );

    expect(
      await config.readTraceReinstallCommand('opencode'),
      'npm i -g opencode-ai@latest',
    );
    expect(await config.readTraceReinstallCommand('other'), isNull);

    await config.writeTraceReinstallCommand('other', 'winget install OpenCode');
    expect(
      await config.readTraceReinstallCommand('opencode'),
      'npm i -g opencode-ai@latest',
    );
    expect(
      await config.readTraceReinstallCommand('other'),
      'winget install OpenCode',
    );

    await config.writeTraceReinstallCommand('opencode', '   ');
    expect(await config.readTraceReinstallCommand('opencode'), isNull);
    expect(
      await config.readTraceReinstallCommand('other'),
      'winget install OpenCode',
    );
  });

  test('stores the theme mode without dropping other settings', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final dataDirectory = Directory(p.join(tempDirectory.path, 'custom_data'));
    await config.writeDataDirectory(dataDirectory.path);

    expect(await config.readThemeMode(), isNull);
    await config.writeThemeMode('dark');
    expect(await config.readThemeMode(), 'dark');
    expect(
      await config.readDataDirectory(),
      p.normalize(p.absolute(dataDirectory.path)),
    );
  });

  test(
    'stores each llm agent config without dropping other settings',
    () async {
      final config = AppConfig(
        rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
      );
      final dataDirectory = Directory(
        p.join(tempDirectory.path, 'custom_data'),
      );
      await config.writeDataDirectory(dataDirectory.path);

      await config.writeLlmAgentConfig(
        LlmAgentId.chat,
        const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'secret',
          model: 'example-model',
        ),
      );

      final chat = await config.readLlmAgentConfig(LlmAgentId.chat);
      expect(chat?.baseUrl, 'https://api.example.com/v1');
      expect(chat?.apiKey, 'secret');
      expect(chat?.model, 'example-model');
      final raw = await config.configFile.readAsString();
      expect(raw, isNot(contains('"apiKey":"secret"')));
      expect(raw, contains('vault:v1:'));
      expect(raw, contains('"keySalt"'));
      expect(
        await config.readDataDirectory(),
        p.normalize(p.absolute(dataDirectory.path)),
      );

      final nextDataDirectory = Directory(p.join(tempDirectory.path, 'next'));
      await config.writeDataDirectory(nextDataDirectory.path);
      expect(
        (await config.readLlmAgentConfig(LlmAgentId.chat))?.model,
        'example-model',
      );
    },
  );

  test('marks the llm key as locked when the vault is locked', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeLlmAgentConfig(
      LlmAgentId.review,
      const LlmConfig(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'secret',
        model: 'example-model',
      ),
    );

    VaultKeyGuard.clear();
    final locked = await config.readLlmAgentConfig(LlmAgentId.review);
    expect(locked?.apiKey, isEmpty);
    expect(locked?.keyLocked, isTrue);
    expect(locked?.isConfigured, isFalse);

    VaultKeyGuard.unlock('test-master-password');
    final unlocked = await config.readLlmAgentConfig(LlmAgentId.review);
    expect(unlocked?.apiKey, 'secret');
    expect(unlocked?.keyLocked, isFalse);
    expect(unlocked?.isConfigured, isTrue);
  });

  test(
    'refuses to store a plaintext llm key while the vault is locked',
    () async {
      final config = AppConfig(
        rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
      );
      VaultKeyGuard.clear();

      await expectLater(
        config.writeLlmAgentConfig(
          LlmAgentId.chat,
          const LlmConfig(
            baseUrl: 'https://api.example.com/v1',
            apiKey: 'secret',
            model: 'example-model',
          ),
        ),
        throwsA(isA<AppConfigException>()),
      );
    },
  );

  test('protects plugin api keys and keeps other settings', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeLlmAgentConfig(
      LlmAgentId.chat,
      const LlmConfig(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'llm-secret',
        model: 'example-model',
      ),
    );

    await config.writePluginConfig('opencode_quota', {
      'apiKey': 'plugin-secret',
    });

    final plugin = await config.readPluginConfig('opencode_quota');
    expect(plugin['apiKey'], 'plugin-secret');
    expect(
      (await config.readLlmAgentConfig(LlmAgentId.chat))?.apiKey,
      'llm-secret',
    );
    if (Platform.isWindows) {
      final raw = await config.configFile.readAsString();
      expect(raw, isNot(contains('plugin-secret')));
      expect(raw, contains('dpapi:v1:'));
    }

    await config.writePluginConfig('opencode_quota', const {});
    expect(await config.readPluginConfig('opencode_quota'), isEmpty);
    expect(
      (await config.readLlmAgentConfig(LlmAgentId.chat))?.model,
      'example-model',
    );
  });

  test('keeps chat and review configs independent', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeLlmAgentConfig(
      LlmAgentId.chat,
      const LlmConfig(baseUrl: 'https://chat.example/v1', model: 'chat-model'),
    );
    await config.writeLlmAgentConfig(
      LlmAgentId.review,
      const LlmConfig(
        baseUrl: 'https://review.example/v1',
        model: 'review-model',
      ),
    );

    final configs = await config.readLlmAgentConfigs();
    expect(configs[LlmAgentId.chat]?.model, 'chat-model');
    expect(configs[LlmAgentId.review]?.model, 'review-model');

    await config.writeLlmAgentConfig(
      LlmAgentId.chat,
      const LlmConfig(
        baseUrl: 'https://chat2.example/v1',
        model: 'chat-model-2',
      ),
    );
    final after = await config.readLlmAgentConfigs();
    expect(after[LlmAgentId.chat]?.model, 'chat-model-2');
    expect(after[LlmAgentId.review]?.model, 'review-model');
  });

  test('migrates the legacy flat llm config to both agents', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.rootDirectory.create(recursive: true);
    await config.configFile.writeAsString(
      jsonEncode(<String, dynamic>{
        'llm': <String, dynamic>{
          'baseUrl': 'https://legacy.example/v1',
          'apiKey': 'legacy-secret',
          'model': 'legacy-model',
        },
      }),
    );

    expect(await config.ensureLlmAgentsMigrated(), isTrue);
    final configs = await config.readLlmAgentConfigs();
    expect(configs[LlmAgentId.chat]?.model, 'legacy-model');
    expect(configs[LlmAgentId.review]?.apiKey, 'legacy-secret');

    final raw = jsonDecode(await config.configFile.readAsString()) as Map;
    final llm = raw['llm'] as Map;
    final agents = Map<String, dynamic>.from(llm['agents'] as Map);
    final chat = Map<String, dynamic>.from(agents['chat'] as Map);
    final review = Map<String, dynamic>.from(agents['review'] as Map);
    expect(chat['model'], 'legacy-model');
    expect(review['model'], 'legacy-model');
    expect(raw.toString(), isNot(contains('legacy-secret')));
    expect(llm['agentsMigratedAt'], isNotNull);

    // 幂等：第二次不再写盘。
    expect(await config.ensureLlmAgentsMigrated(), isFalse);
  });

  test('stores quick tools without dropping other settings', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeThemeMode('dark');

    expect(await config.readQuickTools(), isNull);
    await config.writeQuickTools([
      {
        'id': 'pack_debug_all',
        'iconKey': 'bug',
        'label': '打包调试',
        'kind': 'script',
        'scriptPath': r'D:\scripts\pack-debug.bat',
        'arguments': ['--out=dist'],
        'runInBackground': true,
      },
    ]);

    final tools = await config.readQuickTools();
    expect(tools, hasLength(1));
    expect(tools!.single['label'], '打包调试');
    expect(tools.single['scriptPath'], r'D:\scripts\pack-debug.bat');
    expect(await config.readThemeMode(), 'dark');

    await config.writeQuickTools(const []);
    expect(await config.readQuickTools(), isEmpty);
  });

  test('serializes concurrent writes without dropping settings', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final dataDirectory = Directory(p.join(tempDirectory.path, 'custom_data'));

    await Future.wait([
      config.writeThemeMode('dark'),
      config.writeDataDirectory(dataDirectory.path),
      config.writeConsoleHistory(['first']),
      config.writeQuickTools([
        {'id': 'tool', 'label': '工具'},
      ]),
    ]);

    expect(await config.readThemeMode(), 'dark');
    expect(
      await config.readDataDirectory(),
      p.normalize(p.absolute(dataDirectory.path)),
    );
    expect(await config.readConsoleHistory(), ['first']);
    expect(await config.readQuickTools(), hasLength(1));
  });

  test('keeps a corrupt config intact and refuses to overwrite it', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.rootDirectory.create(recursive: true);
    const corrupted = '{"themeMode": "dark"';
    await config.configFile.writeAsString(corrupted);

    expect(await config.readThemeMode(), isNull);
    expect(config.lastReadFailed, isTrue);
    expect(config.lastReadError, isA<AppConfigException>());

    await expectLater(
      config.writeThemeMode('light'),
      throwsA(isA<AppConfigException>()),
    );
    expect(await config.configFile.readAsString(), corrupted);
  });

  test('resolves the configured data directory', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    final dataDirectory = Directory(p.join(tempDirectory.path, 'custom_data'));
    await config.writeDataDirectory(dataDirectory.path);

    final paths = await AppPaths.resolve(config: config);
    expect(p.equals(paths.dataDirectory.path, dataDirectory.path), isTrue);
  });

  test('copies existing data into a new directory', () async {
    final source = Directory(p.join(tempDirectory.path, 'source'));
    final target = Directory(p.join(tempDirectory.path, 'target'));
    await source.create(recursive: true);
    await File(p.join(source.path, 'do_builder.db')).writeAsBytes([1, 2, 3]);
    final diary = File(p.join(source.path, 'diary', '2026-10-28.md'));
    await diary.parent.create(recursive: true);
    await diary.writeAsString('entry');

    expect(await AppPaths.directoryHasData(source), isTrue);
    await AppPaths.copyDirectory(source, target);

    expect(await File(p.join(target.path, 'do_builder.db')).readAsBytes(), [
      1,
      2,
      3,
    ]);
    expect(
      await File(p.join(target.path, 'diary', '2026-10-28.md')).readAsString(),
      'entry',
    );
  });

  test('exposes llm agent config changes through the listenable', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    expect(config.llmAgentConfigs.value, isEmpty);

    var notifications = 0;
    config.llmAgentConfigs.addListener(() => notifications++);

    // 保存即更新可观测副本并通知，顶部状态灯无需重读磁盘即可刷新。
    await config.writeLlmAgentConfig(
      LlmAgentId.chat,
      const LlmConfig(baseUrl: 'https://api.example.com/v1', model: 'm'),
    );
    expect(notifications, 1);
    expect(config.llmAgentConfigs.value[LlmAgentId.chat]?.isConfigured, isTrue);
    expect(config.llmAgentConfigs.value[LlmAgentId.review], isNull);

    // 读磁盘也会把值同步进可观测副本。
    await config.readLlmAgentConfigs();
    expect(config.llmAgentConfigs.value[LlmAgentId.chat]?.model, 'm');
  });

  test('stores 源 as reusable sources and binds slots to them', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );

    await config.writeLlmSource(
      const LlmSource(
        id: 'src-a',
        name: '主力源',
        providerId: 'deepseek',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'secret-key',
        model: 'm-1',
      ),
    );

    // 源落盘为 `llm.sources.<id>`，Key 走保险箱密文。
    final raw = await config.configFile.readAsString();
    expect(raw, contains('"sources"'));
    expect(raw, isNot(contains('secret-key')));
    expect(raw, contains('vault:v1:'));

    final sources = await config.readLlmSources();
    expect(sources['src-a']?.model, 'm-1');
    expect(sources['src-a']?.apiKey, 'secret-key');
    expect(sources['src-a']?.isConfigured, isTrue);

    // 绑定前槽位仍是未配置；绑定后按源解析（消费方读到的就是源的配置）。
    expect((await config.readLlmAgentConfig(LlmAgentId.chat))?.model, isNull);
    await config.bindLlmSlot(LlmAgentId.chat, 'src-a');
    final chat = await config.readLlmAgentConfig(LlmAgentId.chat);
    expect(chat?.model, 'm-1');
    expect(chat?.baseUrl, 'https://api.example.com/v1');
    expect(config.llmSlotBindings.value[LlmAgentId.chat], 'src-a');
    // 另一个槽位不受影响。
    expect((await config.readLlmAgentConfig(LlmAgentId.review))?.model, isNull);

    // 同一份源可以被两个槽位共用。
    await config.bindLlmSlot(LlmAgentId.review, 'src-a');
    expect((await config.readLlmAgentConfig(LlmAgentId.review))?.model, 'm-1');

    // 删除源会先解除所有指向它的绑定。
    final detached = await config.deleteLlmSource('src-a');
    expect(detached.toSet(), {LlmAgentId.chat, LlmAgentId.review});
    expect(await config.readLlmSources(), isEmpty);
    expect(config.llmSlotBindings.value, isEmpty);
    expect((await config.readLlmAgentConfig(LlmAgentId.chat))?.model, isNull);
  });

  test('marks a source key as locked while the vault is locked', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    await config.writeLlmSource(
      const LlmSource(
        id: 'src-a',
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'secret-key',
        model: 'm-1',
      ),
    );

    VaultKeyGuard.clear();
    await config.readLlmSources();
    final locked = config.llmSources.value['src-a'];
    expect(locked?.keyLocked, isTrue);
    expect(locked?.apiKey, isEmpty);
    expect(locked?.isConfigured, isFalse);
    // 未解锁时槽位也不能把密文当成可用配置。
    await config.bindLlmSlot(LlmAgentId.chat, 'src-a');
    expect(
      (await config.readLlmAgentConfig(LlmAgentId.chat))?.keyLocked,
      isTrue,
    );
  });
}
