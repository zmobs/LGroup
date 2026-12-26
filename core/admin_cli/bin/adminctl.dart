import 'dart:convert';
import 'dart:io';

import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

/// 管理台本机 CLI（adminctl）。
///
/// 不保存任何凭据：端口从 `<数据目录>/plugin_publish/broker.json` 读，一次性口令
/// 从 `<数据目录>/plugin_publish/keypass.txt` 读（管理台「CLI」分区里生成）。
/// 请求只发往 `127.0.0.1`，由管理台进程用 owner 登录态代转；退出登录后端点文件
/// 与口令都会被删掉，CLI 会提示先登录。
///
/// 只读命令直接返回结果；写命令（密钥、应用定义、工作日包、COS 配置、账号
/// 认证器、构建记录、私钥备份）会在管理台窗口弹出确认框，点「确认执行」才真正
/// 提交，60 秒不确认自动拒绝。管理台没有登记的路径一律不转发。
/// `satellite check/build` 例外：它直连 GitHub Actions，使用本机 GitHub 凭据链。
Future<void> main(List<String> args) async {
  final _Options options;
  try {
    options = _Options.parse(args);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    _printUsage();
    exitCode = 64;
    return;
  }
  if (options.help || options.command.isEmpty) {
    _printUsage();
    return;
  }
  if (!_knownCommands.contains(options.command)) {
    stderr.writeln('未知命令：${options.command}');
    _printUsage();
    exitCode = 64;
    return;
  }

  final dataDirectory = _resolveDataDirectory(options.dataDirectory);
  final broker = await _BrokerEndpoint.load(dataDirectory);
  if (broker == null) {
    stderr.writeln(
      '找不到本机管理代理。请先打开 LGroup 管理台、登录 owner 账号，'
      '并在「CLI」分区里生成 CLI 口令。\n'
      '（端点文件：${dataDirectory.path}/plugin_publish/broker.json）',
    );
    exitCode = 2;
    return;
  }

  try {
    await _dispatch(broker, options);
  } on _BrokerError catch (error) {
    stderr.writeln(error.message);
    exitCode = error.code == 401 ? 3 : (error.code == 403 ? 4 : 1);
  } on _CommandException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 64;
  } on Object catch (error) {
    stderr.writeln('命令执行失败：$error');
    exitCode = 1;
  }
}

Future<void> _dispatch(_BrokerEndpoint broker, _Options options) async {
  final sub = options.positional.isEmpty ? '' : options.positional.first;
  switch (options.command) {
    case 'status':
      final response = await broker.get('/v1/health');
      _printKeyValues(_decodeObject(response.body));
      return;
    case 'keys':
      if (sub == 'generate') {
        await _keysGenerate(broker, options);
        return;
      }
      if (sub == 'backup') {
        await _keysBackup(broker, options);
        return;
      }
      if (sub.isNotEmpty && sub != 'list') {
        throw FormatException('keys 的子命令只有 list（默认）、generate 与 backup');
      }
      final response = await broker.get('/v1/proxy/api/admin/signing-keys');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printKeys(_decodeObject(response.body));
      return;
    case 'apps':
      switch (sub) {
        case 'publish':
          await _appsPublish(broker, options);
          return;
        case 'delete':
          await _appsDelete(broker, options);
          return;
        case 'revoke':
          await _appsRevoke(broker, options);
          return;
        case '':
        case 'list':
          final response = await broker.get('/v1/proxy/api/apps/catalog');
          if (options.json) {
            _printJson(response.body);
            return;
          }
          _printApps(_decodeObject(response.body));
          return;
        default:
          throw FormatException(
            'apps 的子命令只有 list（默认）、publish、delete、revoke',
          );
      }
    case 'plugins':
      final response = await broker.get('/v1/proxy/api/market/plugins');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printPlugins(_decodeObject(response.body));
      return;
    case 'storage':
      switch (sub) {
        case 'set':
          await _storageSet(broker, options);
          return;
        case 'test':
          await _storageTest(broker, options);
          return;
        case '':
        case 'list':
        case 'show':
          final response = await broker.get('/v1/proxy/api/artifacts/storage');
          if (options.json) {
            _printJson(response.body);
            return;
          }
          _printStorage(_decodeObject(response.body));
          return;
        default:
          throw FormatException(
            'storage 的子命令只有 list（默认）、set 与 test',
          );
      }
    case 'account':
      if (sub == 'reset') {
        await _accountReset(broker, options);
        return;
      }
      throw FormatException('account 的子命令只有 reset');
    case 'satellite':
      switch (sub) {
        case 'backfill':
          await _satelliteBackfill(broker, options);
          return;
        case 'check':
          await _satelliteCheck(broker, options);
          return;
        case 'build':
          await _satelliteBuild(broker, options);
          return;
        case '':
        case 'list':
          await _satelliteList(broker, options);
          return;
        default:
          throw FormatException(
            'satellite 的子命令只有 list（默认）、backfill、check 与 build',
          );
      }
    case 'calendar':
      if (sub == 'publish') {
        await _calendarPublish(broker, options);
        return;
      }
      if (sub == 'pubkey') {
        final response = await broker.get(
          '/v1/proxy/api/calendar/pubkey',
          allowNotFound: true,
        );
        if (response.statusCode == 404) {
          stdout.writeln('服务端还没有法定工作日签名公钥。');
          return;
        }
        if (options.json) {
          _printJson(response.body);
          return;
        }
        final body = _decodeObject(response.body);
        final key = _text(body['publicKey']);
        stdout.writeln(key.isEmpty ? '服务端还没有法定工作日签名公钥。' : key);
        return;
      }
      if (sub.isNotEmpty && sub != 'show') {
        throw FormatException(
          'calendar 的子命令只有 show（默认）、pubkey 与 publish',
        );
      }
      final response = await broker.get('/v1/proxy/api/calendar/cn-workdays');
      if (options.json) {
        _printJson(response.body);
        return;
      }
      _printCalendar(_decodeObject(response.body));
      return;
    case 'resign':
      await _resign(broker, options);
      return;
    default:
      _printUsage();
      exitCode = 64;
  }
}

