/// 无头 Agent 的平台支持目录（客户端展示用）。
///
/// 与服务端 `server/src/platforms.ts` 保持一致：服务端负责最终校验，
/// 客户端只负责把「已实现 / 未实现」直观地告诉用户，未实现平台不能新建
/// 名额、不能生成配对码。新增平台时两边一起改。
enum AgentPlatformSupport { ready, pending, unavailable }

class AgentPlatform {
  const AgentPlatform({
    required this.id,
    required this.label,
    required this.support,
    required this.reason,
    required this.installHint,
  });

  final String id;
  final String label;
  final AgentPlatformSupport support;

  /// 不可用时的原因（ready 时为空串）。
  final String reason;

  /// 配对后如何安装/启动 Agent（ready 时给出）。
  final String installHint;

  bool get ready => support == AgentPlatformSupport.ready;
}

const List<AgentPlatform> kAgentPlatforms = <AgentPlatform>[
  AgentPlatform(
    id: 'macos',
    label: 'macOS',
    support: AgentPlatformSupport.ready,
    reason: '',
    installHint: '先安装 DoBuilder Agent.app 并完成配对，再执行 dobuilder-agent-worker 的 tool/manage_agent_service.sh install',
  ),
  AgentPlatform(
    id: 'linux',
    label: 'Linux',
    support: AgentPlatformSupport.ready,
    reason: '',
    installHint: '用 dobuilder-agent-worker 的 agent/deploy/install.sh 安装 dobuilder-agent（systemd）',
  ),
  AgentPlatform(
    id: 'windows',
    label: 'Windows',
    support: AgentPlatformSupport.ready,
    reason: '',
    installHint: '解压 dobuilder-agent-worker 的 DoBuilder-Agent-windows 产物，执行 agent/deploy/windows/install.ps1 -Binary .\\dist\\windows -Start，再用 dobuilder-agent.exe pair 完成配对',
  ),
  AgentPlatform(
    id: 'android',
    label: 'Android',
    support: AgentPlatformSupport.unavailable,
    reason: '无头 Agent 尚未实现',
    installHint: '',
  ),
  AgentPlatform(
    id: 'ios',
    label: 'iOS',
    support: AgentPlatformSupport.unavailable,
    reason: '无头 Agent 尚未实现',
    installHint: '',
  ),
  AgentPlatform(
    id: 'harmonyos',
    label: 'HarmonyOS',
    support: AgentPlatformSupport.unavailable,
    reason: '鸿蒙端作为主终端接入，暂不提供无头 Agent 产物',
    installHint: '',
  ),
];

AgentPlatform? agentPlatformById(String id) {
  final target = id.trim();
  for (final platform in kAgentPlatforms) {
    if (platform.id == target) {
      return platform;
    }
  }
  return null;
}

bool isAgentPlatformReady(String id) => agentPlatformById(id)?.ready ?? false;

String agentPlatformLabel(String id) {
  final platform = agentPlatformById(id);
  if (platform != null) {
    return platform.label;
  }
  return id.trim().isEmpty ? '未指定平台' : id;
}
