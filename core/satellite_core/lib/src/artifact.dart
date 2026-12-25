/// 分身产物：服务端（Worker）`/api/artifacts/latest` 返回的一条记录。
///
/// 只保存展示与比对需要的字段。服务端按 `(platform, arch, kind)` 每组只保留
/// 一份「当前最新」，所以这里不处理历史版本。
class SatelliteArtifact {
  const SatelliteArtifact({
    required this.platform,
    required this.arch,
    required this.kind,
    required this.sha,
    required this.file,
    required this.size,
    required this.sha256,
    required this.builtAt,
    required this.runner,
  });

  /// 平台 id，与 `kTerminalPlatforms` / 名额的 `platform` 同口径（macos / linux）。
  final String platform;

  /// 架构：`arm64` / `x64`。产物不能跨架构复用（`dart compile exe` 不交叉编译）。
  final String arch;

  /// 产物种类：`agent`（分身本体，必需）或 `app`（带界面的前端，可选）。
  final String kind;

  /// 完整提交号。
  final String sha;

  /// 桶里的文件名（带 `.zip` / `.tar.gz`）。
  final String file;

  /// 字节数；服务端没给时为 0。
  final int size;

  /// 上传方算的 SHA256；空串表示服务端没收到或校验不通过。
  final String sha256;

  /// 构建时间（毫秒时间戳）；0 表示服务端没给。
  final int builtAt;

  /// 构建镜像（Linux 用来记录 glibc 基线），可能为空。
  final String runner;

  bool get isApp => kind == 'app';

  bool get isAgent => kind == 'agent';

  /// 界面上显示的短提交号；不足 7 位时原样返回。
  String get shortSha => sha.length <= 7 ? sha : sha.substring(0, 7);

  DateTime? get builtAtTime =>
      builtAt > 0 ? DateTime.fromMillisecondsSinceEpoch(builtAt) : null;

  /// 解析单条记录；字段缺失或类型不符返回 null。
  ///
  /// 一条坏数据只丢它自己，不能让整张平台卡片变成「读取失败」。
  static SatelliteArtifact? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final platform = value['platform'];
    final arch = value['arch'];
    final kind = value['kind'];
    final sha = value['sha'];
    final file = value['file'];
    if (platform is! String || platform.isEmpty) {
      return null;
    }
    if (arch is! String || arch.isEmpty) {
      return null;
    }
    if (kind is! String || kind.isEmpty) {
      return null;
    }
    if (sha is! String || sha.isEmpty) {
      return null;
    }
    if (file is! String || file.isEmpty) {
      return null;
    }
    final size = value['size'];
    final builtAt = value['builtAt'];
    return SatelliteArtifact(
      platform: platform,
      arch: arch,
      kind: kind,
      sha: sha,
      file: file,
      size: size is num ? size.toInt() : 0,
      sha256: value['sha256'] is String ? value['sha256'] as String : '',
      builtAt: builtAt is num ? builtAt.toInt() : 0,
      runner: value['runner'] is String ? value['runner'] as String : '',
    );
  }
}

/// 一个平台在产物服务上的就绪情况，供平台卡片头部展示。
///
/// [known] 区分「读到了，确实没有」和「没读到，不知道」——把服务端不可达显示成
/// 「尚未上传」会让人以为 CI 没出包而去重跑一遍构建。
class PlatformArtifacts {
  const PlatformArtifacts({this.agent, this.app, this.known = true});

  /// 无头分身本体（`kind=agent`）。
  final SatelliteArtifact? agent;

  /// 带界面的分身（`kind=app`，目前只有 macOS 有）。
  final SatelliteArtifact? app;

  final bool known;

  bool get hasAny => agent != null || app != null;

