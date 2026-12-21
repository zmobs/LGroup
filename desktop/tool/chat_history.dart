import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// 对话记录本地查询 CLI —— 仅供主终端本机使用。
///
/// 直接读主终端本地的 `chat/credentials.json`（与客户端同一份凭据），用主终端
/// 身份调用服务端的只读查询接口。服务端会二次校验调用者必须是当前 owner，
/// 分身/其他终端即使有自己的凭据也查不到。
///
/// 用法（在项目根目录执行）：
///   dart run tool/chat_history.dart                       # 最近 30 条
///   dart run tool/chat_history.dart --limit 100           # 最近 100 条
///   dart run tool/chat_history.dart --q 派发               # 关键词过滤
///   dart run tool/chat_history.dart --topic TOPIC_ID      # 只看某个协作主题
///   dart run tool/chat_history.dart --json                # 输出原始 JSON
///   dart run tool/chat_history.dart --data-dir D:\DQQ\DoBuilderData
///
/// 数据目录默认从 %APPDATA%/DoBuilder/config.json 的 dataDirectory 读取，
/// 与桌面客户端保持一致；找不到时用默认目录 %APPDATA%/DoBuilder/data。
///
/// 注意：Windows DPAPI 密文只能由写入它的同一个 Windows 用户解密，因此本脚本
/// 必须在主终端本机、以同一用户身份运行。

const _dpapiPrefix = 'dpapi:v1:';
final List<int> _entropy = utf8.encode('DoBuilder/secret/v1');

Future<void> main(List<String> args) async {
  if (!Platform.isWindows) {
    _fail('本工具仅支持 Windows 主终端（凭据使用 DPAPI 保护）。');
  }
  final parsed = _parseArgs(args);
  if (parsed.help) {
    _printUsage();
    return;
  }

  final dataDir = parsed.dataDir.isNotEmpty
      ? Directory(parsed.dataDir)
      : Directory(_resolveDataDir());
  final credFile = File(
    '${dataDir.path}${Platform.pathSeparator}chat'
    '${Platform.pathSeparator}credentials.json',
  );
  if (!credFile.existsSync()) {
    _fail(
      '找不到主终端凭据：$credFile\n'
      '请确认 --data-dir 指向客户端正在使用的数据目录。',
    );
  }

  final Map<String, dynamic> map;
  try {
    map = jsonDecode(credFile.readAsStringSync()) as Map<String, dynamic>;
  } catch (error) {
    _fail('凭据文件解析失败：$error');
  }
  final tokenRaw = map['token'];
  final terminalId = map['terminalId'] as String? ?? '';
  final serverUrl =
      (parsed.serverUrl.isNotEmpty
              ? parsed.serverUrl
              : (map['serverUrl'] as String? ?? ''))
          .replaceAll(RegExp(r'/+$'), '');
  final room = parsed.room.isNotEmpty
      ? parsed.room
      : (map['room'] as String? ?? 'lobby');
  if (tokenRaw is! String || terminalId.isEmpty || serverUrl.isEmpty) {
    _fail('凭据文件缺少 token / terminalId / serverUrl，请在主终端重新配对。');
  }
  final token = _unprotect(tokenRaw);

  final params = <String, String>{'room': room, 'limit': '${parsed.limit}'};
  if (parsed.query.isNotEmpty) params['q'] = parsed.query;
  if (parsed.topic.isNotEmpty) params['topic'] = parsed.topic;
  final uri = Uri.parse('$serverUrl/api/history')
      .replace(queryParameters: params);

  final data = await _httpGet(uri, terminalId, token);
  if (parsed.json) {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(data));
    return;
  }
  _render(data, room: room, query: parsed.query, topic: parsed.topic);
}

_CliArgs _parseArgs(List<String> args) {
  final result = _CliArgs();
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--') && arg.contains('=')) {
      final at = arg.indexOf('=');
      _apply(result, arg.substring(0, at), arg.substring(at + 1));
      continue;
    }
    switch (arg) {
      case '--help':
      case '-h':
        result.help = true;
      case '--json':
        result.json = true;
      case '--data-dir':
      case '--server-url':
      case '--room':
      case '--limit':
      case '--q':
      case '--topic':
        if (i + 1 >= args.length) _fail('参数 $arg 缺少值');
        _apply(result, arg, args[++i]);
      default:
        _fail('未知参数：$arg（用 --help 查看用法）');
    }
  }
  return result;
}

void _apply(_CliArgs result, String key, String value) {
  switch (key) {
    case '--data-dir':
      result.dataDir = value;
    case '--server-url':
      result.serverUrl = value;
    case '--room':
      result.room = value;
    case '--limit':
      result.limit = int.tryParse(value) ?? 30;
    case '--q':
      result.query = value;
    case '--topic':
      result.topic = value;
    default:
      _fail('未知参数：$key（用 --help 查看用法）');
  }
}

void _printUsage() {
  stdout.writeln('''
DoBuilder 对话记录查询（仅主终端本机）

用法：dart run tool/chat_history.dart [选项]

选项：
  --data-dir DIR     客户端数据目录（默认读 %APPDATA%/DoBuilder/config.json）
  --server-url URL   服务端地址（默认用凭据里的 serverUrl）
  --room ROOM        房间名（默认 lobby）
  --limit N          返回条数，1-200（默认 30）
  --q 关键词          只含该关键词的消息
  --topic ID         只看某个协作主题
  --json             输出原始 JSON
  -h, --help         显示本帮助

示例：
  dart run tool/chat_history.dart --limit 50
  dart run tool/chat_history.dart --q 派发 --limit 100
  dart run tool/chat_history.dart --json > history.json
''');
}

