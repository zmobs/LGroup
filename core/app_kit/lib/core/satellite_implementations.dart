import 'package:lgroup_satellite_core/lgroup_satellite_core.dart';

/// 官方内置分身实现的稳定 id。
///
/// 与服务端 `lg-server/src/satellite_implementations.ts` 同值；实例的
/// `extra['impl']` 缺失时按官方实现解释（旧实例不用迁移）。
const String kOfficialSatelliteImplementationId = 'official';

/// 分身实现的来源。
///
/// 「分身」是可分发的一类运行程序，跟插件一个道理，但**不是**沙箱插件：
/// 装上一个实现就等于在本机跑它的原生代码。所以 v1 只内置官方实现，
/// 自注册实现只留数据结构，不开放入口。
enum SatelliteImplementationSource {
  builtin('内置', '随客户端发布，产物坐标取服务端索引'),
  registered('自注册', '登记固定下载地址与 SHA256，仅登记账号可见');

  const SatelliteImplementationSource(this.label, this.detail);

  final String label;
  final String detail;
}

/// 自注册实现登记的一条固定产物。
///
/// 官方实现不走这里：它的 SHA 每次构建都会变，只能读服务端产物索引。
/// 自注册实现必须给出下载地址与 SHA256，安装时按这两个值下载并校验。
class SatelliteArtifactRef {
  const SatelliteArtifactRef({
    required this.platform,
    required this.arch,
    required this.url,
    required this.sha256,
    this.sizeBytes = 0,
  });

  /// 平台 id：windows / macos / linux。
  final String platform;

  /// 架构：x64 / arm64。
  final String arch;

  /// 下载地址；校验不通过时不得安装。
  final String url;

  /// 下载文件的 SHA256（小写十六进制）。
  final String sha256;

  final int sizeBytes;

  bool get isComplete => url.isNotEmpty && sha256.isNotEmpty;
}

/// 分身实现：一份「可被选择安装的分身标准件」。
///
/// 实现自己声明支持哪些 `平台 × 架构`，新建分身时平台下拉就是它的
/// [platforms]，架构就是 [archesFor]。平台与实现是联动关系，不是两张
/// 独立枚举。
class SatelliteImplementation {
  const SatelliteImplementation({
    required this.id,
    required this.name,
    required this.vendor,
    required this.source,
    this.note = '',
    this.artifactRefs = const <SatelliteArtifactRef>[],
    this.indexMatrix = const <String, SatellitePlatformMatrix>{},
  });

  /// 稳定标识，落进实例 `extra['impl']`。
  final String id;

  final String name;
  final String vendor;
  final SatelliteImplementationSource source;

  /// 界面备注（来源、审核状态等）。
  final String note;

  /// 自注册实现登记的固定产物；内置实现为空。
  final List<SatelliteArtifactRef> artifactRefs;

  /// 内置实现的产物索引派生矩阵（「上传即注册」）：分身页从服务端
  /// `/api/artifacts/latest` 拉到清单后按 `(platform, arch, kind)` 聚合
  /// 填进来；为空表示索引尚未读到，按 [kSatellitePlatformArches] 兜底。
  ///
  /// 自注册实现不走这里（它的矩阵由 [artifactRefs] 派生）。
  final Map<String, SatellitePlatformMatrix> indexMatrix;

  bool get isBuiltin => source == SatelliteImplementationSource.builtin;

  /// 内置实现的产物坐标来自服务端索引（`/api/artifacts/latest`）。
  bool get usesServerIndex => isBuiltin;

  /// 生效的矩阵：内置实现优先用索引派生结果，空则回退静态目录；
  /// 自注册实现始终从 [artifactRefs] 聚合。
  Map<String, SatellitePlatformMatrix> get effectiveMatrix {
    if (!usesServerIndex) {
      final merged = <String, SatellitePlatformMatrix>{};
      for (final ref in artifactRefs) {
        merged[ref.platform] = _mergeMatrix(
          previous: merged[ref.platform],
          arch: ref.arch,
        );
      }
      return merged;
    }
    if (indexMatrix.isEmpty) {
      return kSatellitePlatformArches;
    }
    return indexMatrix;
  }

  /// 支持的平台（按生效矩阵；内置实现索引未读到时是静态三平台目录）。
  Set<String> get platforms {
    return <String>{for (final entry in effectiveMatrix.keys) entry};
  }

