/// 部署器契约（P3 定形，本仓暂无任何执行实现）。
///
/// 与运行器（`serve_runner.dart`）同一注册表模式，把「怎么把产物送上服务器」
/// 从各工程手写的发布脚本里收回来：
///
/// - 运行侧生命周期：`detect → start → health → stop`
/// - 部署侧生命周期：`detect → transfer → activate → rollback`
///
/// 本文件只定义契约、注册表与清单解析结果；真正执行（SSH 上传、镜像推送、
/// 云 API 调用）需要单独授权与凭据管理，`kDeployerImplementations` 当前为空，
/// UI / 服务在调用前必须用 [isImplemented] 拒绝，并提示「该部署器尚未实现」。
library;

/// 部署四阶段。顺序固定，`rollback` 只在转移/激活失败或手动回滚时执行。
enum DeployPhase {
  detect(label: '检测目标环境'),
  transfer(label: '传输产物'),
  activate(label: '激活版本'),
  rollback(label: '回滚');

  const DeployPhase({required this.label});

  final String label;
}

/// 一个部署器的静态描述。
class DeployerSpec {
  const DeployerSpec({
    required this.id,
    required this.label,
    required this.phases,
    this.configKeys = const [],
    this.credentialKeys = const [],
  });

  /// 清单 `lifecycle.deploy.deployer.id` 的取值（小写，如 `ssh-scp`）。
  final String id;

  final String label;

  /// 该部署器实现的阶段；未列出的阶段表示不适用（如仅镜像推送时无 rollback）。
  final Set<DeployPhase> phases;

  /// 清单允许声明的非敏感配置键。
  final List<String> configKeys;

  /// 只能来自本机凭据库的键，**禁止**出现在清单里。
  final List<String> credentialKeys;

  /// 是否已有执行实现。P3 阶段全部为 false。
  bool get implemented => kDeployerImplementations.containsKey(id);

  static DeployerSpec? find(String id) =>
      kDeployerSpecs[id.trim().toLowerCase()];

  static bool isKnown(String id) => find(id) != null;
}

/// 内置部署器表（契约）。新增部署器先在这里定形，再补实现。
const Map<String, DeployerSpec> kDeployerSpecs = {
  'ssh-scp': DeployerSpec(
    id: 'ssh-scp',
    label: 'SSH / SCP 上传',
    phases: {
      DeployPhase.detect,
      DeployPhase.transfer,
      DeployPhase.activate,
      DeployPhase.rollback,
    },
    configKeys: ['host', 'port', 'remotePath', 'service', 'restartCommand'],
    credentialKeys: [
      'user',
      'password',
      'privateKey',
      'privateKeyPath',
      'passphrase',
    ],
  ),
  'docker': DeployerSpec(
    id: 'docker',
    label: 'Docker 镜像推送',
    phases: {DeployPhase.detect, DeployPhase.transfer, DeployPhase.activate},
    configKeys: ['registry', 'image', 'tag', 'container'],
    credentialKeys: ['username', 'password', 'token'],
  ),
  'cloud': DeployerSpec(
    id: 'cloud',
    label: '云平台发布',
    phases: {
      DeployPhase.detect,
      DeployPhase.transfer,
      DeployPhase.activate,
      DeployPhase.rollback,
    },
    configKeys: ['provider', 'app', 'region', 'slot'],
    credentialKeys: ['accessKey', 'secretKey', 'token'],
  ),
};

/// 清单里解析出的部署目标：只保留非敏感配置。
class DeployTarget {
  const DeployTarget({
    required this.id,
    this.environment = '',
    this.remotePath = '',
    this.config = const {},
  });

  /// 部署器 id（`ssh-scp` / `docker` / `cloud`）。
  final String id;

  /// 用哪个构建环境的产物；空表示默认环境。
  final String environment;

  /// 目标路径；与 `config['remotePath']` 重复时以本字段为准。
  final String remotePath;

