import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'plugin_script_runtime.dart';

/// 插件脚本单次响应最多读取的字节数。
const int kPluginHttpMaxBytes = 2 * 1024 * 1024;

/// 宿主默认的网络出口：只做 GET，限制超时与响应大小。
///
/// 白名单、私网拦截由 `PluginPermissionPolicy` 在调用这里之前完成；本函数不再
/// 判断 URL，避免两处策略漂移。端口跟随 URL，默认 80/443。
Future<PluginHttpResponse> fetchPluginHttp(
  Uri uri,
  Map<String, String> headers,
  Duration timeout, {
  http.Client? client,
}) async {
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final request = http.Request('GET', uri)
      // 重定向可能把请求带到未校验的主机或私网地址；这里一律不跟随。
      ..followRedirects = false
      ..headers.addAll(headers);
    final streamed = await httpClient.send(request).timeout(timeout);
    if (streamed.statusCode >= 300 && streamed.statusCode < 400) {
      throw StateError('插件网络请求不允许重定向（HTTP ${streamed.statusCode}）');
    }
    final bytes = await _readLimited(
      streamed.stream,
      kPluginHttpMaxBytes,
    ).timeout(timeout);
    final responseHeaders = <String, String>{};
    for (final entry in streamed.headers.entries) {
      if (responseHeaders.length >= 50) {
        break;
      }
      responseHeaders[entry.key] = entry.value;
    }
    final String body;
    try {
      body = utf8.decode(bytes);
    } on FormatException {
      // 插件网络只提供文本响应；二进制内容以前会被 allowMalformed 静默替换成
      // U+FFFD，这里改为明确失败，避免插件拿到被破坏的数据。
      throw StateError('响应不是 UTF-8 文本，插件网络只支持文本响应');
    }
    return PluginHttpResponse(
      statusCode: streamed.statusCode,
      headers: responseHeaders,
      body: body,
    );
  } finally {
    if (ownsClient) {
      httpClient.close();
    }
  }
}

/// 宿主默认的 POST 网络出口；与 GET 共用超时、响应上限与不跟随重定向策略。
Future<PluginHttpResponse> fetchPluginHttpPost(
  Uri uri,
  Map<String, String> headers,
  String body,
  Duration timeout, {
  http.Client? client,
}) async {
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..headers.addAll(headers)
      ..body = body;
    final streamed = await httpClient.send(request).timeout(timeout);
    if (streamed.statusCode >= 300 && streamed.statusCode < 400) {
      throw StateError(
        '插件网络请求不允许重定向（HTTP ${streamed.statusCode}）',
      );
    }
    final bytes = await _readLimited(
      streamed.stream,
      kPluginHttpMaxBytes,
    ).timeout(timeout);
    final responseHeaders = <String, String>{};
    for (final entry in streamed.headers.entries) {
      if (responseHeaders.length >= 50) {
        break;
      }
      responseHeaders[entry.key] = entry.value;
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw StateError('响应不是 UTF-8 文本，插件网络只支持文本响应');
    }
    return PluginHttpResponse(
      statusCode: streamed.statusCode,
      headers: responseHeaders,
      body: text,
    );
  } finally {
    if (ownsClient) {
      httpClient.close();
    }
  }
}

Future<List<int>> _readLimited(Stream<List<int>> stream, int maxBytes) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (builder.length + chunk.length > maxBytes) {
      throw StateError('响应超过 ${maxBytes ~/ 1024} KiB 上限');
    }
    builder.add(chunk);
  }
  return builder.takeBytes();
}