  /// 某平台下实现可安装的架构；空列表表示该平台不受支持。
  List<String> archesFor(String platform) {
    final id = platform.trim();
    return effectiveMatrix[id]?.arches ?? const <String>[];
  }

  /// 某平台是否有带界面的分身产物（`kind=app`）；用于「可装分身界面」标注。
  bool hasAppFor(String platform) {
    return effectiveMatrix[platform.trim()]?.hasApp ?? false;
  }

  /// 是否支持某个平台（可指定架构；不指定时只看平台）。
  bool supports(String platform, {String arch = ''}) {
    final id = platform.trim();
    if (!platforms.contains(id)) {
      return false;
    }
    if (arch.trim().isEmpty) {
      return true;
    }
    return archesFor(id).contains(arch.trim());
  }

  /// 聚合自注册产物引用：同平台多架构合并进同一个矩阵。
  static SatellitePlatformMatrix _mergeMatrix({
    required SatellitePlatformMatrix? previous,
    required String arch,
  }) {
    final archId = arch.trim();
    final arches = <String>[
      ...?previous?.arches,
      if (archId.isNotEmpty && !(previous?.arches.contains(archId) ?? false))
        archId,
    ];
    return SatellitePlatformMatrix(
      arches: arches,
      // 自注册引用按 agent 语义登记（URL+SHA 安装的就是可执行本体）。
      kinds: const <String>['agent'],
    );
  }

  /// 以产物索引派生矩阵派生一份实现实例（上传即注册）。
  ///
  /// 分身页加载产物索引后用它构造「生效实现」传给席位编辑对话框；
  /// 索引不可用时保持全局常量（`indexMatrix` 为空走静态目录兜底）。
  SatelliteImplementation withIndexMatrix(
    Map<String, SatellitePlatformMatrix> matrix,
  ) => SatelliteImplementation(
    id: id,
    name: name,
    vendor: vendor,
    source: source,
    note: note,
    artifactRefs: artifactRefs,
    indexMatrix: matrix,
  );
}

/// 分身实现的产物矩阵：`(平台 → 架构 × 形态)`。
///
/// - `kinds` 里的 `agent` 是无头分身本体（建席位的门槛，所有支持平台必有）；
///   `app` 是带界面的分身 UI（可选装，有就是能装）。
/// - 这是**兜底静态目录**：索引不可用时按它展示；服务端上传了新组合而
///   客户端未发版时，以 [satelliteMatrixFromArtifacts] 的派生结果为准
///   （与 `lg-server/src/artifacts.ts` 的 `COMBOS` 对应）。
const Map<String, SatellitePlatformMatrix> kSatellitePlatformArches =
    <String, SatellitePlatformMatrix>{
      'windows': SatellitePlatformMatrix(
        arches: <String>['x64'],
        kinds: <String>['agent', 'app'],
      ),
      'macos': SatellitePlatformMatrix(
        arches: <String>['arm64', 'x64'],
        kinds: <String>['agent', 'app'],
      ),
      'linux': SatellitePlatformMatrix(
        arches: <String>['x64', 'arm64'],
        kinds: <String>['agent', 'app'],
      ),
    };

/// 一个平台的实现产物矩阵：支持的架构与形态（kind）。
class SatellitePlatformMatrix {
  const SatellitePlatformMatrix({
    required this.arches,
    this.kinds = const <String>['agent'],
  });

  final List<String> arches;

  /// 产物形态：`agent`（无头本体，必需）/ `app`（带界面，可选）。
  ///
  /// 注意：kinds 是**平台级**聚合——静态兜底目录里该平台任一架构有
  /// app 即标记（例如 linux 仅 x64 有 app）；精确到架构的形态以
  /// 索引派生矩阵为准。
  final List<String> kinds;

  bool get hasApp => kinds.contains('app');

  bool get hasAgent => kinds.contains('agent');
}

/// 内置的官方实现：产物坐标读服务端索引，平台覆盖桌面三平台。
const SatelliteImplementation kOfficialSatelliteImplementation =
    SatelliteImplementation(
      id: kOfficialSatelliteImplementationId,
      name: '官方分身',
      vendor: 'LGroup 官方',
      source: SatelliteImplementationSource.builtin,
      note: '随官方构建发布；下载时按服务端登记的 SHA256 校验。',
    );

