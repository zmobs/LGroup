/// 设备助手能力的风险级别。
///
/// 分级只影响「默认是否开启、界面上怎么提示」，执行端的校验与写操作确认
/// 仍然走 `BotCapabilities`，不因为级别不同而放宽。
enum BotCapabilityRisk {
  /// 设备事实与应用只读数据：默认开启，和 CPU / 内存同级。
  standard,

  /// 本机隐私数据（进程、网络、软件清单、文件）：默认关闭，需要 owner 显式打开。
  sensitive,

  /// 会改动本机状态：默认开启，但每次执行都要本机用户确认。
  write,
}

/// 设备能力的领域分组：顺序即界面分组顺序。
enum BotCapabilityDomain {
  device('设备与系统', '设备信息、运行状态与系统级操作。'),
  apps('应用', '已登记应用的查询、启动与安装。'),
  projects('工程与 Git', '工程列表、Git 状态与仓库操作。'),
  data('数据与内容', '备份、日记、保险箱与资料库。'),
  reminders('任务与提醒', '提醒、任务快照与自动化任务。'),
  scripts('脚本与插件', 'Shell、只读脚本与插件动作。');

  const BotCapabilityDomain(this.label, this.description);

  /// 界面上的分组标题。
  final String label;

  /// 分组下的一句话说明。
  final String description;
}

/// 一条设备能力对用户可见的说明。
///
/// 这里是能力开关的唯一数据源：默认值、领域分组、界面文案都从这里取；
/// `BotCapabilities` 注册的动作 id 必须与这里一一对应（有测试守护）。
class BotCapabilityInfo {
  const BotCapabilityInfo({
    required this.id,
    required this.label,
    required this.description,
    required this.risk,
    required this.domain,
    this.defaultEnabled = true,
  });

  /// 与 `BOT_DEFS` / 设备上报一致的领域动作 id，例如 `device.info`。
  final String id;

  /// 界面上的短名称。
  final String label;

  /// 一句话说明「开了会发生什么」，写清数据范围。
  final String description;

  final BotCapabilityRisk risk;

  /// 所属领域分组。
  final BotCapabilityDomain domain;

  /// 首次安装时的默认开关状态。
  final bool defaultEnabled;

  /// 隐私能力默认关闭；显式传 [defaultEnabled] 的以显式值为准。
  bool get enabledByDefault =>
      risk == BotCapabilityRisk.sensitive ? false : defaultEnabled;
}

