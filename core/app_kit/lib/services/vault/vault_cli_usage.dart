import 'package:dobuilder_vault_access_core/vault_access_core.dart';

/// 保险箱分享剩余时间的统一文案：天 / 小时 / 分秒三档，过期统一显示。
String formatVaultRemaining(Duration duration) {
  final total = duration.inSeconds;
  if (total <= 0) {
    return '已过期';
  }
  final days = total ~/ 86400;
  final hours = (total % 86400) ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  if (days > 0) {
    return '$days 天 $hours 小时';
  }
  if (hours > 0) {
    return '$hours 小时 ${minutes.toString().padLeft(2, '0')} 分';
  }
  return '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}

/// 给 LLM 的一段可直接粘贴的使用说明。
///
/// 只包含 shareId、keypass 文件路径与命令，不含 keypass 明文；单字段直接给
/// 具体命令，多字段先 `list` 再按 shareId `get`，避免把整组值一次性读出来。
String buildVaultLlmPrompt({
  required String executable,
  required String keypassPath,
  required String keypassId,
  required List<VaultShare> shares,
  required DateTime expiresAt,
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final exe = '"$executable"';
  final keypass = '"$keypassPath"';
  final remaining = expiresAt.difference(clock);
  final remainingLabel = remaining.inSeconds > 0
      ? '剩余 ${formatVaultRemaining(remaining)}'
      : '已过期';
  final buffer = StringBuffer()
    ..writeln('本机保险箱分享（只读）：')
    ..writeln('- 分享 ID：$keypassId')
    ..writeln('- 有效期至：${_formatDateTime(expiresAt)}（$remainingLabel）')
    ..writeln('- 可读字段：${shares.length} 个')
    ..writeln('- keypass 文件：$keypassPath（只在本机使用，不要外传）');
  for (final share in shares) {
    buffer.writeln('- ${share.label}：${share.id}');
  }
  buffer
    ..writeln()
    ..writeln('请在本机 PowerShell 执行（读取结果会进入模型上下文）：');
  if (shares.length == 1) {
    buffer
      ..writeln('```powershell')
      ..writeln('& $exe get ${shares.single.id} --json --keypass-file $keypass')
      ..writeln('```');
  } else {
    buffer
      ..writeln('先列出可读字段：')
      ..writeln('```powershell')
      ..writeln('& $exe list --json --keypass-file $keypass')
      ..writeln('```')
      ..writeln('再按字段读取（把 <shareId> 换成上一步里的 id）：')
      ..writeln('```powershell')
      ..writeln('& $exe get <shareId> --json --keypass-file $keypass')
      ..writeln('```');
  }
  buffer
    ..writeln()
    ..writeln('shareId 与本地 keypass 组合才是读取权限；不要发到聊天、群或工单。');
  return buffer.toString();
}

String _formatDateTime(DateTime time) {
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${pad(time.month)}-${pad(time.day)} '
      '${pad(time.hour)}:${pad(time.minute)}';
}