  /// 非敏感配置。凭据键在解析时已被剥离，不会到这里。
  final Map<String, String> config;

  DeployerSpec? get spec => DeployerSpec.find(id);

  bool get isValid => spec != null;

  /// 解析清单里的 `lifecycle.deploy.deployer`。
  ///
  /// 返回 `target` 与被丢弃的凭据键：凭据只能来自本机凭据库，写进清单的
  /// 一律剥离并交给调用方记警告，不静默接受。
  static ({DeployTarget? target, List<String> rejectedCredentialKeys}) parse(
    Object? raw,
  ) {
    if (raw is! Map) {
      return (target: null, rejectedCredentialKeys: const <String>[]);
    }
    String text(Object? value) => value is String ? value.trim() : '';
    final id = text(raw['id']).toLowerCase();
    final spec = DeployerSpec.find(id);
    if (id.isEmpty || spec == null) {
      return (target: null, rejectedCredentialKeys: const <String>[]);
    }
    final config = <String, String>{};
    final rejected = <String>[];
    final credentials = spec.credentialKeys.toSet();
    void visit(Object? value) {
      if (value is! Map) {
        return;
      }
      value.forEach((key, item) {
        if (key is! String) {
          return;
        }
        final name = key.trim();
        if (name.isEmpty || item == null) {
          return;
        }
        if (credentials.contains(name) || _looksSecret(name)) {
          rejected.add(name);
          return;
        }
        config[name] = '$item';
      });
    }

    visit(raw);
    visit(raw['config']);
    return (
      target: DeployTarget(
        id: id,
        environment: text(raw['environment']),
        remotePath: text(raw['remotePath']),
        config: config,
      ),
      rejectedCredentialKeys: rejected,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    if (environment.isNotEmpty) 'environment': environment,
    if (remotePath.isNotEmpty) 'remotePath': remotePath,
    if (config.isNotEmpty) 'config': config,
  };

  /// 兜底：即使部署器没登记，也挡掉明显像凭据的键。
  static bool _looksSecret(String key) {
    final lower = key.toLowerCase();
    return lower.contains('password') ||
        lower.contains('passwd') ||
        lower.contains('secret') ||
        lower.contains('token') ||
        lower.endsWith('key') ||
        lower.contains('credential');
  }
}

/// 部署器就绪情况（检测阶段的产出）。
class DeployerReadiness {
  const DeployerReadiness({required this.ready, this.message = ''});

  final bool ready;
  final String message;
}

/// 部署阶段的一步结果。
class DeployStepResult {
  const DeployStepResult({
    required this.phase,
    required this.succeeded,
    this.message = '',
  });

  final DeployPhase phase;
  final bool succeeded;
  final String message;
}

/// 部署器执行契约。
///
/// 实现必须保持「每阶段可独立重试、失败即回滚」的语义；`rollback` 也是
/// 手动入口，调用方在用户确认后可直接触发。
abstract interface class ProjectDeployer {
  DeployerSpec get spec;

  Future<DeployerReadiness> detect(DeployTarget target);

  Future<DeployStepResult> transfer(
    DeployTarget target, {
    required List<String> artifacts,
  });

  Future<DeployStepResult> activate(DeployTarget target);

  Future<DeployStepResult> rollback(DeployTarget target);
}

/// 已注册的执行实现；P3 只定形，当前为空。
const Map<String, ProjectDeployer> kDeployerImplementations = {};

/// 该部署器是否可以直接执行（契约存在且实现已注册）。
bool isDeployerImplemented(String id) {
  final key = id.trim().toLowerCase();
  return kDeployerSpecs.containsKey(key) &&
      kDeployerImplementations.containsKey(key);
}

/// 统一的拒绝文案，供 UI / 服务共用，避免各处措辞不一。
String deployerNotImplementedMessage(String id) {
  final spec = DeployerSpec.find(id);
  final label = spec?.label ?? id;
  return '「$label」部署器已定形但尚未实现，暂不能执行部署';
}
