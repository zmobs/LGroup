import 'dart:io';

import '../../core/atomic_file.dart';
import '../../models/vault_basis.dart';

/// 生成给外部 agent 看的操作说明。内容不枚举主机、不内嵌密钥。
class AgentDoc {
  const AgentDoc._();

  static const String agentsFileName = 'AGENTS.md';
  static const String skillFileName = 'SKILL.md';

  static String agentsMarkdown(String folderName, {String? aliasPath}) {
    final location = aliasPath == null || aliasPath.isEmpty
        ? '当前目录'
        : '`$aliasPath`';
    return '''
# DoBuilder ${vaultBasisDescriptor(VaultBasisKind.folder).title}

你正在访问「${folderName.isEmpty ? '未命名' : folderName}」的明文工作目录：$location

- 这是保险箱解锁后临时生成的视图，可以直接按普通文件读取、写入、新增、删除。
- 所有改动约 2 秒后自动加密回保险箱，锁定或退出后工作目录会被删除。
- 写入后读 `.dobuilder/state.json`：`pending` 为空且 `version` 比写之前大，说明已经加密落盘；不要只靠「等 2 秒」猜测，大文件或连续写入会更慢。
- 目录可能在锁定后消失；长时间运行的任务每次操作前先确认它仍然存在，不要长期持有这个路径。
- SSH 私钥、配置文件等都是普通文件，可自行使用；更换密钥时直接覆盖、删除或新增文件即可。
- 不要手动回退版本（回退由用户在 app 内操作）。
- 不要修改或删除 `AGENTS.md` / `SKILL.md`，每次挂载都会重新生成。
''';
  }

  static String skillMarkdown(String folderName, {String? aliasPath}) {
    final location = aliasPath == null || aliasPath.isEmpty
        ? '当前目录'
        : '`$aliasPath`';
    return '''
---
name: dobuilder-vault-folder
description: 读写 DoBuilder 托管的加密配置目录，或在其中轮换 SSH 密钥。
---

# 托管配置目录

当前目录：$location（「${folderName.isEmpty ? '未命名' : folderName}」）

## 何时使用

需要读取或修改服务器配置、或轮换 SSH 私钥时。

## 步骤

1. 直接列出并编辑当前工作目录内的文件。
2. 覆盖、删除或新增文件即可完成修改与密钥轮换。
3. 读取 `.dobuilder/state.json`，等到 `pending` 为空且 `version` 变大，确认改动已加密落盘。
4. 报告结果。

## 规则

- 不要修改或删除 `AGENTS.md` / `SKILL.md`。
- 目录可能在锁定后消失，操作前先确认存在。
- 不要手动回退版本，回退由用户在 app 内操作。
''';
  }

  static Future<void> writeTo(
    Directory workspace,
    String folderName, {
    String? aliasPath,
  }) async {
    await workspace.create(recursive: true);
    await writeStringAtomically(
      File('${workspace.path}${Platform.pathSeparator}$agentsFileName'),
      agentsMarkdown(folderName, aliasPath: aliasPath),
    );
    await writeStringAtomically(
      File('${workspace.path}${Platform.pathSeparator}$skillFileName'),
      skillMarkdown(folderName, aliasPath: aliasPath),
    );
  }
}
