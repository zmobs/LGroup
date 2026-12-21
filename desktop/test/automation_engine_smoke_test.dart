import 'dart:io';

import 'package:dobuilder_app_kit/services/automation/automation_engine.dart';
import 'package:dobuilder_app_kit/services/automation/script_validator.dart';
import 'package:dobuilder_app_kit/services/automation/task_api.dart';
import 'package:dobuilder_app_kit/services/automation/url_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 真实 QuickJS 桥的冒烟测试。
///
/// `flutter test` 默认不会加载 `flutter_qjs_next_plugin.dll`，所以普通测试
/// 运行时会跳过。需要验证时先构建 Windows 调试版，然后：
///
/// ```powershell
/// $env:PATH = "build\windows\x64\runner\Debug;$env:PATH"
/// $env:DOBUILDER_QUICKJS_SMOKE = "1"
/// flutter test test/automation_engine_smoke_test.dart
/// ```
void main() {
  final enabled = Platform.environment['DOBUILDER_QUICKJS_SMOKE'] == '1';

  test(
    'QuickJS 桥接 app.http / app.storage / app.notify',
    () async {
      var notified = false;
      final api = TaskApiHost(
        permissions: const TaskPermissions(
          capabilities: <TaskCapability>{
            TaskCapability.http,
            TaskCapability.storage,
            TaskCapability.notify,
          },
          httpHosts: <String>{'example.com'},
        ),
        urlPolicy: UrlPolicy(allowedHosts: const <String>{'example.com'}),
        client: MockClient(
          (_) async => http.Response(
            '{"stock":3}',
            200,
            headers: <String, String>{'content-type': 'application/json'},
          ),
        ),
        resolver: (host) async => <InternetAddress>[
          InternetAddress('93.184.216.34'),
        ],
        notifier: (title, body) => notified = true,
      );
      final engine = QuickJsAutomationEngine(api: api);
      try {
        final result = await engine.run('''
          const res = await app.http.get('https://example.com/api');
          await app.storage.set('status', String(res.status));
          const saved = await app.storage.get('status');
          await app.notify('ok', saved);
          return { status: res.status, saved: saved };
        ''');
        expect(result.isError, isFalse, reason: result.text);
        expect(result.text, contains('200'));
        expect(notified, isTrue);
      } finally {
        engine.dispose();
        api.dispose();
      }
    },
    skip: enabled
        ? false
        : '需要 Windows 调试构建的 flutter_qjs_next_plugin.dll；'
              '设置 DOBUILDER_QUICKJS_SMOKE=1 并把它所在目录加入 PATH',
  );

  test(
    'QuickJS 语法预检只编译不执行',
    () async {
      final validator = QuickJsScriptValidator();
      try {
        final good = await validator.validate(
          'const value = 1 + 1; return { value: value };',
        );
        expect(good.isValid, isTrue, reason: good.error);

        final bad = await validator.validate('const = ;');
        expect(bad.isValid, isFalse);
        expect(bad.error, contains('SyntaxError'));
      } finally {
        validator.dispose();
      }
    },
    skip: enabled
        ? false
        : '需要 Windows 调试构建的 flutter_qjs_next_plugin.dll；'
              '设置 DOBUILDER_QUICKJS_SMOKE=1 并把它所在目录加入 PATH',
  );
}