Future<void> _keysGenerate(_BrokerEndpoint broker, _Options options) async {
  final purpose = _purposeAt(options, 1, 'apps|plugin|calendar');
  _noteConfirm('生成 / 轮换「${_purposeLabel(purpose)}」签名密钥');
  final response = await broker.post(
    '/v1/proxy/api/admin/signing-keys/$purpose',
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _resign(_BrokerEndpoint broker, _Options options) async {
  final purpose = _purposeAt(options, 0, 'apps|plugin|calendar');
  if (!options.yes) {
    stderr.writeln(
      '这会用当前私钥重签全部「$purpose」存量数据。确认后加 --yes 再执行：\n'
      '  adminctl resign $purpose --yes',
    );
    exitCode = 4;
    return;
  }
  _noteConfirm('用当前密钥重签「${_purposeLabel(purpose)}」存量数据');
  final response = await broker.post(
    '/v1/proxy/api/admin/signing-keys/$purpose/resign',
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsPublish(_BrokerEndpoint broker, _Options options) async {
  final body = _readJsonFile(options, '应用定义');
  if (body is! Map) {
    throw FormatException('应用定义顶层必须是 JSON 对象');
  }
  final icon = body['icon'];
  final iconUrl = icon is String ? icon.trim() : '';
  if (iconUrl.isEmpty) {
    throw FormatException('应用定义缺少图标 icon（上游官方图标的 https 地址）');
  }
  final parsed = Uri.tryParse(iconUrl);
  if (!iconUrl.startsWith('https://') ||
      parsed == null ||
      parsed.host.isEmpty) {
    throw FormatException('应用定义图标 icon 必须是合法的 https 地址');
  }
  _noteConfirm('发布 / 覆盖一份应用中心定义');
  final response = await broker.post(
    '/v1/proxy/api/apps/admin/definitions',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsDelete(_BrokerEndpoint broker, _Options options) async {
  final id = _positionalAt(options, 1, '用法：adminctl apps delete <应用ID> [版本] --yes');
  final version = options.positional.length > 2 ? options.positional[2] : '';
  if (!options.yes) {
    stderr.writeln(
      '删除${version.isEmpty ? '应用「$id」（含全部版本）' : '版本「$id@$version」'}'
      '不可撤销。确认后加 --yes 再执行。',
    );
    exitCode = 4;
    return;
  }
  _noteConfirm(version.isEmpty ? '删除应用「$id」' : '删除版本「$id@$version」');
  final path = version.isEmpty
      ? '/v1/proxy/api/apps/admin/apps/${Uri.encodeComponent(id)}'
      : '/v1/proxy/api/apps/admin/definitions/'
            '${Uri.encodeComponent(id)}/${Uri.encodeComponent(version)}';
  final response = await broker.delete(path);
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _appsRevoke(_BrokerEndpoint broker, _Options options) async {
  final id = _positionalAt(
    options,
    1,
    '用法：adminctl apps revoke <应用ID> <版本> [--reason 原因]',
  );
  final version = _positionalAt(
    options,
    2,
    '用法：adminctl apps revoke <应用ID> <版本> [--reason 原因]',
  );
  _noteConfirm('撤销版本「$id@$version」');
  // 服务端路由是 /versions/<版本>/revoke，应用 ID 放在请求体里。
  final response = await broker.post(
    '/v1/proxy/api/apps/admin/versions/${Uri.encodeComponent(version)}/revoke',
    body: utf8.encode(
      jsonEncode(<String, Object?>{
        'appId': id,
        'reason': options.reason,
      }),
    ),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printKeyValues(_decodeObject(response.body));
}

Future<void> _calendarPublish(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final body = _readJsonFile(options, '法定工作日数据包');
  _noteConfirm('发布法定工作日数据包');
  final response = await broker.put(
    '/v1/proxy/api/calendar/cn-workdays',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printCalendar(_decodeObject(response.body));
}

Future<void> _keysBackup(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final purpose = _purposeAt(options, 1, 'apps|plugin|calendar');
  final out = options.out?.trim() ?? '';
  if (out.isEmpty) {
    throw FormatException(
      '用法：adminctl keys backup $purpose --out <备份文件>\n'
      '备份文件包含 AUTH_SECRET 加密后的私钥密文，请与服务器密钥分开保存。',
    );
  }
  _noteConfirm('导出「${_purposeLabel(purpose)}」的加密私钥备份');
  final response = await broker.get(
    '/v1/proxy/api/admin/signing-keys/$purpose/backup',
  );
  final body = _decodeObject(response.body);
  final file = File(_expandHome(out));
  await file.parent.create(recursive: true);
  await file.writeAsString(
    const JsonEncoder.withIndent('  ').convert(body),
    flush: true,
  );
  await _restrictFilePermissions(file);
  stdout.writeln('已写入加密私钥备份：${file.path}');
  stderr.writeln(
    '提醒：备份只含 AUTH_SECRET 加密密文；恢复时必须使用同一 AUTH_SECRET。',
  );
}

Future<void> _storageSet(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final body = _readJsonFile(options, 'COS 存储配置');
  _noteConfirm('保存腾讯云 COS 存储配置');
  final response = await broker.put(
    '/v1/proxy/api/artifacts/storage/cos',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printStorage(_decodeObject(response.body));
}

Future<void> _storageTest(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final body = _readJsonFile(options, 'COS 连接测试配置');
  _noteConfirm('用提交的配置写入并删除一个 COS 探针文件');
  final response = await broker.post(
    '/v1/proxy/api/artifacts/storage/cos/test',
    body: utf8.encode(jsonEncode(body)),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printStorageTest(_decodeObject(response.body));
}

Future<void> _accountReset(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final email = options.email?.trim() ?? '';
  if (email.isEmpty) {
    throw const FormatException(
      '用法：adminctl account reset --email <账号邮箱> --yes',
    );
  }
  if (!options.yes) {
    stderr.writeln(
      '重置认证器会让目标账号的旧认证器与全部会话立即失效。\n'
      '确认后加 --yes 再执行：adminctl account reset --email $email --yes',
    );
    exitCode = 4;
    return;
  }
  _noteConfirm('重置账号「$email」的认证器（旧认证器与全部会话立即失效）');
  final response = await broker.post(
    '/v1/proxy/api/auth/admin-reset',
    body: utf8.encode(jsonEncode(<String, Object?>{'email': email})),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  final body = _decodeObject(response.body);
  final totp = body['totp'];
  if (totp is! Map) {
    throw const FormatException('服务端没有下发新的认证器配置');
  }
  final secret = _text(totp['secret']);
  final otpauth = _text(totp['otpauth']);
  if (secret.isEmpty) {
    throw const FormatException('服务端没有下发新的认证器 secret');
  }
  stdout.writeln('账号：$email');
  stdout.writeln('新 secret：$secret');
  if (otpauth.isNotEmpty) {
    stdout.writeln('otpauth：$otpauth');
  }
  stderr.writeln(
    '提醒：secret 只显示这一次，请立即交给账号本人扫码或录入认证器；'
    '关闭终端后不会再显示。',
  );
}

Future<void> _satelliteList(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final response = await broker.get(
    '/v1/proxy/api/artifacts/builds?limit=${options.limit}',
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  _printSatellite(_decodeObject(response.body));
}

Future<void> _satelliteBackfill(
  _BrokerEndpoint broker,
  _Options options,
) async {
  _noteConfirm('把当前最新分身产物补写成构建记录');
  final response = await broker.post(
    '/v1/proxy/api/artifacts/builds/backfill',
    body: utf8.encode('{}'),
  );
  if (options.json) {
    _printJson(response.body);
    return;
  }
  final body = _decodeObject(response.body);
  final recorded = body['recorded'];
  stdout.writeln(
    recorded is num && recorded > 0
        ? '已补写 ${recorded.toInt()} 条构建记录'
        : '没有可补写的产物：服务器上还没有最新产物',
  );
}

Future<void> _satelliteCheck(
  _BrokerEndpoint broker,
  _Options options,
) async {
  final repo = _normalizeGitHubRepo(options.repo?.trim().isNotEmpty == true
      ? options.repo!.trim()
      : 'zmobs/LGroup');
  final ref = options.ref?.trim().isNotEmpty == true
      ? options.ref!.trim()
      : 'main';
  final state = await _inspectSatelliteRepo(repo: repo, ref: ref);

  final source = await _loadArtifacts(broker, options);
  final freshness = _artifactFreshness(source.items, state);
  final behind = freshness.where((item) => item.behind).length;
  final unknown = freshness.where((item) => item.unknown).length;
  final noArtifacts = source.error.isEmpty && freshness.isEmpty;
  final deviceCheck = options.devices
      ? await _loadDevices(options, state)
      : null;
  final drifted =
      behind > 0 || noArtifacts || (deviceCheck?.drifted ?? false);

  if (options.json) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        ...state.toJson(),
        'artifactsSource': source.label,
        'artifacts': <Object?>[
          for (final item in freshness) item.toJson(),
        ],
        'freshness': <String, Object?>{
          'total': freshness.length,
          'behind': behind,
          'unknown': unknown,
          'drifted': drifted,
        },
        if (source.error.isNotEmpty) 'artifactsError': source.error,
        if (deviceCheck != null) 'devices': deviceCheck.toJson(),
      }),
    );
    if (options.strict && drifted) {
      exitCode = 1;
    }
    return;
  }

  stdout.writeln('仓库：$repo @ $ref');
  stdout.writeln('提交：${state.shortSha}  ${state.commitMessage}');
  if (state.commitUrl.isNotEmpty) {
    stdout.writeln('链接：${state.commitUrl}');
  }
  stdout.writeln('');
  _printTable(
    <String>['产物', '状态', '结论', '链接'],
    <List<String>>[
      for (final target in _satelliteTargets)
        <String>[
          target.label,
          state.runs[target.kind]?.status ?? '未运行',
          state.runs[target.kind]?.conclusion ?? '-',
          state.runs[target.kind]?.runUrl ?? '-',
        ],
    ],
  );
  stdout.writeln('');
  if (source.error.isNotEmpty) {
    stderr.writeln('读不到服务端产物索引：${source.error}');
  } else if (freshness.isEmpty) {
    stdout.writeln('服务端还没有分身产物。');
  } else {
    stdout.writeln(
      '服务端当前分发的分身构建（来源：${source.label}）：',
    );
    _printTable(
      <String>['平台', '架构', '类型', '构建提交', '状态', '说明'],
      <List<String>>[
        for (final item in freshness)
          <String>[
            item.platform,
            item.arch,
            item.kind,
            item.shortSha,
            item.label,
            item.hint.isEmpty ? '-' : item.hint,
          ],
      ],
    );
    stdout.writeln('');
    stdout.writeln(
      behind == 0
          ? '结论：${freshness.length} 组产物与 ${state.shortSha} 对齐'
              '${unknown > 0 ? '（$unknown 组待核对）' : ''}'
          : '结论：$behind 组产物不是 ${state.shortSha} 的最新构建'
              '${unknown > 0 ? '（另有 $unknown 组待核对）' : ''}',
    );
  }
  if (deviceCheck != null) {
    stdout.writeln('');
    if (deviceCheck.error.isNotEmpty) {
      stderr.writeln('读不到分身版本：${deviceCheck.error}');
    } else if (deviceCheck.items.isEmpty) {
      stdout.writeln('没有已认领的分身。');
    } else {
      stdout.writeln('分身实际运行的构建（来源：${deviceCheck.source}）：');
      _printTable(
        <String>['分身', '平台', '运行提交', '最新产物', '结论'],
        <List<String>>[
          for (final item in deviceCheck.items)
            <String>[
              item.device.displayName,
              item.device.platform,
              item.shortRunning.isEmpty ? '-' : item.shortRunning,
              item.shortLatest.isEmpty ? '-' : item.shortLatest,
              item.message,
            ],
        ],
      );
    }
  }
  if (options.strict && drifted) {
    exitCode = 1;
  }
}

Future<void> _satelliteBuild(
  _BrokerEndpoint broker,
  _Options options,
) async {
  if (!options.yes) {
    stderr.writeln(
      '这会触发 GitHub Actions 构建分身产物。确认后加 --yes 再执行：\n'
      '  adminctl satellite build --repo ${options.repo ?? 'zmobs/LGroup'} '
      '--ref ${options.ref ?? 'main'} --yes',
    );
    exitCode = 4;
    return;
  }
  final repo = _normalizeGitHubRepo(options.repo?.trim().isNotEmpty == true
      ? options.repo!.trim()
      : 'zmobs/LGroup');
  final ref = options.ref?.trim().isNotEmpty == true
      ? options.ref!.trim()
      : 'main';
  final state = await _inspectSatelliteRepo(repo: repo, ref: ref);

  final latestResponse = await broker.get(
    '/v1/proxy/api/artifacts/builds?limit=100',
  );
  final latest = _latestArtifacts(_decodeObject(latestResponse.body));
  final apps = latest.where((item) => item.kind == 'app').toList();
  final appUpToDate =
      apps.isNotEmpty && apps.every((item) => item.sha == state.headSha);
  final agentRun = state.runs['agent'];
  final agentUpToDate = agentRun?.succeeded ?? false;
  final appRun = state.runs['app'];
  final appRunning = !appUpToDate && (appRun?.running ?? false);
  final agentRunning = !agentUpToDate && (agentRun?.running ?? false);

  final targets = <_SatelliteTarget>[
    if (!appUpToDate && !appRunning) _satelliteTargets[0],
    if (!agentUpToDate && !agentRunning) _satelliteTargets[1],
  ];
  if (targets.isEmpty) {
    if (appRunning || agentRunning) {
      final running = <String>[
        if (appRunning) '分身界面',
        if (agentRunning) '分身本体',
      ].join('、');
      stdout.writeln('$running构建正在进行中，无需重复触发。');
      return;
    }
    stdout.writeln('仓库当前提交 ${state.shortSha} 的产物已是最新，按要求重新构建。');
    targets.addAll(_satelliteTargets);
  }

  final triggered = <String>[];
  final failures = <String>[];
  for (final target in targets) {
    try {
      await _githubRequest(
        'POST',
        Uri.parse(
          'https://api.github.com/repos/$repo/actions/workflows/'
          '${target.workflow}/dispatches',
        ),
        body: <String, Object?>{'ref': ref},
      );
      triggered.add(target.label);
    } on Object catch (error) {
      failures.add('${target.label}：$error');
    }
  }
  if (triggered.isNotEmpty) {
    stdout.writeln(
      '已触发${triggered.join('、')}构建（${state.shortSha}），'
      '完成后用 adminctl satellite 查看产物。',
    );
  }
  if (failures.isNotEmpty) {
    stderr.writeln('触发失败：${failures.join('；')}');
    exitCode = 1;
  }
}

void _noteConfirm(String what) {
  stderr.writeln('已请求管理台确认：$what（60 秒内点「确认执行」）…');
}

Future<void> _restrictFilePermissions(File file) async {
  if (Platform.isWindows) {
    return;
  }
  try {
    await Process.run('chmod', <String>['600', file.path]);
  } on Object {
    // 没有 chmod 不阻断备份导出。
  }
}

String _purposeAt(_Options options, int index, String hint) {
  final purpose = _positionalAt(
    options,
    index,
    '用法：adminctl ${options.command} <$hint>',
  );
  if (!_resignPurposes.contains(purpose)) {
    throw FormatException('未知用途：$purpose（可选 apps / plugin / calendar）');
  }
  return purpose;
}

String _purposeLabel(String purpose) {
  switch (purpose) {
    case 'apps':
      return '应用中心';
    case 'plugin':
      return '插件市场';
    default:
      return '法定工作日';
  }
}

String _positionalAt(_Options options, int index, String usage) {
  if (options.positional.length <= index) {
    throw FormatException(usage);
  }
  final value = options.positional[index];
  if (value.trim().isEmpty) {
    throw FormatException(usage);
  }
  return value;
}

Object? _readJsonFile(_Options options, String label) {
  final path = options.file;
  if (path == null || path.isEmpty) {
    throw FormatException('缺少 --file <JSON 文件>（$label）');
  }
  final file = File(_expandHome(path));
  if (!file.existsSync()) {
    throw FormatException('找不到文件：${file.path}');
  }
  final text = file.readAsStringSync();
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw FormatException('${file.path} 不是合法 JSON');
  }
  if (decoded is! Map) {
    throw FormatException('${file.path} 顶层必须是 JSON 对象');
  }
  return decoded;
}

/// 一次「一键构建分身」要触发的 workflow，与 lg-admin 页面保持一致。
class _SatelliteTarget {
  const _SatelliteTarget(this.kind, this.workflow, this.label);

  final String kind;
  final String workflow;
  final String label;
}

const List<_SatelliteTarget> _satelliteTargets = <_SatelliteTarget>[
  _SatelliteTarget('app', 'build-agents.yml', '分身界面'),
  _SatelliteTarget('agent', 'build-satellite.yml', '分身本体'),
];

class _SatelliteRunInfo {
  const _SatelliteRunInfo({
    required this.status,
    required this.conclusion,
    required this.runUrl,
    this.createdAt,
  });

  final String status;
  final String conclusion;
  final String runUrl;
  final DateTime? createdAt;

  bool get running => status != 'completed';

  bool get succeeded => status == 'completed' && conclusion == 'success';

  Map<String, Object?> toJson() => <String, Object?>{
    'status': status,
    'conclusion': conclusion,
    'runUrl': runUrl,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
  };
}

class _SatelliteRepoState {
  const _SatelliteRepoState({
    required this.repo,
    required this.ref,
    required this.headSha,
    required this.commitMessage,
    required this.commitUrl,
    required this.runs,
  });

  final String repo;
  final String ref;
  final String headSha;
  final String commitMessage;
  final String commitUrl;
  final Map<String, _SatelliteRunInfo?> runs;

  String get shortSha =>
      headSha.length <= 7 ? headSha : headSha.substring(0, 7);

  Map<String, Object?> toJson() => <String, Object?>{
    'repo': repo,
    'ref': ref,
    'headSha': headSha,
    'commitMessage': commitMessage,
    'commitUrl': commitUrl,
    'runs': <String, Object?>{
      for (final entry in runs.entries)
        entry.key: entry.value?.toJson() ?? <String, Object?>{'status': 'none'},
    },
  };
}

class _ArtifactSummary {
  const _ArtifactSummary({required this.kind, required this.sha});

  final String kind;
  final String sha;
}

/// 一条当前分发产物的新鲜度，判定口径与管理台「分身构建」页一致：
/// - 分身界面（app）：产物 sha 直接来自公开仓提交，和 HEAD 精确比对；
/// - 分身本体（agent）：产物 sha 是私有仓 worker 的提交，不可比；以
///   「HEAD 上 build-satellite.yml 已成功，且产物构建时间不早于那次运行」为最新。
class _ArtifactFreshness {
  const _ArtifactFreshness({
    required this.platform,
    required this.arch,
    required this.kind,
    required this.sha,
    required this.label,
    this.builtAt,
    this.hint = '',
  });

  final String platform;
  final String arch;
  final String kind;
  final String sha;
  final String label;
  final DateTime? builtAt;
  final String hint;

  String get shortSha => sha.length <= 7 ? sha : sha.substring(0, 7);

  bool get behind => label == '落后';

  bool get unknown => label == '待核对';

  Map<String, Object?> toJson() => <String, Object?>{
    'platform': platform,
    'arch': arch,
    'kind': kind,
    'sha': sha,
    'shortSha': shortSha,
    'builtAt': builtAt?.millisecondsSinceEpoch ?? 0,
    'stateLabel': label,
    'hint': hint,
  };
}

List<_ArtifactFreshness> _artifactFreshness(
  List<Map<String, Object?>> items,
  _SatelliteRepoState state,
) {
  final entries = <_ArtifactFreshness>[];
  for (final map in items) {
    final platform = _text(map['platform']);
    final arch = _text(map['arch']);
    final kind = _text(map['kind']);
    final sha = _text(map['sha']);
    if (platform.isEmpty || sha.isEmpty) {
      continue;
    }
    final builtAtMs = map['builtAt'] is num
        ? (map['builtAt']! as num).toInt()
        : 0;
    final builtAt = builtAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(builtAtMs)
        : null;
    var label = '待核对';
    var hint = '';
    if (state.headSha.isEmpty) {
      hint = '没有仓库提交';
    } else if (kind == 'app') {
      if (_sameCommitShort(sha, state.headSha)) {
        label = '最新';
      } else {
        label = '落后';
        hint = '仓库 ${state.shortSha}';
      }
    } else {
      final run = state.runs['agent'];
      if (run == null) {
        hint = '仓库提交上还没有分身本体构建';
      } else if (run.running) {
        hint = '构建中';
      } else if (!run.succeeded) {
        label = '落后';
        hint = 'HEAD 构建失败';
      } else if (builtAt != null &&
          run.createdAt != null &&
          builtAt.isBefore(run.createdAt!)) {
        label = '落后';
        hint = 'HEAD 构建已成功，但索引里还是更早的产物';
      } else {
        label = '最新';
      }
    }
    entries.add(
      _ArtifactFreshness(
        platform: platform,
        arch: arch,
        kind: kind,
        sha: sha,
        label: label,
        builtAt: builtAt,
        hint: hint,
      ),
    );
  }
  return entries;
}

/// 只比较前 7 位：索引里可能给完整 sha，仓库也可能给短 sha。
bool _sameCommitShort(String a, String b) {
  if (a.isEmpty || b.isEmpty) {
    return false;
  }
  final left = a.length <= 7 ? a : a.substring(0, 7);
  final right = b.length <= 7 ? b : b.substring(0, 7);
  return left.toLowerCase() == right.toLowerCase();
}

/// 服务端当前分发产物的一次读取结果。
class _ArtifactSource {
  const _ArtifactSource({required this.label, required this.items})
    : error = '';

  const _ArtifactSource.failed(this.error)
    : label = '',
      items = const <Map<String, Object?>>[];

  final String label;
  final List<Map<String, Object?>> items;
  final String error;
}

/// 优先走管理台代理（字段最全）；管理台没开或口令失效时退回主终端凭据
/// 直接读 `/api/artifacts/latest`，保证 `satellite check` 不依赖管理台常驻。
Future<_ArtifactSource> _loadArtifacts(
  _BrokerEndpoint broker,
  _Options options,
) async {
  try {
    final response = await broker.get(
      '/v1/proxy/api/artifacts/builds?limit=100',
    );
    final body = _decodeObject(response.body);
    final raw = body['artifacts'];
    return _ArtifactSource(
      label: '管理台代理',
      items: <Map<String, Object?>>[
        if (raw is List)
          for (final item in raw)
            if (item is Map) item.cast<String, Object?>(),
      ],
    );
  } on Object catch (error) {
    final brokerMessage = error is _BrokerError ? error.message : '$error';
    try {
      final items = await _artifactsViaIndex(options);
      return _ArtifactSource(label: '产物索引（主终端凭据）', items: items);
    } on SatelliteCredentialException catch (credentialError) {
      return _ArtifactSource.failed(
        '管理台未连接（$brokerMessage）；产物索引不可用：'
        '${credentialError.message}',
      );
    } on Object catch (indexError) {
      return _ArtifactSource.failed(
        '管理台未连接（$brokerMessage）；产物索引读取失败：$indexError',
      );
    }
  }
}

Future<List<Map<String, Object?>>> _artifactsViaIndex(
  _Options options,
) async {
  final dataDirectory = _resolveDataDirectory(options.dataDirectory);
  final resolved = await resolveSatelliteCredentials(
    dataDirectory: dataDirectory.path,
  );
  final service = ArtifactIndexService();
  try {
    final artifacts = await service.fetchLatest(
      credentials: resolved.credentials,
    );
    return <Map<String, Object?>>[
      for (final artifact in artifacts)
        <String, Object?>{
          'platform': artifact.platform,
          'arch': artifact.arch,
          'kind': artifact.kind,
          'sha': artifact.sha,
          'builtAt': artifact.builtAt,
        },
    ];
  } finally {
    service.close();
  }
}

/// 分身实际运行版本的一次巡检结果。
class _DeviceCheckResult {
  const _DeviceCheckResult({required this.source, required this.items})
    : error = '';

  const _DeviceCheckResult.failed(this.error)
    : source = '',
      items = const <DeviceVersionCheck>[];

  final String source;
  final List<DeviceVersionCheck> items;
  final String error;

  bool get drifted => items.any(
    (item) =>
        item.state == SatelliteVersionState.mismatch ||
        item.state == SatelliteVersionState.ambiguous,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source,
    'items': <Object?>[for (final item in items) item.toJson()],
    if (error.isNotEmpty) 'error': error,
  };
}

Future<_DeviceCheckResult> _loadDevices(
  _Options options,
  _SatelliteRepoState state,
) async {
  final dataDirectory = _resolveDataDirectory(options.dataDirectory);
  try {
    final resolved = await resolveSatelliteCredentials(
      dataDirectory: dataDirectory.path,
    );
    final service = SatelliteVersionService();
    final report = await service.check(
      credentials: resolved.credentials,
      fallbackSha: state.headSha.isEmpty ? null : state.headSha,
      fallbackLabel: '仓库 HEAD',
    );
    return _DeviceCheckResult(
      source: '主终端凭据',
      items: report.devices,
    );
  } on SatelliteCredentialException catch (error) {
    return _DeviceCheckResult.failed(error.message);
  } on Object catch (error) {
    return _DeviceCheckResult.failed('$error');
  }
}

String? _githubTokenCache;

/// 直连 GitHub 的只读查询/触发。token 只在内存，不写日志、不进输出。
Future<Map<String, Object?>> _githubRequest(
  String method,
  Uri uri, {
  String? token,
  Object? body,
}) async {
  final credential = token ?? await _githubToken();
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.openUrl(method, uri);
    request.headers.set('accept', 'application/vnd.github+json');
    request.headers.set('authorization', 'Bearer $credential');
    request.headers.set('user-agent', 'LGroup-AdminCLI/1.0');
    request.headers.set('x-github-api-version', '2022-11-28');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close().timeout(
      const Duration(seconds: 30),
    );
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _CommandException(
        'GitHub 返回 HTTP ${response.statusCode}：${_safeGitHubBody(text)}',
      );
    }
    if (text.trim().isEmpty) {
      return const <String, Object?>{};
    }
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      return decoded.cast<String, Object?>();
    }
    throw const _CommandException('GitHub 返回的不是 JSON 对象');
  } on _CommandException {
    rethrow;
  } on FormatException catch (error) {
    throw _CommandException('GitHub 返回格式错误：${error.message}');
  } on Object catch (error) {
    throw _CommandException('无法连接 GitHub：$error');
  } finally {
    client.close(force: true);
  }
}

Future<String> _githubToken() async {
  final cached = _githubTokenCache;
  if (cached != null && cached.isNotEmpty) {
    return cached;
  }
  final fromEnv = Platform.environment['DOBUILDER_GITHUB_TOKEN']?.trim() ?? '';
  if (fromEnv.isNotEmpty) {
    _githubTokenCache = fromEnv;
    return fromEnv;
  }
  final home =
      Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '';
  if (home.trim().isNotEmpty) {
    final path = <String>[
      home,
      '.config',
      'dobuilder',
      'github_token',
    ].join(Platform.pathSeparator);
    try {
      final file = File(path);
      if (await file.exists()) {
        final token = (await file.readAsString()).trim();
        if (token.isNotEmpty) {
          _githubTokenCache = token;
          return token;
        }
      }
    } on Object {
      // 读不到就继续尝试系统 Git 凭据。
    }
  }
  try {
    final process = await Process.start('git', const <String>[
      'credential',
      'fill',
    ]);
    process.stdin.writeln('protocol=https');
    process.stdin.writeln('host=github.com');
    process.stdin.writeln();
    await process.stdin.close();
    final stdout = await process.stdout.transform(utf8.decoder).join();
    await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    for (final line in stdout.split(RegExp(r'[\r\n]'))) {
      if (line.startsWith('password=')) {
        final token = line.substring('password='.length).trim();
        if (token.isNotEmpty) {
          _githubTokenCache = token;
          return token;
        }
      }
    }
  } on Object {
    // 落入统一提示。
  }
  throw const _CommandException(
    '未找到 GitHub 凭据。请配置 DOBUILDER_GITHUB_TOKEN、'
    '~/.config/dobuilder/github_token，或系统 Git 凭据。',
  );
}

Future<_SatelliteRepoState> _inspectSatelliteRepo({
  required String repo,
  required String ref,
}) async {
  final token = await _githubToken();
  final commit = await _githubRequest(
    'GET',
    Uri.parse(
      'https://api.github.com/repos/$repo/commits/${Uri.encodeComponent(ref)}',
    ),
    token: token,
  );
  final headSha = _text(commit['sha']);
  if (headSha.isEmpty) {
    throw const _CommandException('仓库提交缺少 sha，无法判断是否已是最新。');
  }
  final commitInfo = commit['commit'];
  final message = commitInfo is Map
      ? _text(commitInfo['message']).split('\n').first.trim()
      : '';
  final runs = <String, _SatelliteRunInfo?>{};
  for (final target in _satelliteTargets) {
    runs[target.kind] = await _findSatelliteRun(
      repo: repo,
      ref: ref,
      target: target,
      headSha: headSha,
      token: token,
    );
  }
  return _SatelliteRepoState(
    repo: repo,
    ref: ref,
    headSha: headSha,
    commitMessage: message,
    commitUrl: _text(commit['html_url']),
    runs: runs,
  );
}

Future<_SatelliteRunInfo?> _findSatelliteRun({
  required String repo,
  required String ref,
  required _SatelliteTarget target,
  required String headSha,
  required String token,
}) async {
  final body = await _githubRequest(
    'GET',
    Uri.parse(
      'https://api.github.com/repos/$repo/actions/workflows/'
      '${target.workflow}/runs?per_page=30',
    ),
    token: token,
  );
  final rawRuns = body['workflow_runs'];
  if (rawRuns is! List) {
    return null;
  }
  for (final item in rawRuns) {
    if (item is! Map) {
      continue;
    }
    final run = item.cast<String, Object?>();
    if (_text(run['head_sha']) != headSha) {
      continue;
    }
    final headBranch = _text(run['head_branch']);
    if (headBranch.isNotEmpty && headBranch != ref) {
      continue;
    }
    return _SatelliteRunInfo(
      status: _text(run['status']),
      conclusion: _text(run['conclusion']),
      runUrl: _text(run['html_url']),
      createdAt: DateTime.tryParse(_text(run['created_at'])),
    );
  }
  return null;
}

List<_ArtifactSummary> _latestArtifacts(Map<String, Object?> body) {
  final raw = body['artifacts'];
  if (raw is! List) {
    return const <_ArtifactSummary>[];
  }
  return <_ArtifactSummary>[
    for (final item in raw)
      if (item is Map)
        _ArtifactSummary(
          kind: _text(item['kind']),
          sha: _text(item['sha']),
        ),
  ];
}

String _normalizeGitHubRepo(String raw) {
  var value = raw.trim();
  final ssh = RegExp(r'^git@[^:]+:(.+)$').firstMatch(value);
  if (ssh != null) {
    value = ssh.group(1) ?? '';
  } else {
    final uri = Uri.tryParse(value);
    if (uri != null && uri.host.isNotEmpty) {
      value = uri.path.replaceFirst(RegExp(r'^/'), '');
    }
  }
  value = value.replaceFirst(RegExp(r'\.git$'), '');
  if (!RegExp(r'^[^/\s]+/[^/\s]+$').hasMatch(value)) {
    throw FormatException('仓库标识应为 owner/repo：$raw');
  }
  return value;
}

String _safeGitHubBody(String body) {
  var text = body.length > 300 ? body.substring(0, 300) : body;
  text = text.replaceAll(
    RegExp(r'gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+'),
    '[redacted]',
  );
  return text;
}

void _printStorage(Map<String, Object?> body) {
  final cos = body['cos'] is Map
      ? (body['cos'] as Map).cast<String, Object?>()
      : const <String, Object?>{};
  final enabled = cos['enabled'] == true;
  final configured = cos['configured'] == true;
  final secretKeySet = cos['secretKeySet'] == true;
  _printTable(
    <String>['字段', '值'],
    <List<String>>[
      <String>[
        '生效后端',
        _text(body['active']) == 'cos' ? '腾讯云 COS（境内优先）' : 'Cloudflare R2（兜底）',
      ],
      <String>[
        'COS 配置',
        configured ? (enabled ? '已启用' : '已保存，未启用') : '未配置',
      ],
      <String>['SecretId', _text(cos['secretId'])],
      <String>[
        'SecretKey',
        secretKeySet ? '已保存（${_text(cos['secretKeyHint'])}）' : '未保存',
      ],
      <String>['Bucket', _text(cos['bucket'])],
      <String>['Region', _text(cos['region'])],
      <String>['自定义域名', _text(cos['customDomain'])],
      <String>['最后修改', _time(cos['updatedAt']) ?? '-'],
      <String>['修改人', _text(cos['updatedBy'])],
    ],
  );
}

void _printStorageTest(Map<String, Object?> body) {
  final ok = body['ok'] == true;
  stdout.writeln(ok ? 'COS 连接测试成功' : 'COS 连接测试失败');
  stdout.writeln('端点：${_text(body['endpoint'])}');
  stdout.writeln('耗时：${_valueText(body['latencyMs'])} ms');
}

void _printSatellite(Map<String, Object?> body) {
  final artifacts = body['artifacts'];
  if (artifacts is List && artifacts.isNotEmpty) {
    stdout.writeln('当前最新产物：');
    _printTable(
      <String>['平台', '架构', '类型', 'sha', '文件', '上传时间'],
      <List<String>>[
        for (final item in artifacts)
          if (item is Map)
            <String>[
              _text(item['platform']),
              _text(item['arch']),
              _text(item['kind']),
              _text(item['shortSha']).isEmpty
                  ? _clip(_text(item['sha']), 8)
                  : _text(item['shortSha']),
              _clip(_text(item['file']), 32),
              _time(item['uploadedAt']) ?? '-',
            ],
      ],
    );
    stdout.writeln('');
  } else {
    stdout.writeln('服务器上还没有分身产物。');
  }
  final builds = body['builds'];
  if (builds is List && builds.isNotEmpty) {
    stdout.writeln('构建记录：');
    _printTable(
      <String>['时间', '平台/架构/类型', 'sha', 'runner', '上传人'],
      <List<String>>[
        for (final item in builds)
          if (item is Map)
            <String>[
              _time(item['uploadedAt']) ?? _time(item['builtAt']) ?? '-',
              '${_text(item['platform'])}/${_text(item['arch'])}/${_text(item['kind'])}',
              _text(item['shortSha']).isEmpty
                  ? _clip(_text(item['sha']), 8)
                  : _text(item['shortSha']),
              _text(item['runner']),
              _text(item['uploadedBy']),
            ],
      ],
    );
  }
}

const Set<String> _knownCommands = <String>{
  'status',
  'keys',
  'apps',
  'plugins',
  'storage',
  'account',
  'satellite',
  'calendar',
  'resign',
};

const Set<String> _resignPurposes = <String>{'apps', 'plugin', 'calendar'};

class _Options {
  const _Options({
    required this.command,
    required this.positional,
    required this.json,
    required this.yes,
    required this.strict,
    required this.devices,
    required this.help,
    required this.dataDirectory,
    required this.file,
    required this.out,
    required this.email,
    required this.repo,
    required this.ref,
    required this.limit,
    required this.reason,
  });

  final String command;
  final List<String> positional;
  final bool json;
  final bool yes;
  final bool strict;
  final bool devices;
  final bool help;
  final String? dataDirectory;
  final String? file;
  final String? out;
  final String? email;
  final String? repo;
  final String? ref;
  final int limit;
  final String reason;

  static _Options parse(List<String> args) {
    final positional = <String>[];
    var json = false;
    var yes = false;
    var strict = false;
    var devices = false;
    var help = false;
    String? dataDirectory;
    String? file;
    String? out;
    String? email;
    String? repo;
    String? ref;
    var limit = 100;
    var reason = '命令行发起';
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      String value(String flag) {
        if (index + 1 >= args.length) {
          throw FormatException('缺少参数值：$flag');
        }
        index++;
        return args[index];
      }

      if (arg == '--json') {
        json = true;
      } else if (arg == '--yes' || arg == '-y') {
        yes = true;
      } else if (arg == '--strict') {
        strict = true;
      } else if (arg == '--devices') {
        devices = true;
      } else if (arg == '--data-dir') {
        dataDirectory = value('--data-dir');
      } else if (arg == '--file') {
        file = value('--file');
      } else if (arg == '--out') {
        out = value('--out');
      } else if (arg == '--email') {
        email = value('--email');
      } else if (arg == '--repo') {
        repo = value('--repo');
      } else if (arg == '--ref') {
        ref = value('--ref');
      } else if (arg == '--limit') {
        final raw = value('--limit');
        final parsed = int.tryParse(raw);
        if (parsed == null || parsed <= 0) {
          throw FormatException('--limit 需要正整数：$raw');
        }
        limit = parsed;
      } else if (arg == '--reason') {
        reason = value('--reason');
      } else if (arg == '-h' || arg == '--help') {
        help = true;
      } else if (arg.startsWith('-')) {
        throw FormatException('未知参数：$arg');
      } else {
        positional.add(arg);
      }
    }
    final command = positional.isEmpty ? '' : positional.removeAt(0);
    return _Options(
      command: command,
      positional: positional,
      json: json,
      yes: yes,
      strict: strict,
      devices: devices,
      help: help,
      dataDirectory: dataDirectory,
      file: file,
      out: out,
      email: email,
      repo: repo,
      ref: ref,
      limit: limit,
      reason: reason,
    );
  }
}

/// 管理代理端点：`broker.json` 给端口，`keypass.txt` 给一次性口令。
class _BrokerEndpoint {
  const _BrokerEndpoint({required this.port, required this.token});

  final int port;
  final String token;

  static Future<_BrokerEndpoint?> load(Directory dataDirectory) async {
    final dir = Directory(
      '${dataDirectory.path}${Platform.pathSeparator}plugin_publish',
    );
    final endpointFile = File(
      '${dir.path}${Platform.pathSeparator}broker.json',
    );
    final keypassFile = File(
      '${dir.path}${Platform.pathSeparator}keypass.txt',
    );
    if (!await endpointFile.exists() || !await keypassFile.exists()) {
      return null;
    }
    try {
      final decoded = jsonDecode(await endpointFile.readAsString());
      if (decoded is! Map) {
        return null;
      }
      final port = decoded['port'];
      final token = (await keypassFile.readAsString()).trim();
      if (port is! num || token.isEmpty) {
        return null;
      }
      return _BrokerEndpoint(port: port.toInt(), token: token);
    } on Object {
      return null;
    }
  }

  Future<_BrokerResponse> get(String path, {bool allowNotFound = false}) =>
      _send('GET', path, allowNotFound: allowNotFound);

  Future<_BrokerResponse> post(String path, {List<int>? body}) =>
      _send('POST', path, body: body);

  Future<_BrokerResponse> put(String path, {List<int>? body}) =>
      _send('PUT', path, body: body);

  Future<_BrokerResponse> delete(String path) => _send('DELETE', path);

  Future<_BrokerResponse> _send(
    String method,
    String path, {
    List<int>? body,
    bool allowNotFound = false,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5);
    try {
      final uri = Uri.parse('http://127.0.0.1:$port$path');
      final request = await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final payload = body ?? const <int>[];
      if (payload.isEmpty) {
        request.headers.contentLength = 0;
      } else {
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = payload.length;
        request.add(payload);
      }
      // 敏感动作要等人点确认，留足 60 秒确认 + 转发余量。
      final response = await request.close().timeout(
        const Duration(minutes: 5),
      );
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode == 404 && allowNotFound) {
        return _BrokerResponse(statusCode: 404, body: text);
      }
      if (response.statusCode == 401) {
        throw const _BrokerError(
          401,
          '管理台未登录或 CLI 口令已失效：请打开管理台登录 owner 账号，'
          '并在「CLI」分区重新生成 CLI 口令。',
        );
      }
      if (response.statusCode == 403) {
        throw _BrokerError(
          403,
          '管理台拒绝了该操作：${_errorText(text)}',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _BrokerError(
          response.statusCode,
          '管理台返回 HTTP ${response.statusCode}：${_errorText(text)}',
        );
      }
      return _BrokerResponse(statusCode: response.statusCode, body: text);
    } on SocketException {
      throw const _BrokerError(1, '连不上本机管理代理：管理台可能已关闭。');
    } finally {
      client.close(force: true);
    }
  }
}

class _BrokerResponse {
  const _BrokerResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

class _BrokerError implements Exception {
  const _BrokerError(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => message;
}

class _CommandException implements Exception {
  const _CommandException(this.message);

  final String message;

  @override
  String toString() => message;
}

String _errorText(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['error'] is String) {
      return (decoded['error']! as String).trim();
    }
  } on FormatException {
    // 落回原文。
  }
  return body.trim();
}

Map<String, Object?> _decodeObject(String body) {
  final decoded = jsonDecode(body);
  if (decoded is Map) {
    return decoded.cast<String, Object?>();
  }
  throw const FormatException('代理返回的不是 JSON 对象');
}

void _printKeys(Map<String, Object?> body) {
  final keys = body['keys'];
  if (keys is! List || keys.isEmpty) {
    stdout.writeln('服务端还没有签名密钥记录。');
    return;
  }
  for (final item in keys) {
    if (item is! Map) {
      continue;
    }
    final map = item.cast<String, Object?>();
    final configured = map['configured'] == true;
    final title = _text(map['title']);
    final purpose = _text(map['purpose']);
    stdout.writeln('$title（$purpose）');
    if (!configured) {
      stdout.writeln('  未配置：客户端对应链路会报「未配置签名密钥」');
      stdout.writeln('');
      continue;
    }
    stdout.writeln('  keyId      ${_text(map['keyId'])}');
    stdout.writeln('  公钥       ${_text(map['publicKey'])}');
    final created = _time(map['createdAt']);
    if (created != null) {
      stdout.writeln('  生成时间   $created');
    }
    final rotated = _time(map['rotatedAt']);
    if (rotated != null) {
      stdout.writeln('  最近轮换   $rotated');
    }
    stdout.writeln('');
  }
}

void _printApps(Map<String, Object?> body) {
  final apps = body['apps'];
  if (apps is! List || apps.isEmpty) {
    stdout.writeln('应用目录为空。');
    return;
  }
  _printTable(
    <String>['ID', '名称', '版本', '更新时间'],
    <List<String>>[
      for (final item in apps)
        if (item is Map)
          <String>[
            _text(item['id']),
            _clip(_text(item['name']), 28),
            _versionsText(item['versions']),
            _time(item['updatedAt']) ?? '-',
          ],
    ],
  );
}

void _printPlugins(Map<String, Object?> body) {
  final plugins = body['plugins'];
  if (plugins is! List || plugins.isEmpty) {
    stdout.writeln('插件市场为空。');
    return;
  }
  _printTable(
    <String>['ID', '名称', '状态', '更新时间'],
    <List<String>>[
      for (final item in plugins)
        if (item is Map)
          <String>[
            _text(item['id']),
            _clip(_text(item['name']), 28),
            _text(item['status']),
            _time(item['updatedAt']) ?? '-',
          ],
    ],
  );
}

void _printCalendar(Map<String, Object?> body) {
  final payload = body['payload'];
  if (payload is! Map) {
    _printKeyValues(body);
    return;
  }
  _printTable(
    <String>['字段', '值'],
    <List<String>>[
      <String>['版本', _text(payload['version'])],
      <String>['覆盖开始', _text(payload['coverageStart'])],
      <String>['覆盖结束', _text(payload['coverageEnd'])],
      <String>['checksum', _text(body['checksum'])],
      <String>['发布时间', _time(body['publishedAt']) ?? '-'],
      <String>['签名', _text(body['signature']).isEmpty ? '无' : '已签名'],
    ],
  );
}

void _printKeyValues(Map<String, Object?> body) {
  _printTable(
    <String>['字段', '值'],
    <List<String>>[
      for (final entry in body.entries)
        <String>[_text(entry.key), _valueText(entry.value)],
    ],
  );
}

void _printTable(List<String> headers, List<List<String>> rows) {
  final widths = <int>[
    for (var i = 0; i < headers.length; i++)
      rows.fold<int>(
        headers[i].length,
        (max, row) =>
            row.length > i && row[i].length > max ? row[i].length : max,
      ),
  ];
  String line(List<String> cells) {
    final buffer = StringBuffer();
    for (var i = 0; i < cells.length; i++) {
      if (i > 0) {
        buffer.write('  ');
      }
      buffer.write(cells[i].padRight(widths[i]));
    }
    return buffer.toString().trimRight();
  }

  stdout.writeln(line(headers));
  stdout.writeln(line(<String>[for (final width in widths) '-' * width]));
  for (final row in rows) {
    stdout.writeln(line(row));
  }
}

String _valueText(Object? value) {
  if (value == null) {
    return '-';
  }
  if (value is String) {
    return value.isEmpty ? '-' : value;
  }
  if (value is num || value is bool) {
    return '$value';
  }
  if (value is List) {
    return value.isEmpty ? '-' : '${value.length} 项';
  }
  if (value is Map) {
    return '<对象>';
  }
  return '$value';
}

String _versionsText(Object? raw) {
  if (raw is! List || raw.isEmpty) {
    return '-';
  }
  final versions = <String>[for (final item in raw) '$item'];
  return versions.length <= 3
      ? versions.join(', ')
      : '${versions.take(2).join(', ')} … (+${versions.length - 2})';
}

String _text(Object? raw) => raw is String ? raw.trim() : '';

String? _time(Object? raw) {
  if (raw is! num || raw <= 0) {
    return null;
  }
  final value = DateTime.fromMillisecondsSinceEpoch(raw.toInt()).toLocal();
  return '${value.year}-${_two(value.month)}-${_two(value.day)} '
      '${_two(value.hour)}:${_two(value.minute)}';
}

String _two(int value) => value.toString().padLeft(2, '0');

String _clip(String value, int max) {
  if (value.length <= max) {
    return value;
  }
  return '${value.substring(0, max - 1)}…';
}

void _printJson(String body) {
  try {
    final decoded = jsonDecode(body);
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(decoded));
  } on FormatException {
    stdout.writeln(body);
  }
}

Directory _resolveDataDirectory(String? explicit) {
  if (explicit != null && explicit.trim().isNotEmpty) {
    return Directory(_expandHome(explicit.trim()));
  }
  final env = Platform.environment['DOBUILDER_DATA_DIR'];
  if (env != null && env.trim().isNotEmpty) {
    return Directory(_expandHome(env.trim()));
  }
  final root = _defaultRootDirectory();
  final configFile = File('${root.path}${Platform.pathSeparator}config.json');
  try {
    if (configFile.existsSync()) {
      final decoded = jsonDecode(configFile.readAsStringSync());
      if (decoded is Map && decoded['dataDirectory'] is String) {
        final value = (decoded['dataDirectory']! as String).trim();
        if (value.isNotEmpty) {
          return Directory(_expandHome(value));
        }
      }
    }
  } on Object {
    // 配置读不出来时回落默认数据目录。
  }
  return Directory('${root.path}${Platform.pathSeparator}data');
}

Directory _defaultRootDirectory() {
  if (Platform.isMacOS) {
    final home = Platform.environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory('$home/Library/Application Support/DoBuilder');
    }
  }
  final appData = Platform.environment['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory('$appData\\DoBuilder');
  }
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory('$home/.do_builder');
  }
  return Directory('${Directory.current.path}/DoBuilder');
}

String _expandHome(String value) {
  if (!value.startsWith('~')) {
    return value;
  }
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home == null || home.isEmpty) {
    return value;
  }
  return '$home${value.substring(1)}';
}

