import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:lgroup_app_kit/core/internal_reminder_api.dart';
import 'package:lgroup_app_kit/data/build_history_store.dart';
import 'package:lgroup_app_kit/data/project_repository.dart';
import 'package:lgroup_app_kit/models/build_record.dart';
import 'package:lgroup_app_kit/models/project_capability.dart';
import 'package:lgroup_app_kit/models/project_record.dart';
import 'package:lgroup_app_kit/models/quick_tool.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:lgroup_app_kit/services/git_status_service.dart';
import 'package:lgroup_app_kit/services/project_capability_service.dart';
import 'package:lgroup_app_kit/services/quick_tools_service.dart';
import 'package:lgroup_app_kit/services/script_runner.dart';
import 'package:lgroup_app_kit/services/shell_service.dart';
import 'package:lgroup_app_kit/services/source_fingerprint_service.dart';
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show ReminderSeverity;

/// 只记录打开了什么，不真的调系统外壳。
class _RecordingShell extends ShellService {
  _RecordingShell();

  final List<String> opened = <String>[];

  @override
  Future<void> openPath(String path) async {
    opened.add(path);
  }
}

/// 固定返回一段 Git 输出的假 runner，避免测试依赖真实仓库。
class _FakeGitRunner implements GitProcessRunner {
  const _FakeGitRunner();

  @override
  Future<GitProcessResult> run(
    List<String> arguments, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 10),
    Map<String, String>? environment,
    void Function(String chunk)? onOutput,
  }) async {
    final command = arguments.isEmpty ? '' : arguments.first;
    return switch (command) {
      'rev-parse' => const GitProcessResult(
        exitCode: 0,
        stdout: 'abcdef1234567890\n',
        stderr: '',
      ),
      'status' => GitProcessResult(exitCode: 0, stdout: '', stderr: ''),
      'diff' => const GitProcessResult(exitCode: 0, stdout: '', stderr: ''),
      'ls-files' => const GitProcessResult(exitCode: 0, stdout: '', stderr: ''),
      _ => const GitProcessResult(exitCode: 1, stdout: '', stderr: ''),
    };
  }
}

/// 记录内部提醒投递，不落盘。
class _RecordingReminders implements InternalReminderApi {
  final List<InternalReminderNotice> notices = <InternalReminderNotice>[];

  @override
  Future<bool> postNotice(InternalReminderNotice notice) async {
    notices.add(notice);
    return true;
  }

  @override
  Future<void> syncNotices({
    required String source,
    required Map<String, InternalReminderNotice> active,
  }) async {}
}

/// 立即以指定退出码结束的脚本执行，避免测试真的起进程。
class _CompletingQuickTools extends QuickToolsService {
  _CompletingQuickTools(this.exitCode);

  final int exitCode;

  @override
  Future<ScriptRun> runScript(
    QuickTool tool, {
    TaskRecordSource source = TaskRecordSource.quickTool,
    String? projectRoot,
    TaskAudit? audit,
    void Function(ScriptRun run)? onFinished,
  }) async {
    final run = ScriptRun(
      id: 'run-${DateTime.now().microsecondsSinceEpoch}',
      toolId: tool.id,
      label: tool.label,
      scriptPath: tool.scriptPath,
      startedAt: DateTime.now(),
    );
    run.markRunning();
    run.markExited(exitCode);
    onFinished?.call(run);
    return run;
  }
}

/// 立即以取消状态结束的脚本执行。
class _CancelledQuickTools extends QuickToolsService {
  @override
  Future<ScriptRun> runScript(
    QuickTool tool, {
    TaskRecordSource source = TaskRecordSource.quickTool,
    String? projectRoot,
    TaskAudit? audit,
    void Function(ScriptRun run)? onFinished,
  }) async {
    final run = ScriptRun(
      id: 'run-cancelled',
      toolId: tool.id,
      label: tool.label,
      scriptPath: tool.scriptPath,
      startedAt: DateTime.now(),
    );
    run.markRunning();
    run.markCancelled();
    onFinished?.call(run);
    return run;
  }
}

const ProjectCapability _pack = ProjectCapability(
  id: 'pack',
  kind: CapabilityKind.build,
  script: CapabilityScript(path: '.dobuilder/pack.dart'),
  artifacts: ['dist/*.zip'],
);

const ProjectCapability _run = ProjectCapability(
  id: 'run',
  kind: CapabilityKind.run,
  buildId: 'pack',
);

const ProjectCapabilities _capabilities = ProjectCapabilities([_pack, _run]);