/// 设备能力目录：按领域分组排列，顺序与 [BotCapabilityDomain] 一致。
const List<BotCapabilityInfo> kBotCapabilityCatalog = <BotCapabilityInfo>[
  BotCapabilityInfo(
    id: 'device.info',
    label: '设备信息',
    description: '主机名、系统版本、CPU 型号与核心数、内存、磁盘、显卡型号与显存。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'system.metrics',
    label: '实时占用',
    description: '当前 CPU、内存与 GPU 占用（GPU 数据部分机器可能读不到）。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'device.runtime.status',
    label: '运行状态',
    description: '应用生命周期、保险箱锁定与任务调度器上次检查时间；定时任务仅在应用存活时触发。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'logs.tail',
    label: '运行日志',
    description: '读取这台设备最近的应用运行日志尾部，用于排查执行失败；只读。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'notify',
    label: '本机通知',
    description: '在这台设备上弹一条应用内通知，用来验证任务确实在本机执行。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'system.power',
    label: '电源与会话',
    description:
        '让这台设备关机、重启、锁屏或注销，或撤销已排期的电源操作；'
        '关机/重启默认延迟 5 秒执行，每次执行前都会在本机弹窗确认，'
        'macOS 的关机/重启无法撤销。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.device,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'system.open_url',
    label: '打开网址',
    description:
        '用默认浏览器打开 http / https / mailto 链接；'
        '不能打开本地文件或在浏览器里执行脚本，每次执行前都会在本机弹窗确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.device,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'system.processes',
    label: '进程列表',
    description: '占用最高的进程名称、PID、内存与 CPU；不包含命令行参数。',
    risk: BotCapabilityRisk.sensitive,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'network.info',
    label: '网络信息',
    description: '本机网卡地址、默认网关与 DNS；不会发起公网探测或端口扫描。',
    risk: BotCapabilityRisk.sensitive,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'system.software',
    label: '已安装软件',
    description: '软件名称、版本与发布者清单，可按关键字查询。',
    risk: BotCapabilityRisk.sensitive,
    domain: BotCapabilityDomain.device,
  ),
  BotCapabilityInfo(
    id: 'app.status',
    label: '应用安装状态',
    description: '查询已注册应用的安装状态（是否已安装、当前平台是否支持）；只覆盖应用页声明的应用，不扫描全量软件清单。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.apps,
  ),
  BotCapabilityInfo(
    id: 'app.invoke',
    label: '调用已注册应用',
    description:
        '在本机调用一个已注册的外部应用动作（例如远程协助、WorkBuddy）；'
        '每次执行前都会在本机弹窗确认。应用未安装时会明确返回「未安装」，不会自动安装。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
  ),
  BotCapabilityInfo(
    id: 'app.open',
    label: '启动已登记应用',
    description:
        '在本机启动应用目录里标记为可启动的应用（例如微信）；'
        '只接受应用 id，不能传路径或命令，每次执行前都会在本机弹窗确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'app.launch',
    label: '启动自定义程序',
    description:
        '启动你在「可启动程序」里添加的程序；只能按 id 或名称选择，'
        '不能传路径或命令行，每次执行前都会在本机弹窗确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'app.install',
    label: '安装应用',
    description:
        '在分身设备上通过 winget / brew / npm 安装应用目录里的应用；'
        '只能传应用 id 与渠道 id，不能传路径或命令，执行前会派发审批。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'app.update',
    label: '更新应用',
    description:
        '把分身设备上已安装的应用通过系统包渠道升级到最新版本；'
        '不能传路径或命令，已是最新版本时返回成功提示。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'app.uninstall',
    label: '卸载应用',
    description:
        '通过系统包渠道卸载分身设备上的应用；只能卸载应用目录里声明的应用，'
        '不能传路径或命令。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.apps,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'project.list',
    label: '工程列表',
    description: '本机最近打开过的工程名称、路径与分组。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.projects,
  ),
  BotCapabilityInfo(
    id: 'git.status',
    label: 'Git 状态',
    description: '某个工程的分支、领先/落后与改动数量。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.projects,
  ),
  BotCapabilityInfo(
    id: 'project.push',
    label: '推送工程',
    description: '把指定工程的本地提交推送到远程仓库；可选单个工程、分组或全部，每次推送前都会在本机弹窗确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.projects,
  ),
  BotCapabilityInfo(
    id: 'github.repo.create',
    label: '创建 GitHub 仓库',
    description:
        '用保险箱里的凭据新建仓库（默认私有、初始化 README）：组织走 App 安装令牌，'
        '个人账号走 user_token 密钥项里的个人令牌；令牌不会离开本机，'
        '每次执行前都会在本机弹窗确认并显示所用凭据。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.projects,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'backup.status',
    label: '备份状态',
    description: '备份是否启用/连通、待备份与回收站数量（需解锁保险箱）。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.data,
  ),
  BotCapabilityInfo(
    id: 'diary.read',
    label: '读日记',
    description: '按日期区间读取日记正文，单次最多 31 天，超长会标注截断。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.data,
  ),
  BotCapabilityInfo(
    id: 'vault.entry.create',
    label: '添加保险箱凭据',
    description:
        '允许分身向这台设备的保险箱新增一条密码凭据；每次写入前都会在本机确认。'
        '不开放 cliReadable、不修改或删除已有凭据，也不涉及文件夹凭据。',
    risk: BotCapabilityRisk.sensitive,
    domain: BotCapabilityDomain.data,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'library.import',
    label: '导入到资料库',
    description: '允许分身把文件导入这台设备的资料库；每次导入前都会在本机确认，按现有后缀规则落桶并按内容去重。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.data,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'builtin.dashboard.snapshot',
    label: '千里眼快照',
    description: '读取千里眼最近一次刷新快照；不触发实时采集。只读。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.data,
  ),
  BotCapabilityInfo(
    id: 'tasks.list',
    label: '任务快照',
    description: '按范围读取进行中 / 计划中 / 已完成任务，含下次触发时间与结果摘要。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'reminder.create',
    label: '创建提醒',
    description: '在本机创建定时提醒，支持「5 分钟后」「十分钟后」「2 天后」等相对时间；每次执行前都会在本机弹窗确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'automation.run',
    label: '执行自动化任务',
    description: '触发本机已保存的任务；每次执行前都会在本机弹窗确认，模型不能现场生成脚本。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'builtin.tasks.records',
    label: '任务中心记录',
    description: '按范围读取任务中心的执行记录与计划定义；只读。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'builtin.reminder.list',
    label: '提醒列表',
    description: '读取提醒中心里的到点提醒与事件通知；只读。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'builtin.reminder.create',
    label: '创建提醒（内置）',
    description: '与 reminder.create 同义的 canonical 能力；每次执行前在本机确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'builtin.reminder.ack',
    label: '确认提醒',
    description: '把一条到点提醒或事件通知标记为已完成；每次执行前在本机确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'builtin.reminder.cancel',
    label: '取消提醒',
    description: '取消一条尚未完成的提醒；每次执行前在本机确认。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.reminders,
  ),
  BotCapabilityInfo(
    id: 'runtime.shell',
    label: '执行 shell 命令',
    description:
        '在本机执行一段 shell 脚本（Linux/macOS 为 bash/sh/zsh，Windows 为 PowerShell）；'
        '不提供提权，cwd 限定在主题绑定工程目录或实例数据目录。'
        '审批按实例策略：人工确认、主终端 LLM 复核自动放行或完全信任。',
    risk: BotCapabilityRisk.write,
    domain: BotCapabilityDomain.scripts,
    defaultEnabled: false,
  ),
  BotCapabilityInfo(
    id: 'plugin.invoke',
    label: '调用插件动作',
    description:
        '在本机执行已登记的只读插件动作（目前是读取运行日志、查看本机 IP）；'
        '未登记的动作一律拒绝，输出超长会被截断。分身端的插件能力就靠它。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.scripts,
  ),
  BotCapabilityInfo(
    id: 'script.run',
    label: '只读脚本',
    description: '在无网络的沙箱里把多个只读能力组合成一次查询，不能读写文件或执行命令。',
    risk: BotCapabilityRisk.standard,
    domain: BotCapabilityDomain.scripts,
  ),
];

BotCapabilityInfo? botCapabilityInfo(String id) {
  for (final info in kBotCapabilityCatalog) {
    if (info.id == id) {
      return info;
    }
  }
  return null;
}

/// 界面展示用的名称；目录里没有的 id 原样返回，避免把未知能力吞掉。
String botCapabilityLabel(String id) => botCapabilityInfo(id)?.label ?? id;

/// 按风险级别筛选，写操作权限弹窗按这个取列表。
List<BotCapabilityInfo> botCapabilitiesByRisk(BotCapabilityRisk risk) => [
  for (final info in kBotCapabilityCatalog)
    if (info.risk == risk) info,
];

/// 按领域分组，界面按这个顺序渲染。
List<BotCapabilityInfo> botCapabilitiesByDomain(BotCapabilityDomain domain) => [
  for (final info in kBotCapabilityCatalog)
    if (info.domain == domain) info,
];
