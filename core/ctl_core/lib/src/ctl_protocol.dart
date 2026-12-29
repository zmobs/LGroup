import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// 主终端本机控制协议版本。CLI 与主程序都要带这个数字，避免版本漂移后静默解析错误。
const int ctlProtocolVersion = 1;

const String ctlServiceName = 'lgroup-primary-ctl';
const String ctlTokenPrefix = 'lgctl_';

/// 请求体上限：命令参数只应传结构化小数据，大文件走路径参数。
const int ctlMaxRequestBytes = 64 * 1024;

const Duration ctlDefaultRequestTimeout = Duration(seconds: 15);
const Duration ctlConnectTimeout = Duration(milliseconds: 800);

const String ctlHealthPath = '/v1/health';
const String ctlCatalogPath = '/v1/catalog';
const String ctlInvokePath = '/v1/invoke';

const String ctlProtocolHeader = 'X-Lgroup-Ctl';
const String ctlAuthorizationHeader = 'Authorization';

/// 命令目录里的固定功能域（与主终端一级导航对齐，另加调试与界面辅助域）。
const List<String> kCtlDomains = <String>[
  'debug',
  'reminders',
  'diary',
  'tasks',
  'backup',
  'settings',
  'projects',
  'library',
  'apps',
  'plugins',
  'vision',
  'ui',
  'vault',
  'terminals',
  'chat',
  'rooms',
  'brain',
  'hub',
];

/// 不需要主程序运行、由 CLI 直接读数据目录完成的命令名。
const List<String> kCtlOfflineCommands = <String>[
  'logs',
  'audit',
  'version',
  'help',
];

/// 退出码（沿用既有 CLI 的 0/1/2/3/4/64 约定，并补一个前置条件码）。
const int ctlExitOk = 0;
const int ctlExitFailure = 1;
const int ctlExitNotRunning = 2;
const int ctlExitAuth = 3;
const int ctlExitConfirmation = 4;
const int ctlExitPrecondition = 5;
const int ctlExitUsage = 64;

/// 稳定错误码。
abstract final class CtlErrorCodes {
  static const String badRequest = 'bad_request';
  static const String badResponse = 'bad_response';
  static const String protocolMismatch = 'protocol_mismatch';
  static const String authRequired = 'auth_required';
  static const String authInvalid = 'auth_invalid';
  static const String hostForbidden = 'host_forbidden';
  static const String tooLarge = 'too_large';
  static const String unknownCommand = 'unknown_command';
  static const String invalidArgs = 'invalid_args';
  static const String confirmationRequired = 'confirmation_required';
  static const String notReady = 'not_ready';
  static const String vaultLocked = 'vault_locked';
  static const String accountRequired = 'account_required';
  static const String notFound = 'not_found';
  static const String conflict = 'conflict';
  static const String unsupported = 'unsupported';
  static const String internal = 'internal';
  static const String appNotRunning = 'app_not_running';
  static const String usage = 'usage';
  static const String grantRequired = 'grant_required';
  static const String grantInvalid = 'grant_invalid';
  static const String grantExpired = 'grant_expired';
  static const String grantRevoked = 'grant_revoked';
  static const String grantScopeDenied = 'grant_scope_denied';
}

enum CtlRisk { read, write, destructive }

extension CtlRiskLabel on CtlRisk {
  String get wireName => switch (this) {
    CtlRisk.read => 'read',
    CtlRisk.write => 'write',
    CtlRisk.destructive => 'destructive',
  };

  String get label => switch (this) {
    CtlRisk.read => '只读',
    CtlRisk.write => '写入（需 --yes）',
    CtlRisk.destructive => '高危（需 --yes --force）',
  };

  static CtlRisk parse(String value) => switch (value) {
    'read' => CtlRisk.read,
    'write' => CtlRisk.write,
    'destructive' => CtlRisk.destructive,
    _ => throw CtlException(CtlErrorCodes.badResponse, '未知的风险级别：$value'),
  };
}

class CtlException implements Exception {
  const CtlException(this.code, this.message, {this.hint});

  final String code;
  final String message;
  final String? hint;

  @override
  String toString() => message;
}

/// 本机控制端点文件与审计日志的位置。
File ctlEndpointFileForDataDirectory(Directory dataDirectory) {
  return File(p.join(dataDirectory.path, 'ctl', 'endpoint.json'));
}

File ctlAuditFileForDataDirectory(Directory dataDirectory) {
  return File(p.join(dataDirectory.path, 'ctl', 'audit.log'));
}

String generateCtlToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(24, (_) => random.nextInt(256));
  final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0'));
  return '$ctlTokenPrefix${hex.join()}';
}

/// 常量时间比较，避免按字符提前返回。
bool ctlConstantTimeEquals(String a, String b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var index = 0; index < a.length; index++) {
    diff |= a.codeUnitAt(index) ^ b.codeUnitAt(index);
  }
  return diff == 0;
}

bool ctlIsLoopbackHost(String? hostHeader) {
  if (hostHeader == null || hostHeader.trim().isEmpty) {
    return false;
  }
  final host = hostHeader.trim().toLowerCase();
  final withoutPort = host.startsWith('[')
      ? (host.indexOf(']') >= 0
            ? host.substring(0, host.indexOf(']') + 1)
            : host)
      : host.split(':').first;
  return withoutPort == '127.0.0.1' ||
      withoutPort == 'localhost' ||
      withoutPort == '[::1]';
}

bool ctlIsLoopbackAddress(InternetAddress address) {
  return address.isLoopback;
}

Map<String, Object?> ctlOkEnvelope(Object? data) {
  return <String, Object?>{'ok': true, 'data': data};
}

