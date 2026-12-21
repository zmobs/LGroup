/// 委托执行模式下能力的归属：执行类由 daemon/sidecar 提供，宿主类由主终端
/// 经本机控制面中继提供。两边不得声明同一个 id。
library;

/// 宿主能力 id（主终端数据 / UI / 系统会话相关）。
///
/// 其余能力默认归执行类，由 worker 自己注册并上报。
const Set<String> kDelegatedHostCapabilityIds = <String>{
  'system.power',
  'notify',
};

/// 宿主能力命名空间前缀（数据查询、提醒、自动化、备份）。
const List<String> kDelegatedHostCapabilityPrefixes = <String>[
  'diary.',
  'music.',
  'library.',
  'reminder.',
  'automation.',
  'backup.',
];

/// 是否为宿主侧能力。
bool isDelegatedHostCapability(String id) {
  final value = id.trim();
  if (value.isEmpty) {
    return false;
  }
  if (kDelegatedHostCapabilityIds.contains(value)) {
    return true;
  }
  for (final prefix in kDelegatedHostCapabilityPrefixes) {
    if (value.startsWith(prefix)) {
      return true;
    }
  }
  return false;
}

/// 是否为委托执行模式下由 daemon 执行的能力。
bool isDelegatedExecutorCapability(String id) => !isDelegatedHostCapability(id);

/// 校验一份能力清单是否满足「宿主 ∩ 执行 = 空」，返回冲突 id。
List<String> delegatedCapabilityConflicts(Iterable<String> ids) {
  final host = <String>[];
  final executor = <String>[];
  for (final id in ids) {
    if (isDelegatedHostCapability(id)) {
      host.add(id);
    } else {
      executor.add(id);
    }
  }
  // 分类函数天然二分，这里保留显式校验入口给调用方/测试确认没有漏项。
  final overlap = host.where(executor.contains).toList(growable: false);
  return overlap;
}
