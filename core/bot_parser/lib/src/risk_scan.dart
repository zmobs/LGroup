/// 运行时脚本的粗粒度扫描：只看脚本里调用了哪些宿主 op、各自属于什么风险级别。
///
/// 这是**给审批器看的信号**，不是沙箱：正则扫不出字符串拼接、动态属性访问
/// （`app['fs']['write']`）或 `eval` 造出来的调用。真正的边界仍在 RuntimePolicy
/// 与宿主校验，这里只帮模型一眼看出「这段脚本会写文件 / 推 Git / 跑命令」。
///
/// 与 `agent/lib/src/runtime/runtime_scan.dart` 的 op 分级保持一致；两边都是
/// 提示层，不承担安全职责，新增宿主 op 时记得同步。
library;

/// 单个宿主 op 的风险级别。
enum BotScriptRisk { read, write, danger }

/// 已知宿主 op 的风险级别；未登记的 op 返回 null（不认识的就不猜）。
BotScriptRisk? botScriptRiskOf(String op) {
  const read = <String>{
    'fs.read',
    'fs.list',
    'fs.stat',
    'git.status',
    'git.log',
    'git.diff',
    'project.list',
    'project.get',
    'project.capabilities',
    'project.run.logs',
    'log',
    'sleep',
  };
  const write = <String>{
    'fs.write',
    'fs.append',
    'fs.mkdir',
    'fs.move',
    'fs.copy',
    'project.open',
    'project.capability.run',
    'project.run.stop',
    'git.fetch',
    'notify',
  };
  const danger = <String>{'fs.remove', 'exec.run', 'exec.script', 'git.push'};
  if (read.contains(op)) {
    return BotScriptRisk.read;
  }
  if (write.contains(op)) {
    return BotScriptRisk.write;
  }
  if (danger.contains(op)) {
    return BotScriptRisk.danger;
  }
  return null;
}

/// 一次扫描的结果：出现过的 op 与风险摘要。
class BotScriptScan {
  const BotScriptScan({
    this.ops = const <String>[],
    this.risks = const <String>[],
  });

  /// 脚本里出现的宿主 op，去重后按字母序。
  final List<String> ops;

  /// 风险摘要，例如 `danger: exec.run`、`write: fs.write`。
  final List<String> risks;

  bool get isEmpty => ops.isEmpty;

  /// 给 prompt 用的一行文本；空列表返回「无」。
  String get opsLabel => ops.isEmpty ? '无' : ops.join('、');

  /// 给 prompt 用的一行文本；没有风险时返回「无」。
  String get risksLabel => risks.isEmpty ? '无' : risks.join('、');
}

/// `app.<dotted.path>(` 形式的调用；只认登记过的宿主 op。
final RegExp _callPattern = RegExp(
  r'''\bapp\s*\.\s*([A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)*)\s*\(''',
);

/// 扫描脚本源码，返回出现过的 op 与风险摘要。
BotScriptScan scanBotScript(String source) {
  final ops = <String>{};
  final risks = <String>{};
  for (final match in _callPattern.allMatches(source)) {
    final raw = match.group(1);
    if (raw == null) {
      continue;
    }
    final op = raw.replaceAll(RegExp(r'\s+'), '');
    final risk = botScriptRiskOf(op);
    if (risk == null) {
      continue;
    }
    ops.add(op);
    if (risk != BotScriptRisk.read) {
      risks.add('${risk.name}: $op');
    }
  }
  final sortedOps = ops.toList()..sort();
  final sortedRisks = risks.toList()..sort();
  return BotScriptScan(ops: sortedOps, risks: sortedRisks);
}
