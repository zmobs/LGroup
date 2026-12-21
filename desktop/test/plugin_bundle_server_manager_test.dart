import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('server_manager 插件包的 manifest / ui 能通过校验', () {
    const directory = 'plugins/com.dqq.server_manager';
    final manifestResult = parsePluginManifest(
      jsonDecode(File('$directory/manifest.json').readAsStringSync()),
    );
    expect(
      manifestResult.issues.where((issue) => issue.isError),
      isEmpty,
      reason: '$directory/manifest.json 校验失败',
    );
    final manifest = manifestResult.value!;
    expect(manifest.id, 'com.dqq.server_manager');
    expect(manifest.permissions, isNot(contains('network')));

    final allowedActions = <String>{
      ...manifest.uses,
      ...manifest.scriptActions,
    };
    final uiResult = parsePluginUiDocument(
      jsonDecode(File('$directory/${manifest.uiPath}').readAsStringSync()),
      allowedActions: allowedActions,
    );
    expect(
      uiResult.issues.where((issue) => issue.isError),
      isEmpty,
      reason: '$directory/${manifest.uiPath} 校验失败',
    );
  });
}
