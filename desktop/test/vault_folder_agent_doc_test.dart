import 'dart:io';

import 'package:lgroup_app_kit/services/vault/agent_doc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('手册说明读写增删与密钥轮换，且不内嵌密钥', () async {
    final directory = await Directory.systemTemp.createTemp('do_builder_doc_');
    addTearDown(() => directory.delete(recursive: true));

    await AgentDoc.writeTo(
      directory,
      'server-config',
      aliasPath: r'D:\data\vault_workspaces\by-name\server-config',
    );

    final agents = await File(p.join(directory.path, AgentDoc.agentsFileName))
        .readAsString();
    expect(agents, contains('读取、写入、新增、删除'));
    expect(agents, contains('更换密钥'));
    expect(agents, isNot(contains('PRIVATE KEY')));
    expect(agents, contains('state.json'));
    expect(agents, contains(r'by-name\server-config'));
    expect(agents, contains('pending'));
    expect(agents, contains('明文阶段'));
    expect(agents, contains('vault folders mount'));

    final skill = await File(p.join(directory.path, AgentDoc.skillFileName))
        .readAsString();
    expect(skill, contains('name: dobuilder-vault-folder'));
    expect(skill, contains('轮换'));
    expect(skill, contains('state.json'));
  });
}