Map<String, Object?> ctlErrorEnvelope(
  String code,
  String message, {
  String? hint,
}) {
  return <String, Object?>{
    'ok': false,
    'error': <String, Object?>{
      'code': code,
      'message': message,
      if (hint != null && hint.isNotEmpty) 'hint': hint,
    },
  };
}

int ctlExitCodeForError(String code) {
  return switch (code) {
    CtlErrorCodes.usage ||
    CtlErrorCodes.invalidArgs ||
    CtlErrorCodes.unknownCommand ||
    CtlErrorCodes.badRequest => ctlExitUsage,
    CtlErrorCodes.authRequired ||
    CtlErrorCodes.authInvalid ||
    CtlErrorCodes.protocolMismatch ||
    CtlErrorCodes.grantRequired ||
    CtlErrorCodes.grantInvalid ||
    CtlErrorCodes.grantExpired ||
    CtlErrorCodes.grantRevoked ||
    CtlErrorCodes.grantScopeDenied => ctlExitAuth,
    CtlErrorCodes.appNotRunning ||
    CtlErrorCodes.badResponse => ctlExitNotRunning,
    CtlErrorCodes.confirmationRequired => ctlExitConfirmation,
    CtlErrorCodes.vaultLocked ||
    CtlErrorCodes.accountRequired ||
    CtlErrorCodes.notReady => ctlExitPrecondition,
    _ => ctlExitFailure,
  };
}

class CtlCommandDescriptor {
  const CtlCommandDescriptor({
    required this.name,
    required this.domain,
    required this.action,
    required this.summary,
    required this.params,
    required this.risk,
    this.requiresUnlock = false,
    this.requiresAccount = false,
    this.requiresVaultGrant = false,
    this.supportsDryRun = false,
    this.since,
  });

  final String name;
  final String domain;
  final String action;
  final String summary;
  final Map<String, Object?> params;
  final CtlRisk risk;
  final bool requiresUnlock;
  final bool requiresAccount;
  final bool requiresVaultGrant;
  final bool supportsDryRun;
  final String? since;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      'domain': domain,
      'action': action,
      'summary': summary,
      'params': params,
      'risk': risk.wireName,
      'requiresUnlock': requiresUnlock,
      'requiresAccount': requiresAccount,
      'requiresVaultGrant': requiresVaultGrant,
      'supportsDryRun': supportsDryRun,
      if (since != null) 'since': since,
    };
  }

  factory CtlCommandDescriptor.fromJson(Map<String, Object?> json) {
    final name = json['name'];
    final summary = json['summary'];
    final params = json['params'];
    final risk = json['risk'];
    if (name is! String || summary is! String || risk is! String) {
      throw const CtlException(CtlErrorCodes.badResponse, '命令描述符缺少必填字段');
    }
    final dot = name.indexOf('.');
    if (dot <= 0 || dot == name.length - 1) {
      throw CtlException(CtlErrorCodes.badResponse, '命令名格式不正确：$name');
    }
    return CtlCommandDescriptor(
      name: name,
      domain: name.substring(0, dot),
      action: name.substring(dot + 1),
      summary: summary,
      params: params is Map
          ? params.cast<String, Object?>()
          : <String, Object?>{},
      risk: CtlRiskLabel.parse(risk),
      requiresUnlock: json['requiresUnlock'] == true,
      requiresAccount: json['requiresAccount'] == true,
      requiresVaultGrant: json['requiresVaultGrant'] == true,
      supportsDryRun: json['supportsDryRun'] == true,
      since: json['since'] is String ? json['since']! as String : null,
    );
  }
}

/// 端点文件：`<数据目录>/ctl/endpoint.json`。
class CtlEndpoint {
  const CtlEndpoint({
    required this.protocol,
    required this.port,
    required this.pid,
    required this.startedAt,
    required this.token,
    this.appVersion,
  });

  final int protocol;
  final int port;
  final int pid;
  final DateTime startedAt;
  final String token;
  final String? appVersion;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'protocol': protocol,
      'port': port,
      'pid': pid,
      'startedAt': startedAt.toIso8601String(),
      'token': token,
      if (appVersion != null) 'appVersion': appVersion,
    };
  }

  static Future<CtlEndpoint> read(File file) async {
    if (!await file.exists()) {
      throw const CtlException(
        CtlErrorCodes.appNotRunning,
        '没有找到 LGroup 本机控制端点：主程序未运行或尚未完成启动',
        hint: '先启动 LGroup 主程序；离线命令可用：lgctl logs / lgctl audit',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on Object {
      throw const CtlException(CtlErrorCodes.protocolMismatch, '本机控制端点文件损坏');
    }
    if (decoded is! Map) {
      throw const CtlException(
        CtlErrorCodes.protocolMismatch,
        '本机控制端点文件不是 JSON 对象',
      );
    }
    final map = decoded.cast<String, Object?>();
    final protocol = map['protocol'];
    final port = map['port'];
    final pid = map['pid'];
    final token = map['token'];
    if (protocol is! int || protocol != ctlProtocolVersion) {
      throw const CtlException(
        CtlErrorCodes.protocolMismatch,
        '主程序与 lgctl 协议版本不一致，请升级到同一版本',
      );
    }
    if (port is! int || port < 1 || port > 65535) {
      throw const CtlException(CtlErrorCodes.protocolMismatch, '本机控制端点端口无效');
    }
    if (token is! String || token.trim().isEmpty) {
      throw const CtlException(CtlErrorCodes.protocolMismatch, '本机控制端点缺少令牌');
    }
    return CtlEndpoint(
      protocol: protocol,
      port: port,
      pid: pid is int ? pid : 0,
      startedAt:
          DateTime.tryParse('${map['startedAt'] ?? ''}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      token: token,
      appVersion: map['appVersion'] is String
          ? map['appVersion']! as String
          : null,
    );
  }
}
