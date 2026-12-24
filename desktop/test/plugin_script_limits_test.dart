import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_script_runtime.dart';

final class _NoopHostDispatcher implements PluginActionDispatcher {
  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    return const PluginActionResult();
  }
}

PluginScriptConfig _config({
  Duration timeout = const Duration(seconds: 10),
  Duration httpTimeout = const Duration(seconds: 15),
}) {
  return PluginScriptConfig(
    pluginId: 'com.dobuilder.limits',
    source: '',
    hostActions: const <String>{},
    permissions: const <String>{'network'},
    dataDirectory: Directory.systemTemp,
    hostDispatcher: _NoopHostDispatcher(),
    timeout: timeout,
    httpTimeout: httpTimeout,
  );
}

void main() {
  group('脚本动作与网络超时归一化', () {
    test('默认 HTTP 超时小于动作超时', () {
      final config = PluginScriptConfig(
        pluginId: 'com.dobuilder.limits',
        source: '',
        hostActions: const <String>{},
        permissions: const <String>{'network'},
        dataDirectory: Directory.systemTemp,
        hostDispatcher: _NoopHostDispatcher(),
      );
      expect(config.httpTimeout, kPluginScriptHttpTimeoutMax);
      expect(config.httpTimeout, lessThan(config.timeout));
      expect(config.effectiveHttpTimeout, const Duration(seconds: 8));
    });

    test('宿主配置 15s 被夹到 8s，不再和动作超时打架', () {
      final config = _config(
        timeout: const Duration(seconds: 10),
        httpTimeout: const Duration(seconds: 15),
      );
      expect(config.effectiveHttpTimeout, const Duration(seconds: 8));
      expect(config.effectiveHttpTimeout, lessThan(config.timeout));
    });

    test('更小的自定义 HTTP 超时保留', () {
      final config = _config(
        timeout: const Duration(seconds: 10),
        httpTimeout: const Duration(seconds: 5),
      );
      expect(config.effectiveHttpTimeout, const Duration(seconds: 5));
    });

    test('动作超时比 8s 更小时以动作超时为准', () {
      final config = _config(
        timeout: const Duration(seconds: 4),
        httpTimeout: const Duration(seconds: 8),
      );
      expect(config.effectiveHttpTimeout, const Duration(seconds: 4));
    });
  });

  group('header 校验', () {
    test('正常 header 通过', () {
      final headers = parsePluginScriptHeaders(<String, Object?>{
        'Content-Type': 'application/json',
        'X-Trace': 'a\tb',
      });
      expect(headers, <String, String>{
        'Content-Type': 'application/json',
        'X-Trace': 'a\tb',
      });
    });

    test('CRLF 注入被拒绝', () {
      expect(
        () => parsePluginScriptHeaders(<String, Object?>{
          'X-Test': 'a\r\nHost: evil',
        }),
        throwsFormatException,
      );
    });

    test('header 名称含非法 token 字符被拒绝', () {
      expect(
        () => parsePluginScriptHeaders(<String, Object?>{'X Test': 'ok'}),
        throwsFormatException,
      );
      expect(
        () => parsePluginScriptHeaders(<String, Object?>{'X-Test:': 'ok'}),
        throwsFormatException,
      );
    });

    test('NUL 与其它控制字符被拒绝', () {
      expect(
        () => parsePluginScriptHeaders(<String, Object?>{'X-Test': 'a\u0000b'}),
        throwsFormatException,
      );
      expect(
        () => parsePluginScriptHeaders(<String, Object?>{'X-Test': 'a\u0007b'}),
        throwsFormatException,
      );
    });

    test('非对象与超量 header 被拒绝', () {
      expect(() => parsePluginScriptHeaders('bad'), throwsFormatException);
      for (var count = 0; count < 21; count += 1) {
        final headers = <String, Object?>{
          for (var index = 0; index <= count; index += 1) 'X-$index': 'v',
        };
        if (count < 20) {
          expect(parsePluginScriptHeaders(headers), hasLength(count + 1));
        } else {
          expect(
            () => parsePluginScriptHeaders(headers),
            throwsFormatException,
          );
        }
      }
    });
  });
}