/// 当前软件可选的实现。
///
/// v1 只有官方内置实现。第三方开放时，自注册实现只能出现在「自己可见」
/// 的列表里，不进入这里，也不做市场推荐/审核流水线。
const List<SatelliteImplementation> kSatelliteImplementations =
    <SatelliteImplementation>[kOfficialSatelliteImplementation];

/// 按 id 取实现；未知返回 null（实例可能来自更新版本的客户端）。
SatelliteImplementation? satelliteImplementationById(String? id) {
  final target = (id ?? '').trim();
  if (target.isEmpty) {
    return kOfficialSatelliteImplementation;
  }
  for (final implementation in kSatelliteImplementations) {
    if (implementation.id == target) {
      return implementation;
    }
  }
  return null;
}

/// 实例引用实现 id：空与未知都按官方实现兜底展示。
///
/// 未知 id 说明实例由更新版本的客户端创建，这里不静默改写实例，只在
/// 界面上标注「未知实现」，避免把用户的选择抹掉。
String satelliteImplementationLabel(String? id) {
  final target = (id ?? '').trim();
  if (target.isEmpty || target == kOfficialSatelliteImplementationId) {
    return kOfficialSatelliteImplementation.name;
  }
  return satelliteImplementationById(target)?.name ?? '未知实现（$target）';
}

/// 从服务端产物索引清单派生官方实现的矩阵（「上传即注册」）。
///
/// 输入是 `/api/artifacts/latest` 返回的记录（`platform/arch/kind`），
/// CI 上传了什么组合，创建分身界面就能选什么。kind 维度区分
/// `agent`（无头本体）与 `app`（带界面 UI）。空清单返回空 Map，
/// 调用方应保持实现的 `indexMatrix` 为空以走静态目录兜底。
Map<String, SatellitePlatformMatrix> satelliteMatrixFromArtifacts(
  List<SatelliteArtifact> artifacts,
) {
  final result = <String, SatellitePlatformMatrix>{};
  for (final artifact in artifacts) {
    final platform = artifact.platform.trim();
    final arch = artifact.arch.trim();
    final kind = artifact.kind.trim();
    if (platform.isEmpty || arch.isEmpty || kind.isEmpty) {
      continue;
    }
    final current = result[platform];
    final previousArches = current?.arches ?? const <String>[];
    final arches = <String>[
      ...previousArches,
      if (!previousArches.contains(arch)) arch,
    ];
    final kinds = <String>[...?current?.kinds];
    if (!kinds.contains(kind)) {
      kinds.add(kind);
    }
    result[platform] = SatellitePlatformMatrix(arches: arches, kinds: kinds);
  }
  return result;
}

/// 界面上的架构文案。
String satelliteArchLabel(String arch) {
  return switch (arch.trim()) {
    'arm64' => 'arm64',
    'x64' => 'x64',
    _ => '自动（安装机自检）',
  };
}

/// 旧版「预期产物」写进实例 extra 的键。
///
/// 产物 SHA 属于实现（随构建变），不属于实例；这几个键只在编辑旧实例时
/// 清掉，不再写入。键名与 `ExpectedArtifact` 保持一致。
const List<String> kLegacyArtifactExtraKeys = <String>[
  'artifact.platform',
  'artifact.arch',
  'artifact.sha',
];

/// 生成（或更新）实例 extra 里的实现字段。
///
/// - 保留与产物无关的登记信息（例如 `rustdesk.id`）；
/// - 清掉旧版的 `artifact.*` 键；
/// - [implId] 为空按官方实现写；
/// - [arch] 为空表示「自动」，不落 arch 键。
Map<String, String> satelliteSlotExtra(
  Map<String, String> current, {
  required String implId,
  String arch = '',
}) {
  final next = <String, String>{
    for (final entry in current.entries)
      if (!kLegacyArtifactExtraKeys.contains(entry.key)) entry.key: entry.value,
  };
  next['impl'] = implId.trim().isEmpty
      ? kOfficialSatelliteImplementationId
      : implId.trim();
  final archId = arch.trim();
  if (archId.isEmpty) {
    next.remove('arch');
  } else {
    next['arch'] = archId;
  }
  return next;
}
