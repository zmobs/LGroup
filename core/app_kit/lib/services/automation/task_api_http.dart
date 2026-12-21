import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:dobuilder_task_core/dobuilder_task_core.dart';

import 'task_api_context.dart';
import 'url_policy.dart';

/// `app.http.get` 的实现：主机白名单、SSRF 校验、请求头与响应体积限制。
class TaskApiHttpHandler {
  TaskApiHttpHandler(this.context);

  final TaskApiContext context;

  static const Set<String> _blockedRequestHeaders = <String>{
    'host',
    'content-length',
    'transfer-encoding',
    'connection',
    'cookie',
    'authorization',
    'proxy-authorization',
  };

  static final RegExp _headerNamePattern = RegExp(r'^[a-z0-9_.-]+$');

  Future<Object?> get(Map<String, Object?> args) async {
    context.requireCapability(TaskCapability.http);
    final urlText = TaskApiContext.requireString(
      args['url'],
      field: 'url',
      maxLength: context.urlPolicy.maxUrlLength,
    );
    final uri = Uri.tryParse(urlText);
    if (uri == null) {
      throw const TaskApiException('invalid_argument', 'URL 无法解析');
    }
    final denied = context.urlPolicy.validate(uri);
    if (denied != null) {
      throw TaskApiException('url_denied', denied);
    }
    await _ensurePublicHost(uri.host);

    final headers = _parseHeaders(args['headers']);
    final request = http.Request('GET', uri)
      // 重定向可能把请求带到未校验的主机；这里一律不自动跟随。
      ..followRedirects = false;
    request.headers.addAll(headers);

    final http.StreamedResponse response;
    try {
      response = await context.client
          .send(request)
          .timeout(context.requestTimeout);
    } on TimeoutException {
      throw const TaskApiException('timeout', '请求超时');
    } on http.ClientException catch (error) {
      throw TaskApiException('http_error', error.message);
    } on SocketException catch (error) {
      throw TaskApiException('http_error', error.message);
    }

    if (response.statusCode >= 300 && response.statusCode < 400) {
      throw const TaskApiException('redirect_denied', '不允许自动重定向，请直接填写最终地址');
    }

    final contentType = response.headers['content-type'] ?? '';
    if (!_isTextContent(contentType)) {
      throw TaskApiException(
        'unsupported_content_type',
        '只支持文本响应，实际是：$contentType',
      );
    }

    final Uint8List bodyBytes;
    try {
      bodyBytes = await _readBody(
        response.stream,
        context.maxResponseBytes,
      ).timeout(context.requestTimeout);
    } on TimeoutException {
      throw const TaskApiException('timeout', '读取响应超时');
    }

    return <String, Object?>{
      'status': response.statusCode,
      'headers': <String, String>{
        for (final entry in response.headers.entries)
          if (entry.key.toLowerCase() != 'set-cookie') entry.key: entry.value,
      },
      'body': utf8.decode(bodyBytes, allowMalformed: true),
    };
  }

  Future<Uint8List> _readBody(Stream<List<int>> stream, int limit) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (builder.length + chunk.length > limit) {
        throw TaskApiException(
          'response_too_large',
          '响应超过 ${limit ~/ 1024} KiB 上限',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<void> _ensurePublicHost(String host) async {
    if (UrlPolicy.isBlockedHostname(host)) {
      throw const TaskApiException('private_address', '不允许访问本机地址');
    }
    final literal = InternetAddress.tryParse(host);
    if (literal != null) {
      if (UrlPolicy.isPrivateAddress(literal)) {
        throw const TaskApiException('private_address', '不允许访问内网或回环地址');
      }
      return;
    }
    List<InternetAddress> addresses;
    try {
      addresses = await context.resolver(host);
    } catch (_) {
      throw TaskApiException('dns_error', '无法解析主机：$host');
    }
    if (addresses.isEmpty) {
      throw TaskApiException('dns_error', '无法解析主机：$host');
    }
    for (final address in addresses) {
      if (UrlPolicy.isPrivateAddress(address)) {
        throw TaskApiException('private_address', '主机 $host 解析到内网或回环地址');
      }
    }
  }

  Map<String, String> _parseHeaders(Object? value) {
    if (value == null) {
      return <String, String>{};
    }
    final raw = TaskApiContext.asMap(value, field: 'headers');
    if (raw.length > context.maxHeaderCount) {
      throw TaskApiException(
        'invalid_argument',
        '请求头最多 ${context.maxHeaderCount} 个',
      );
    }
    final headers = <String, String>{};
    for (final entry in raw.entries) {
      final name = entry.key.trim().toLowerCase();
      if (!_headerNamePattern.hasMatch(name)) {
        throw TaskApiException('invalid_argument', '非法的请求头名称：${entry.key}');
      }
      if (_blockedRequestHeaders.contains(name)) {
        throw TaskApiException('invalid_argument', '不允许设置请求头：$name');
      }
      final headerValue = entry.value;
      if (headerValue is! String) {
        throw TaskApiException('invalid_argument', '请求头 $name 的值必须是字符串');
      }
      if (headerValue.length > context.maxHeaderValueLength) {
        throw TaskApiException('invalid_argument', '请求头 $name 的值过长');
      }
      if (headerValue.contains('\r') || headerValue.contains('\n')) {
        throw TaskApiException('invalid_argument', '请求头 $name 的值不能包含换行');
      }
      headers[name] = headerValue;
    }
    return headers;
  }

  static bool _isTextContent(String contentType) {
    final value = contentType.toLowerCase();
    if (value.isEmpty) {
      return true;
    }
    return value.startsWith('text/') ||
        value.contains('json') ||
        value.contains('xml') ||
        value.contains('javascript') ||
        value.contains('x-www-form-urlencoded');
  }
}