String _resolveDataDir() {
  final appData = Platform.environment['APPDATA'];
  if (appData != null && appData.isNotEmpty) {
    final config = File(
      '$appData${Platform.pathSeparator}DoBuilder'
      '${Platform.pathSeparator}config.json',
    );
    if (config.existsSync()) {
      try {
        final map =
            jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
        final configured = map['dataDirectory'] as String?;
        if (configured != null && configured.isNotEmpty) return configured;
      } catch (_) {
        // 配置损坏时退回默认目录，交由后续凭据检查给出明确提示。
      }
    }
    return '$appData${Platform.pathSeparator}DoBuilder${Platform.pathSeparator}data';
  }
  return '${Platform.environment['USERPROFILE'] ?? '.'}'
      '${Platform.pathSeparator}.do_builder';
}

/// 与 lib/core/secret_protector.dart 完全一致的 DPAPI 解密（entropy 相同）。
String _unprotect(String value) {
  if (!value.startsWith(_dpapiPrefix)) return value;
  final encoded = value.substring(_dpapiPrefix.length);
  final Uint8List encrypted;
  try {
    encrypted = Uint8List.fromList(base64.decode(encoded));
  } on FormatException catch (error) {
    _fail('凭据密文格式无效：$error');
  }
  final entropyPtr = calloc<Uint8>(_entropy.length);
  final dataPtr = calloc<Uint8>(encrypted.length);
  final input = calloc<CRYPT_INTEGER_BLOB>();
  final entropy = calloc<CRYPT_INTEGER_BLOB>();
  final output = calloc<CRYPT_INTEGER_BLOB>();
  try {
    entropyPtr.asTypedList(_entropy.length).setAll(0, _entropy);
    dataPtr.asTypedList(encrypted.length).setAll(0, encrypted);
    input.ref.cbData = encrypted.length;
    input.ref.pbData = dataPtr;
    entropy.ref.cbData = _entropy.length;
    entropy.ref.pbData = entropyPtr;
    final ok = CryptUnprotectData(
      input,
      nullptr,
      entropy,
      nullptr,
      nullptr,
      0x1, // CRYPT_UI_FORBIDDEN
      output,
    );
    if (ok == 0) {
      _fail('DPAPI 解密失败：请用写入凭据的同一 Windows 用户运行本脚本');
    }
    return utf8.decode(output.ref.pbData.asTypedList(output.ref.cbData));
  } finally {
    if (output.ref.pbData != nullptr) {
      LocalFree(output.ref.pbData.cast());
    }
    calloc.free(output);
    calloc.free(entropy);
    calloc.free(input);
    calloc.free(dataPtr);
    calloc.free(entropyPtr);
  }
}

Future<Map<String, dynamic>> _httpGet(
  Uri uri,
  String terminalId,
  String token,
) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(uri);
    request.headers.set('x-terminal-id', terminalId);
    request.headers.set('x-terminal-token', token);
    final response = await request.close().timeout(const Duration(seconds: 30));
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != 200) {
      _fail('服务端返回 ${response.statusCode}：$body');
    }
    return jsonDecode(body) as Map<String, dynamic>;
  } on TimeoutException {
    _fail('请求超时，请检查服务端地址与网络');
  } on SocketException catch (error) {
    _fail('网络连接失败：$error');
  } finally {
    client.close();
  }
}

void _render(
  Map<String, dynamic> data, {
  required String room,
  required String query,
  required String topic,
}) {
  final messages = (data['messages'] as List<dynamic>? ?? [])
      .whereType<Map<String, dynamic>>()
      .toList();
  final hasMore = data['hasMore'] == true;
  final buffer = StringBuffer()
    ..writeln(
      '房间：$room'
      '${query.isNotEmpty ? '  关键词：$query' : ''}'
      '${topic.isNotEmpty ? '  主题：$topic' : ''}',
    )
    ..writeln(
      '共 ${messages.length} 条'
      '${hasMore ? '（还有更早的，调大 --limit）' : ''}',
    )
    ..writeln('─' * 72);
  for (final msg in messages) {
    final from = msg['from'] as Map<String, dynamic>? ?? {};
    final name = from['name'] as String? ?? '?';
    final text = (msg['text'] as String? ?? '').replaceAll('\n', ' ');
    final kind = msg['kind'] as String? ?? 'text';
    final ts = msg['createdAt'];
    final time = ts is int
        ? DateTime.fromMillisecondsSinceEpoch(ts)
              .toIso8601String()
              .substring(0, 19)
        : '?';
    final tag = kind == 'text' ? '' : '[$kind] ';
    final short = text.length > 160 ? '${text.substring(0, 160)}…' : text;
    buffer.writeln('$time  $name: $tag$short');
  }
  stdout.writeln(buffer.toString());
}

Never _fail(String message) {
  stderr.writeln('错误：$message');
  exit(1);
}

class _CliArgs {
  String dataDir = '';
  String serverUrl = '';
  String room = '';
  int limit = 30;
  String query = '';
  String topic = '';
  bool json = false;
  bool help = false;
}
