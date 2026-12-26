import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_core/app_core.dart';
import 'package:path/path.dart' as p;

/// 从 `config/apps/*.json` 生成随客户端分发的离线快照。
///
/// 用法：
///   dart run tool/apps/build_snapshot.dart
///   dart run tool/apps/build_snapshot.dart --check
void main(List<String> args) {
  final check = args.contains('--check');
  final root = Directory.current;
  final source = Directory(p.join(root.path, 'config', 'apps'));
  if (!source.existsSync()) {
    stderr.writeln('找不到 ${source.path}');
    exit(2);
  }
  final files =
      source
          .listSync()
          .whereType<File>()
          .where((file) => file.path.toLowerCase().endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final definitions = <AppDefinition>[];
  final keys = <String>{};
  var failed = false;
  for (final file in files) {
    Object? decoded;
    try {
      decoded = jsonDecode(file.readAsStringSync());
    } catch (error) {
      stderr.writeln('${p.basename(file.path)}: JSON 解析失败：$error');
      failed = true;
      continue;
    }
    final definition = AppDefinition.tryParse(decoded);
    if (definition == null) {
      stderr.writeln('${p.basename(file.path)}: 不是合法应用定义');
      failed = true;
      continue;
    }
    if (definition.instructions.trim().isEmpty) {
      stderr.writeln('${p.basename(file.path)}: 使用说明不能为空');
      failed = true;
    }
    if (definition.icon.isEmpty) {
      stderr.writeln('${p.basename(file.path)}: 图标 icon 不能为空');
      failed = true;
    } else if (!definition.icon.startsWith('https://')) {
      stderr.writeln('${p.basename(file.path)}: 图标 icon 必须是 https 地址');
      failed = true;
    }
    if (!keys.add(definition.key)) {
      stderr.writeln('${p.basename(file.path)}: 重复定义 ${definition.key}');
      failed = true;
    }
    if (definition.capabilityPack.isNotEmpty &&
        runtimeContractFor(definition.capabilityPack) == null) {
      stderr.writeln(
        '${p.basename(file.path)}: capabilityPack ${definition.capabilityPack} 未注册执行契约',
      );
      failed = true;
    }
    for (final agent in definition.effectiveAgents) {
      final pack = agent.capabilityPack.trim();
      if (pack.isNotEmpty && runtimeContractFor(pack) == null) {
        stderr.writeln(
          '${p.basename(file.path)}: 智能体 ${agent.id} 的 capabilityPack $pack 未注册执行契约',
        );
        failed = true;
      }
    }
    definitions.add(definition);
  }
  if (failed) {
    exit(1);
  }
  final target = File(p.join(root.path, 'assets', 'apps', 'snapshot.json'));
  final content =
      '${const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'revision': 1,
        'apps': <Map<String, dynamic>>[for (final definition in definitions) definition.toJson()],
      })}\n';
  if (check) {
    if (!target.existsSync() || target.readAsStringSync() != content) {
      stderr.writeln(
        '快照与 config/apps 不一致，请运行 dart run tool/apps/build_snapshot.dart 重新生成',
      );
      exit(1);
    }
    stdout.writeln('快照校验通过：${definitions.length} 个应用');
    return;
  }
  target.parent.createSync(recursive: true);
  target.writeAsStringSync(content);
  stdout.writeln('已生成 ${target.path}：${definitions.length} 个应用');
}