void main() {
  late Directory projectDirectory;
  late Directory dataDirectory;
  late ProjectCapabilityService service;
  late ProjectRecord project;

  setUp(() async {
    projectDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_cap_project_',
    );
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_cap_data_',
    );
    service = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: QuickToolsService(),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
    );
    project = ProjectRecord(
      path: projectDirectory.path,
      name: 'demo',
      lastOpenedAt: DateTime(2026, 1, 1),
    );
  });

  tearDown(() async {
    if (await projectDirectory.exists()) {
      await projectDirectory.delete(recursive: true);
    }
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  Future<void> writeArtifact(String relative, String content) async {
    final file = File(p.join(projectDirectory.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<ProjectRecord> withState(
    String capabilityId,
    String fingerprint,
  ) async {
    return project.withCapabilityState(
      capabilityId,
      CapabilityState(
        fingerprint: fingerprint,
        completedAt: 1,
        version: SourceFingerprintService.fingerprintVersion,
        buildSignature: _pack.buildSignature,
      ),
    );
  }

  test('指纹一致且产物存在时构建可复用缓存', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', fingerprint.value);

    expect(await service.isUpToDate(record, _pack, fingerprint), isTrue);
  }, skip: !Platform.isWindows);

  test('产物被删除后缓存失效', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', fingerprint.value);
    await File(p.join(projectDirectory.path, 'dist', 'app.zip')).delete();

    expect(await service.isUpToDate(record, _pack, fingerprint), isFalse);
  });

  test('指纹变化后缓存失效', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', 'stale-fingerprint');

    expect(await service.isUpToDate(record, _pack, fingerprint), isFalse);
  });

  test('构建配置变化后缓存失效', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', fingerprint.value);
    const changed = ProjectCapability(
      id: 'pack',
      kind: CapabilityKind.build,
      script: CapabilityScript(
        path: '.dobuilder/pack.dart',
        arguments: ['release'],
      ),
      artifacts: ['dist/*.zip'],
    );

    expect(await service.isUpToDate(record, changed, fingerprint), isFalse);
  });

  test('指纹算法版本升级后旧基线作废', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = project.withCapabilityState(
      'build.pack',
      CapabilityState(
        fingerprint: fingerprint.value,
        completedAt: 1,
        version: SourceFingerprintService.fingerprintVersion - 1,
        buildSignature: _pack.buildSignature,
      ),
    );

    expect(await service.isUpToDate(record, _pack, fingerprint), isFalse);
  });

  test('cache: false 仍能识别产物新鲜，只是不跳过构建', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', fingerprint.value);
    const noCache = ProjectCapability(
      id: 'pack',
      kind: CapabilityKind.build,
      script: CapabilityScript(path: '.dobuilder/pack.dart'),
      artifacts: ['dist/*.zip'],
      cache: false,
    );

    // 新鲜度与缓存开关解耦：产物仍被判为「与当前源码一致」，
    // 「要不要跳过构建」才是 cache 决定的。
    expect(await service.isUpToDate(record, noCache, fingerprint), isTrue);
  });

  test('readiness 同时给出可复用构建与可用运行目标', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = await withState('pack', fingerprint.value);

    final readiness = await service.readiness(record, _capabilities);
    expect(readiness.upToDateBuilds, {'pack'});
    expect(readiness.availableTargets, {'run'});
  }, skip: !Platform.isWindows);

  test('没有产物时 readiness 不标记运行目标可用', () async {
    final record = await withState('pack', 'anything');
    final readiness = await service.readiness(record, _capabilities);
    expect(readiness.upToDateBuilds, isEmpty);
    expect(readiness.availableTargets, isEmpty);
  });

  test('产物通配符解析为指纹排除前缀', () {
    final prefixes = service.artifactPrefixes(project.path, _capabilities);
    expect(prefixes, hasLength(1));
    expect(prefixes.single, p.join(projectDirectory.path, 'dist'));
  });

  test('运行优先使用构建历史里记录的确切产物', () async {
    await writeArtifact('dist/old/app.exe', 'old');
    await writeArtifact('dist/new/app.exe', 'new');
    final recorded = p.join(projectDirectory.path, 'dist', 'old', 'app.exe');
    final store = BuildHistoryStore(dataDirectory);
    await store.append(
      BuildRecord(
        projectPath: projectDirectory.path,
        capabilityId: 'build.pack',
        finishedAt: 1,
        fingerprint: 'fp',
        artifacts: [BuildArtifact(path: recorded)],
      ),
    );
    final withHistory = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: QuickToolsService(),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
      history: store,
    );

    // 通配符下 `dist/new/app.exe` 更新，但记录里是 old，运行应认记录。
    final path = await withHistory.resolveArtifact(
      project,
      _capabilities,
      _run,
    );
    expect(path, recorded);
  });

  test('stale: build 在已就绪时直接打开，不重复构建', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    final record = project.withCapabilityState(
      'build.pack',
      CapabilityState(
        fingerprint: fingerprint.value,
        completedAt: 1,
        version: SourceFingerprintService.fingerprintVersion,
        buildSignature: _pack.buildSignature,
      ),
    );
    const capabilities = ProjectCapabilities([
      _pack,
      ProjectCapability(
        id: 'run_fresh',
        kind: CapabilityKind.run,
        label: '构建后运行',
        buildId: 'pack',
        stale: RunStalePolicy.build,
      ),
    ]);
    final shell = _RecordingShell();
    final withShell = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: QuickToolsService(),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
      shell: shell,
    );

    final result = await withShell.execute(
      record,
      capabilities,
      capabilities.byId('run_fresh')!,
    );

    expect(result, isNull);
    expect(shell.opened, hasLength(1));
    expect(shell.opened.single, contains('dist'));
  });

  test('run 能力没有自己的产物时回退到依赖的构建能力', () {
    expect(service.effectiveArtifacts(_capabilities, _run), _pack.artifacts);
    const own = ProjectCapability(
      id: 'run2',
      kind: CapabilityKind.run,
      artifacts: ['dist/other.exe'],
    );
    expect(service.effectiveArtifacts(_capabilities, own), ['dist/other.exe']);
  });

  test('长驻运行入口不需要产物即视为可启动', () async {
    const dev = ProjectCapability(
      id: 'dev_web',
      kind: CapabilityKind.run,
      mode: RunMode.server,
      runnerId: 'flutter-web',
    );
    const capabilities = ProjectCapabilities([_pack, dev]);
    final readiness = await service.readiness(project, capabilities);
    expect(readiness.availableTargets.contains('dev_web'), isTrue);
    expect(await service.resolveArtifact(project, capabilities, dev), isNull);
  });

  test('toolId 在同一工程的不同能力下唯一', () {
    final first = ProjectCapabilityService.toolIdFor(project.path, 'pack');
    final second = ProjectCapabilityService.toolIdFor(project.path, 'run');
    expect(first, isNot(second));
    expect(first, contains('pack'));
  });

  test('构建结束按成功与失败向内部提醒 API 投递通知', () async {
    final reminders = _RecordingReminders();
    final okService = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: _CompletingQuickTools(0),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
      reminders: reminders,
    );
    await okService.build(project, _capabilities, _pack, force: true);
    await Future<void>.delayed(Duration.zero);

    final done = reminders.notices.single;
    expect(done.title, contains('构建完成'));
    expect(done.source, 'projects');
    expect(done.severity, ReminderSeverity.info);

    final failReminders = _RecordingReminders();
    final failService = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: _CompletingQuickTools(1),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
      reminders: failReminders,
    );
    await failService.build(project, _capabilities, _pack, force: true);
    await Future<void>.delayed(Duration.zero);

    final failed = failReminders.notices.single;
    expect(failed.title, contains('构建失败'));
    expect(failed.source, 'projects');
    expect(failed.severity, ReminderSeverity.error);
    expect(failed.body, contains('退出码 1'));
  });

  test('取消的构建不投递提醒', () async {
    final reminders = _RecordingReminders();
    final service = ProjectCapabilityService(
      repository: ProjectRepository(dataDirectory),
      quickTools: _CancelledQuickTools(),
      fingerprints: SourceFingerprintService(runner: _FakeGitRunner()),
      reminders: reminders,
    );
    await service.build(project, _capabilities, _pack, force: true);
    await Future<void>.delayed(Duration.zero);
    expect(reminders.notices, isEmpty);
  });

  test('构建成功写回的规范 key 能被再次命中', () async {
    await writeArtifact('dist/app.zip', 'zip');
    final fingerprint = await service.readFingerprint(project);
    // C1：状态按 `build.<env>` 规范存储（_pack id=pack → build.pack）。
    final record = await withState('build.pack', fingerprint.value);
    expect(await service.isUpToDate(record, _pack, fingerprint), isTrue);
  }, skip: !Platform.isWindows);
}
