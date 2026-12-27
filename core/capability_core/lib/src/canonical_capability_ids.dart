/// 聊天旧能力 id → cube canonical id 的单一映射真源。
///
/// 协议 v2 起 auth 帧只上报 canonical id；`AgentCapabilities` / cube 目录 /
/// 服务端清洗共用这张表，不再各自维护一份别名映射。
/// 只覆盖「cube host 尚未直接注册」的领域：数据查询、运行时/工程、设备自述；
/// `os.*` / `app.*` / `builtin.*` 由各自描述符负责。
const Map<String, String> kCanonicalCapabilityIds = <String, String>{
  'diary.list': 'data.diary.list',
  'diary.get': 'data.diary.get',
  'diary.search': 'data.diary.search',
  'music.list': 'data.music.list',
  'music.get': 'data.music.get',
  'library.list': 'data.library.list',
  'library.get': 'data.library.get',
  'vault.entry.create': 'data.vault.entry.create',
  'library.import': 'data.library.import',
  'project.list': 'runtime.project.list',
  'project.clone': 'runtime.project.clone',
  'project.group.list': 'runtime.project.group.list',
  'project.group.clone': 'runtime.project.group.clone',
  'git.status': 'runtime.git.status',
  // runtime 能力必须进 canonical 目录，否则远程派发会以「找不到描述符」被拒绝，
  // 等于把最敏感的能力留在目录之外（历史上的 fail-open 缺口）。
  'runtime.run': 'runtime.run',
  'runtime.check': 'runtime.check',
  'runtime.shell': 'runtime.shell',
  'runtime.dryrun': 'runtime.dryrun',
  'runtime.rollback': 'runtime.rollback',
  'runtime.replay': 'runtime.replay',
  'tasks.list': 'device.tasks.list',
  'system.metrics': 'device.metrics',
  'backup.status': 'device.backup.status',
  'diary.read': 'data.diary.read',
  'automation.run': 'builtin.automation.run',
  'project.push': 'runtime.project.push',
  'github.repo.create': 'app.github.repo.create',
  'system.power': 'os.power',
  'system.open_url': 'os.open_url',
  'system.clipboard.read': 'os.clipboard.read',
  'system.clipboard.write': 'os.clipboard.write',
  'system.input': 'os.input.type',
  'notify': 'os.notify',
  'device.info': 'os.info',
  'script.run': 'builtin.script.run',
  'reminder.create': 'builtin.reminder.create',
  'logs.tail': 'builtin.logs.tail',
  'network.public_ip': 'builtin.network.public_ip',
};

/// 把任意聊天侧能力 id 归一为 canonical id；已是 canonical id 时原样返回。
String canonicalCapabilityId(String id) => kCanonicalCapabilityIds[id] ?? id;
