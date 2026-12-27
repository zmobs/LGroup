import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import 'ctl_command_registry.dart';

/// 主终端本机控制端点：只绑 127.0.0.1，所有在线请求要求每会话令牌。
class PrimaryCtlServer {
  PrimaryCtlServer({
    required this.registry,
    required this.dataDirectory,
    required this.appVersion,
    required this.isVaultUnlocked,
    required this.isAccountLoggedIn,
    required this.startedAt,
    String? token,
  }) : token = token ?? generateCtlToken();

  final CtlCommandRegistry registry;
  final Directory dataDirectory;
  final String appVersion;
  final bool Function() isVaultUnlocked;
  final bool Function() isAccountLoggedIn;
  final DateTime startedAt;
  final String token;

  HttpServer? _server;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  File get endpointFile => ctlEndpointFileForDataDirectory(dataDirectory);
  File get auditFile => ctlAuditFileForDataDirectory(dataDirectory);

  Future<void> start() async {
    if (_server != null) {
      return;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object error, StackTrace stackTrace) {
        AppLogger.instance.warn(
          'Ctl',
          '控制端点监听异常',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
    await _writeEndpoint(server.port);
    AppLogger.instance.info('Ctl', '本机控制端点已监听 127.0.0.1:${server.port}');
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
    try {
      final file = endpointFile;
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map && raw['pid'] == pid) {
          await file.delete();
        }
      }
    } on Object {
      // 忽略清理失败。
    }
  }

