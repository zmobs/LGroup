import 'terminal_platforms.dart';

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

  bool get isBuiltin => source == SatelliteImplementationSource.builtin;

  /// 内置实现的产物坐标来自服务端索引（`/api/artifacts/latest`）。
  bool get usesServerIndex => isBuiltin;

  /// 支持的平台（桌面三平台口径，见 [kSatelliteTerminalPlatforms]）。
  Set<String> get platforms {
    if (usesServerIndex) {
      return <String>{
        for (final platform in kSatelliteTerminalPlatforms) platform.id,
      };
    }
    return <String>{for (final ref in artifactRefs) ref.platform};
  }

  /// 某平台下实现可安装的架构；空列表表示该平台不受支持。
  List<String> archesFor(String platform) {
    final id = platform.trim();
    if (usesServerIndex) {
      return kSatellitePlatformArches[id] ?? const <String>[];
    }
    return <String>[
      for (final ref in artifactRefs)
        if (ref.platform == id && ref.arch.trim().isNotEmpty) ref.arch.trim(),
    ];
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
}

/// 分身平台 → 官方实现已有的产物架构。
///
/// 与 `lg-server/src/artifacts.ts` 的 `COMBOS` 对应：macOS 与 Linux 双架构，
/// Windows 目前只有 x64。新增架构时两边一起改。
const Map<String, List<String>> kSatellitePlatformArches =
    <String, List<String>>{
      'windows': <String>['x64'],
      'macos': <String>['arm64', 'x64'],
      'linux': <String>['x64', 'arm64'],
    };

/// 内置的官方实现：产物坐标读服务端索引，平台覆盖桌面三平台。
const SatelliteImplementation kOfficialSatelliteImplementation =
    SatelliteImplementation(
      id: kOfficialSatelliteImplementationId,
      name: '官方分身',
      vendor: 'DoBuilder 官方',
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
