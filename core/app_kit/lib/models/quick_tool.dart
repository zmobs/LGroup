enum QuickToolKind {
  script,
  opencodeCleaner,
  plugin,

  /// 跳转到一个一级导航分区（如「音乐」），不依赖插件 id。
  section,

  /// 开关应用级左右双屏：左栏继续切换分区，右栏固定一个分区。
  dualScreen,

  /// 截屏选区并把截图保存进资料库（或复制到剪贴板）。
  screenshot,
}

/// 顶部快捷入口入口的定义。
///
/// 内置入口（如「双屏」「文件浏览」）通过 [builtIn] 标记，不能修改或删除；
/// 脚本入口只保存脚本路径、参数和运行方式，具体执行交给 ScriptRunner。
class QuickTool {
  const QuickTool({
    required this.id,
    required this.iconKey,
    required this.label,
    required this.kind,
    this.builtIn = false,
    this.pinned = false,
    this.scriptPath = '',
    this.arguments = const [],
    this.workingDirectory,
    this.runInBackground = true,
    this.artifactPattern = '',
    this.pluginId,
    this.sectionId,
    this.environment = const {},
    this.available = true,
    this.unavailableReason = '',
  });

  final String id;
  final String iconKey;
  final String label;
  final QuickToolKind kind;
  final bool builtIn;

  /// 固定入口：恒排快捷栏第一个独立分组，不可禁用、编辑或移除。
  ///
  /// 与 [builtIn] 区分：其它内置入口仍可由用户在管理弹窗里关闭。
  final bool pinned;
  final String scriptPath;
  final List<String> arguments;
  final String? workingDirectory;
  final bool runInBackground;

  /// 脚本成功后要提示的产物路径，支持通配符（见 ArtifactResolver）。
  ///
  /// 打包脚本每次输出的目录带时间戳，写死路径隔天就失效，所以允许写
  /// `dist\debug\admin\*\geo_client_admin.exe` 这种通配符：运行成功后
  /// 解析出最新的那个文件，任务记录里就能一键打开它。
  final String artifactPattern;

  /// [QuickToolKind.plugin] 入口指向的插件 id。
  final String? pluginId;

  /// [QuickToolKind.section] 入口指向的一级导航分区 id（`NavSectionId.name`）。
  final String? sectionId;

  /// 执行时额外注入的环境变量（如构建环境的 `vars`）。
  final Map<String, String> environment;

  /// 当前是否可用；由 [QuickToolsService] 按本机安装态与账号插件清单实时计算，
  /// 不落盘。插件类入口在账号已启用但本机未安装 / 已停用 / 不兼容时为 false。
  final bool available;

  /// 不可用时的原因，用于悬停提示；可用时为空串。
  final String unavailableReason;

  String get argumentsLine => formatArguments(arguments);

  QuickTool copyWith({
    String? id,
    String? iconKey,
    String? label,
    QuickToolKind? kind,
    bool? builtIn,
    bool? pinned,
    String? scriptPath,
    List<String>? arguments,
    String? workingDirectory,
    bool? runInBackground,
    String? artifactPattern,
    String? pluginId,
    String? sectionId,
    Map<String, String>? environment,
    bool? available,
    String? unavailableReason,
  }) {
    return QuickTool(
      id: id ?? this.id,
      iconKey: iconKey ?? this.iconKey,
      label: label ?? this.label,
      kind: kind ?? this.kind,
      builtIn: builtIn ?? this.builtIn,
      pinned: pinned ?? this.pinned,
      scriptPath: scriptPath ?? this.scriptPath,
      arguments: arguments ?? this.arguments,
      workingDirectory: workingDirectory ?? this.workingDirectory,
      runInBackground: runInBackground ?? this.runInBackground,
      artifactPattern: artifactPattern ?? this.artifactPattern,
      pluginId: pluginId ?? this.pluginId,
      sectionId: sectionId ?? this.sectionId,
      environment: environment ?? this.environment,
      available: available ?? this.available,
      unavailableReason: unavailableReason ?? this.unavailableReason,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'iconKey': iconKey,
      'label': label,
      'kind': kind.name,
      'scriptPath': scriptPath,
      'arguments': arguments,
      'workingDirectory': workingDirectory,
      'runInBackground': runInBackground,
      'artifactPattern': artifactPattern,
      'pluginId': pluginId,
      'sectionId': sectionId,
      if (environment.isNotEmpty) 'environment': environment,
    };
  }

  factory QuickTool.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final rawIcon = json['iconKey'];
    final rawLabel = json['label'];
    final rawKind = json['kind'];
    final rawPath = json['scriptPath'];
    final rawArguments = json['arguments'];
    final rawWorkingDirectory = json['workingDirectory'];
    final rawBackground = json['runInBackground'];
    final rawArtifactPattern = json['artifactPattern'];
    final rawPluginId = json['pluginId'];
    final rawSectionId = json['sectionId'];
    final rawEnvironment = json['environment'];

    final arguments = <String>[];
    if (rawArguments is List) {
      for (final item in rawArguments) {
        if (item is String && item.isNotEmpty) {
          arguments.add(item);
        }
      }
    }
    final environment = <String, String>{};
    if (rawEnvironment is Map) {
      rawEnvironment.forEach((key, value) {
        if (key is String && value is String && key.trim().isNotEmpty) {
          environment[key.trim()] = value;
        }
      });
    }

    return QuickTool(
      id: rawId is String && rawId.trim().isNotEmpty
          ? rawId
          : DateTime.now().microsecondsSinceEpoch.toString(),
      iconKey: rawIcon is String && rawIcon.isNotEmpty ? rawIcon : 'play',
      label: rawLabel is String ? rawLabel : '',
      kind: switch (rawKind) {
        'opencodeCleaner' => QuickToolKind.opencodeCleaner,
        'plugin' => QuickToolKind.plugin,
        'section' => QuickToolKind.section,
        'dualScreen' => QuickToolKind.dualScreen,
        'screenshot' => QuickToolKind.screenshot,
        _ => QuickToolKind.script,
      },
      scriptPath: rawPath is String ? rawPath : '',
      arguments: arguments,
      workingDirectory:
          rawWorkingDirectory is String && rawWorkingDirectory.trim().isNotEmpty
          ? rawWorkingDirectory
          : null,
      runInBackground: rawBackground is bool ? rawBackground : true,
      artifactPattern: rawArtifactPattern is String
          ? rawArtifactPattern.trim()
          : '',
      pluginId: rawPluginId is String && rawPluginId.trim().isNotEmpty
          ? rawPluginId
          : null,
      sectionId: rawSectionId is String && rawSectionId.trim().isNotEmpty
          ? rawSectionId
          : null,
      environment: environment,
    );
  }
}

/// 解析脚本参数输入框：空格分隔，支持用双引号包住带空格的参数。
List<String> splitArguments(String input) {
  final arguments = <String>[];
  final buffer = StringBuffer();
  var quoted = false;
  for (var index = 0; index < input.length; index++) {
    final char = input[index];
    if (char == '"') {
      quoted = !quoted;
      continue;
    }
    if (!quoted && (char == ' ' || char == '\t')) {
      if (buffer.isNotEmpty) {
        arguments.add(buffer.toString());
        buffer.clear();
      }
      continue;
    }
    buffer.write(char);
  }
  if (buffer.isNotEmpty) {
    arguments.add(buffer.toString());
  }
  return arguments;
}

/// 把参数列表还原成可编辑的一行文本，含空格的参数加双引号。
String formatArguments(List<String> arguments) {
  return arguments
      .map((argument) => argument.contains(' ') ? '"$argument"' : argument)
      .join(' ');
}