  /// 卡片头部那一行文案。口径集中在这个纯函数里，测试逐条锁死。
  String describe() {
    if (!known) {
      return '产物：未知（没能连上产物服务）';
    }
    final agent = this.agent;
    if (agent == null) {
      final app = this.app;
      if (app == null) {
        return '产物：尚未上传';
      }
      return '产物：仅界面版 ${app.shortSha} · ${stamp(app)}';
    }
    final parts = <String>['产物：${agent.shortSha}', stamp(agent), agent.arch];
    if (app != null) {
      parts.add('含界面版');
    }
    return parts.join(' · ');
  }

  /// `MM-dd HH:mm`（本地时区）；构建时间缺失时给一句话而不是编一个日期。
  static String stamp(SatelliteArtifact artifact) {
    final time = artifact.builtAtTime;
    if (time == null) {
      return '时间未知';
    }
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

/// 从设备上报的版本标签里取出提交号：`0.1.0+abc1234.20261213` → `abc1234`。
///
/// 分身握手帧的 `device.version` 就是 `AgentBuildInfo.label`。没有注入提交号的
/// 旧构建（只报 `0.1.0`）返回空串——这时不能猜，界面按「版本不可比」处理。
String runningCommitOf(String versionLabel) {
  final plus = versionLabel.indexOf('+');
  if (plus < 0 || plus + 1 >= versionLabel.length) {
    return '';
  }
  final rest = versionLabel.substring(plus + 1);
  final dot = rest.indexOf('.');
  final segment = (dot < 0 ? rest : rest.substring(0, dot)).trim();
  if (segment.isEmpty) {
    return '';
  }
  // `-dirty` 在日期之后，这里已经截掉了；仍防御式处理 `1.2.3+abc1234-dirty`。
  final dash = segment.indexOf('-');
  final sha = (dash < 0 ? segment : segment.substring(0, dash)).trim();
  return sha;
}

/// 从设备上报的版本标签里取出构建日期：`0.1.0+abc1234.20261213` → 2026-12-13。
///
/// 日期段由构建脚本按 UTC 注入（`-DDOBUILDER_BUILD_TIME`）。没有日期段的旧构建
/// （只报 `0.1.0`）返回 null——界面显示「未上报」，不要拿今天兜底。
DateTime? buildDateOf(String versionLabel) {
  final plus = versionLabel.indexOf('+');
  if (plus < 0 || plus + 1 >= versionLabel.length) {
    return null;
  }
  final rest = versionLabel.substring(plus + 1);
  final dot = rest.indexOf('.');
  if (dot < 0 || dot + 1 >= rest.length) {
    return null;
  }
  var date = rest.substring(dot + 1).trim();
  final dash = date.indexOf('-');
  if (dash >= 0) {
    date = date.substring(0, dash);
  }
  if (date.length < 8) {
    return null;
  }
  final digits = date.substring(0, 8);
  if (!RegExp(r'^\d{8}$').hasMatch(digits)) {
    return null;
  }
  final year = int.parse(digits.substring(0, 4));
  final month = int.parse(digits.substring(4, 6));
  final day = int.parse(digits.substring(6, 8));
  if (year < 2000 || month < 1 || month > 12 || day < 1 || day > 31) {
    return null;
  }
  return DateTime(year, month, day);
}

/// 设备行上的「和本平台最新产物不一致」提示；一致、不可比或没有产物时返回空串。
///
/// 只比前 7 位：服务端索引里存的是完整 SHA，设备上报的是 `AgentBuildInfo.shortSha`。
/// 这里刻意不说「落后」——设备可能跑着比产物更新的本地构建，只说「产物是哪个」。
String buildDriftHint({
  required String versionLabel,
  required SatelliteArtifact? latest,
}) {
  if (latest == null) {
    return '';
  }
  final running = runningCommitOf(versionLabel);
  if (running.isEmpty) {
    return '';
  }
  final runningShort = running.length <= 7 ? running : running.substring(0, 7);
  if (runningShort == latest.shortSha) {
    return '';
  }
  return '产物 ${latest.shortSha}';
}