void _printUsage() {
  stdout.writeln('''
adminctl - LGroup 管理台本机 CLI（需要管理台已登录并生成 CLI 口令）

只读：
  adminctl status                     本机代理与登录状态
  adminctl keys [list] [--json]       签名密钥状态（应用中心 / 插件市场 / 工作日）
  adminctl apps [list] [--json]       应用中心目录
  adminctl plugins [--json]           插件市场目录
  adminctl storage [list] [--json]    产物存储配置（COS 开关，密钥脱敏）
  adminctl calendar [show] [--json]   当前法定工作日数据包
  adminctl calendar pubkey [--json]   法定工作日签名公钥
  adminctl satellite [list] [--json] [--limit N]
                                      分身最新产物与构建记录

写入（管理台会弹窗确认，60 秒不确认自动拒绝）：
  adminctl keys generate <用途>             生成 / 轮换密钥
  adminctl keys backup <用途> --out <文件>  导出加密私钥备份
  adminctl resign <用途> --yes              用当前密钥重签存量数据
  adminctl apps publish --file <定义.json>   发布 / 覆盖应用中心定义
  adminctl apps revoke <应用ID> <版本> [--reason 原因]
  adminctl apps delete <应用ID> [版本] --yes 删除应用或单个版本
  adminctl calendar publish --file <数据包.json>
                                           发布法定工作日数据包
  adminctl storage set --file <COS配置.json> 保存 / 覆盖 COS 配置与开关
  adminctl storage test --file <COS配置.json>
                                           写入并删除探针文件测试连接
  adminctl account reset --email <邮箱> --yes
                                           重置账号认证器，返回新 secret
  adminctl satellite backfill              补写当前最新产物为构建记录

GitHub Actions（使用本机 GitHub 凭据，不经过管理台代理）：
  adminctl satellite check [--repo owner/repo] [--ref main] [--json] [--strict]
                                           [--devices]
                                           查看仓库提交、workflow 状态、
                                           服务端产物是否 HEAD 最新；
                                           --devices 一并比对分身实际运行的版本
  adminctl satellite build [--repo owner/repo] [--ref main] --yes
                                           触发未构建/未成功的分身产物 workflow

  用途：apps / plugin / calendar

选项：
  --data-dir <路径>   指定 LGroup 数据目录（默认读 config.json / 系统默认）
  --json              输出原始 JSON
  --file <路径>       写命令的 JSON 请求体
  --out <路径>        导出文件路径（keys backup 必需）
  --email <邮箱>      account reset 的目标账号
  --repo owner/repo   satellite 仓库（默认 zmobs/LGroup）
  --ref <分支>        satellite 分支（默认 main）
  --limit <N>         satellite list 返回条数（默认 100）
  --strict            satellite check 发现产物落后时用退出码 1
  --devices           satellite check 一并比对各分身实际运行的版本
  --reason <文本>     撤销原因（默认「命令行发起」）
  --yes, -y           不可撤销 / 会改线上状态的操作必须显式确认
  -h, --help          显示帮助

退出码：0 成功、1 请求失败（--strict 时含产物落后）、2 找不到本机代理、
        3 未登录或口令失效、4 被拒绝 / 缺少确认、64 用法错误。

说明：
  端口读自 <数据目录>/plugin_publish/broker.json，一次性口令读自同目录
  keypass.txt（目录名为兼容 pluginctl 保留）；管理台退出登录后两者都会被删除，
  CLI 会提示先登录。除 satellite check/build 直连 GitHub 外，命令都通过管理台
  代理执行，敏感写入需要管理台人工确认。satellite check/build 的 GitHub 凭据
  依次读 DOBUILDER_GITHUB_TOKEN、~/.config/dobuilder/github_token、系统 Git 凭据；
  只把令牌放在保险箱 GitHub App 时，请先导出为环境变量或本机令牌文件。
''');
}