  Future<void> _writeEndpoint(int boundPort) async {
    final file = endpointFile;
    await file.parent.create(recursive: true);
    final endpoint = CtlEndpoint(
      protocol: ctlProtocolVersion,
      port: boundPort,
      pid: pid,
      startedAt: startedAt,
      token: token,
      appVersion: appVersion,
    );
    final tmp = File(p.join(file.parent.path, 'endpoint.json.tmp'));
    await tmp.writeAsString(jsonEncode(endpoint.toJson()), flush: true);
    await tmp.rename(file.path);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', <String>['600', file.path]);
      } on Object {
        // 权限收紧失败不阻断端点启动。
      }
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      if (!ctlIsLoopbackHost(request.headers.value(HttpHeaders.hostHeader))) {
        _writeJson(
          response,
          HttpStatus.forbidden,
          ctlErrorEnvelope(CtlErrorCodes.hostForbidden, 'Host 不被允许'),
        );
        return;
      }
      final path = request.uri.path;
      if (request.method == 'GET' && path == ctlHealthPath) {
        _writeJson(
          response,
          HttpStatus.ok,
          ctlOkEnvelope(<String, Object?>{
            'service': ctlServiceName,
            'protocol': ctlProtocolVersion,
            'pid': pid,
            'startedAt': startedAt.toIso8601String(),
            'appVersion': appVersion,
          }),
        );
        return;
      }
      final protocol = request.headers.value(ctlProtocolHeader);
      if (protocol != '$ctlProtocolVersion') {
        _writeJson(
          response,
          HttpStatus.badRequest,
          ctlErrorEnvelope(
            CtlErrorCodes.protocolMismatch,
            '协议版本不一致，请升级 lgctl 与主程序到同一版本',
          ),
        );
        return;
      }
      final auth = request.headers.value(ctlAuthorizationHeader);
      final provided = auth != null && auth.startsWith('Bearer ')
          ? auth.substring(7)
          : null;
      if (provided == null || provided.isEmpty) {
        _writeJson(
          response,
          HttpStatus.unauthorized,
          ctlErrorEnvelope(CtlErrorCodes.authRequired, '缺少控制令牌'),
        );
        return;
      }
      if (!ctlConstantTimeEquals(provided, token)) {
        _writeJson(
          response,
          HttpStatus.unauthorized,
          ctlErrorEnvelope(CtlErrorCodes.authInvalid, '控制令牌无效'),
        );
        return;
      }
      if (request.method == 'GET' && path == ctlCatalogPath) {
        _writeJson(
          response,
          HttpStatus.ok,
          ctlOkEnvelope(<String, Object?>{
            'protocol': ctlProtocolVersion,
            'commands': <Object?>[
              for (final d in registry.descriptors()) d.toJson(),
            ],
            'offlineCommands': kCtlOfflineCommands,
          }),
        );
        return;
      }
      if (request.method == 'POST' && path == ctlInvokePath) {
        await _handleInvoke(request, response);
        return;
      }
      _writeJson(
        response,
        HttpStatus.notFound,
        ctlErrorEnvelope(CtlErrorCodes.notFound, '接口不存在'),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Ctl',
        '处理控制请求失败',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        _writeJson(
          response,
          HttpStatus.internalServerError,
          ctlErrorEnvelope(CtlErrorCodes.internal, '内部错误'),
        );
      } on Object {
        // 连接可能已断开。
      }
    } finally {
      try {
        await response.close();
      } on Object {
        // 连接可能已断开。
      }
    }
  }

  Future<void> _handleInvoke(HttpRequest request, HttpResponse response) async {
    final started = DateTime.now();
    var commandName = '';
    CtlCommandDescriptor? descriptor;
    Map<String, Object?> args = const <String, Object?>{};
    var confirmed = false;
    var force = false;
    var dryRun = false;
    String? grantToken;
    try {
      final bytes = <int>[];
      await for (final chunk in request) {
        bytes.addAll(chunk);
        if (bytes.length > ctlMaxRequestBytes) {
          throw const CtlException(CtlErrorCodes.tooLarge, '请求体超过上限');
        }
      }
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) {
        throw const CtlException(CtlErrorCodes.badRequest, '请求体必须是 JSON 对象');
      }
      final map = decoded.cast<String, Object?>();
      final rawCommand = map['command'];
      commandName = rawCommand is String ? rawCommand : '';
      descriptor = registry.descriptorOf(commandName);
      final rawArgs = map['args'];
      args = rawArgs is Map
          ? rawArgs.cast<String, Object?>()
          : <String, Object?>{};
      confirmed = map['confirmed'] == true;
      force = map['force'] == true;
      dryRun = map['dryRun'] == true;
      grantToken = map['grant'] is String ? map['grant']! as String : null;
      final data = await registry.execute(
        name: commandName,
        args: args,
        confirmed: confirmed,
        force: force,
        dryRun: dryRun,
        dataDirectory: dataDirectory,
        vaultUnlocked: isVaultUnlocked(),
        accountLoggedIn: isAccountLoggedIn(),
        grantToken: grantToken,
      );
      await _audit(
        descriptor: descriptor,
        command: commandName,
        args: args,
        ok: true,
        code: '',
        started: started,
      );
      _writeJson(response, HttpStatus.ok, ctlOkEnvelope(data));
    } on CtlException catch (error) {
      await _auditSafe(
        descriptor: descriptor,
        command: commandName,
        args: args,
        ok: false,
        code: error.code,
        started: started,
      );
      _writeJson(
        response,
        _statusFor(error.code),
        ctlErrorEnvelope(error.code, error.message, hint: error.hint),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'Ctl',
        '处理调用失败 $commandName',
        error: error,
        stackTrace: stackTrace,
      );
      await _auditSafe(
        descriptor: descriptor,
        command: commandName,
        args: args,
        ok: false,
        code: CtlErrorCodes.internal,
        started: started,
      );
      _writeJson(
        response,
        HttpStatus.internalServerError,
        ctlErrorEnvelope(CtlErrorCodes.internal, '内部错误'),
      );
    }
  }

  Future<void> _audit({
    required CtlCommandDescriptor? descriptor,
    required String command,
    required Map<String, Object?> args,
    required bool ok,
    required String code,
    required DateTime started,
  }) async {
    final entry = <String, Object?>{
      'ts': DateTime.now().toIso8601String(),
      'source': 'cli',
      'command': command,
      'risk': descriptor?.risk.wireName ?? 'unknown',
      'ok': ok,
      if (code.isNotEmpty) 'code': code,
      'durationMs': DateTime.now().difference(started).inMilliseconds,
      'args': _redactArgs(descriptor, args),
    };
    try {
      final file = auditFile;
      await file.parent.create(recursive: true);
      await file.writeAsString(
        '${jsonEncode(entry)}\n',
        mode: FileMode.append,
        flush: true,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Ctl',
        '审计写入失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (ok && descriptor?.risk == CtlRisk.destructive) {
        throw const CtlException(CtlErrorCodes.internal, '审计写入失败，高危操作按失败处理');
      }
    }
  }

  Future<void> _auditSafe({
    required CtlCommandDescriptor? descriptor,
    required String command,
    required Map<String, Object?> args,
    required bool ok,
    required String code,
    required DateTime started,
  }) async {
    try {
      await _audit(
        descriptor: descriptor,
        command: command,
        args: args,
        ok: ok,
        code: code,
        started: started,
      );
    } on Object {
      // 错误路径不再二次抛错。
    }
  }

  Map<String, Object?> _redactArgs(
    CtlCommandDescriptor? descriptor,
    Map<String, Object?> args,
  ) {
    final propertiesRaw = descriptor?.params['properties'];
    final properties = propertiesRaw is Map
        ? propertiesRaw.cast<String, Object?>()
        : const <String, Object?>{};
    final result = <String, Object?>{};
    for (final entry in args.entries) {
      final prop = properties[entry.key];
      final secret = prop is Map && prop['secret'] == true;
      result[entry.key] = secret ? '***' : entry.value;
    }
    return result;
  }

  int _statusFor(String code) {
    if (code == CtlErrorCodes.authRequired ||
        code == CtlErrorCodes.authInvalid) {
      return HttpStatus.unauthorized;
    }
    if (code == CtlErrorCodes.hostForbidden) {
      return HttpStatus.forbidden;
    }
    if (code == CtlErrorCodes.tooLarge) {
      return HttpStatus.requestEntityTooLarge;
    }
    if (code == CtlErrorCodes.notFound) {
      return HttpStatus.notFound;
    }
    if (code == CtlErrorCodes.conflict) {
      return HttpStatus.conflict;
    }
    if (code == CtlErrorCodes.vaultLocked) {
      return 423;
    }
    if (code == CtlErrorCodes.badRequest ||
        code == CtlErrorCodes.protocolMismatch ||
        code == CtlErrorCodes.invalidArgs ||
        code == CtlErrorCodes.unknownCommand ||
        code == CtlErrorCodes.confirmationRequired) {
      return HttpStatus.badRequest;
    }
    return HttpStatus.internalServerError;
  }

  void _writeJson(
    HttpResponse response,
    int status,
    Map<String, Object?> payload,
  ) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(payload));
  }
}
