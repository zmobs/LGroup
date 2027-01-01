/// 应用调用输出格式，决定如何从 stdout 里取回复文本与会话 id。
///
/// - [plain]：普通文本输出，不解析会话与回复（默认）。
/// - [jsonObject]：单个 JSON 对象（`result` / `session_id`）。
/// - [opencodeEvents]：一行一个 JSON 事件（OpenCode `run --format json`）。
/// - [jsonEvents]：一行一个 JSON 事件，Claude Code 风格（WorkBuddy
///   `--output-format stream-json`：`system/init`、`assistant`、`result`）。
enum AppInvokeOutputFormat { plain, jsonObject, opencodeEvents, jsonEvents }

/// 交互回答的投递方式。
///
/// - [stdinLine]：回答写入运行中进程的 stdin（现有 CLI 行为，默认）。
/// - [resumeFallback]：不支持 stdin 交互的 CLI，收到回答后终止本轮并用
///   会话续接把回答带入下一轮。
/// - [none]：不接收交互回答。
enum AppInteractionTransport { stdinLine, resumeFallback, none }

/// 一次调用随任务下发的本机附件：由执行端下载到工作区后构造，模型/用户不能传任意路径。
class AppInvokeAttachment {
  const AppInvokeAttachment({
    required this.name,
    required this.path,
    this.contentType = '',
  });

  final String name;

  /// 执行端工作区里的绝对路径。
  final String path;
  final String contentType;
}

/// 一个受管应用对外暴露的受控调用动作。
///
/// [description] + [parameters] 就是这条动作的「调用文档」真源：模型按 JSON
/// Schema 填参数，程序/机器人共用同一份声明，不维护第二份手写文档。
///
/// 安全约束（由 `test/app_invoke_specs_test.dart` 守护）：
/// - [argvTemplate] 是参数列表，不是 shell 命令；元素为字面量或 `{param}` 占位符。
/// - 占位符名字必须出现在 [parameters] 的 `properties` 里，模型不能凭空造参数。
/// - 可执行文件永远由 `AppManagerService.resolveExecutable` 决定，模型不能传路径。
/// - 原始危险开关（`-y` / `--mcp-config` / `--settings` / 环境变量覆盖）只能作为
///   模板里的固定字面量由代码写死，不接受模型传参。
class AppInvokeSpec {
  const AppInvokeSpec({
    required this.id,
    required this.label,
    required this.description,
    required this.parameters,
    required this.argvTemplate,
    this.allowedValues = const <String, Set<String>>{},
    this.maxArgLength = 512,
    this.timeout = const Duration(seconds: 120),
    this.captureOutput = true,
    this.maxOutputBytes = 8192,
    this.waitForExit = true,
    this.write = true,
    this.scriptable = false,
    this.supportsOwnerSkipPermissions = false,
    this.supportsSessionResume = false,
    this.supportsWorkingDirectory = false,
    this.supportsProjectDirectory = false,
    this.remoteSession = false,
    this.streaming = false,
    this.interactionTransport = AppInteractionTransport.stdinLine,
    this.resumeFlag = '--resume',
    this.outputFormat = AppInvokeOutputFormat.plain,
    this.optionalArgvGroups = const <List<String>>[],
    this.flagArgvGroups = const <String, List<String>>{},
    this.attachmentArgv = const <String>[],
    this.interpreter = '',
    this.environment = const <String, String>{},
  });

  /// 全局稳定的动作 id，格式为 `<应用id>.<动作>`，例如 `workbuddy.run`。
  final String id;

  /// 界面短名称。
  final String label;

  /// 给模型与用户看的一句话说明，写清数据范围与失败语义。
  final String description;

  /// JSON Schema，与 `BotTool.parameters` 同形。
  final Map<String, dynamic> parameters;

  /// argv 模板：每个元素要么是字面量，要么是 `{param}` 占位符。
  final List<String> argvTemplate;

  /// 执行端二次校验用的参数白名单；留空时从 [parameters] 的 `enum` 读取。
  ///
  /// 这样 schema 是模型可见的唯一真源，执行端校验不另写一份。
  final Map<String, Set<String>> allowedValues;

  /// 字符串参数的长度兜底上限，即使 schema 没写 maxLength 也生效。
  final int maxArgLength;

  final Duration timeout;

  /// 是否读取输出。GUI 应用只启动时可为 false。
  final bool captureOutput;

  /// stdout / stderr 各自的截断上限（字节）。
  final int maxOutputBytes;

  /// 是否等待进程退出。false 表示只启动，不收集退出码。
  final bool waitForExit;

  /// 启动外部程序会改动本机状态，默认按写操作走本机确认。
  final bool write;

  /// 外部应用能力一律不进只读脚本沙箱。
  final bool scriptable;

  /// 是否允许本机 owner 在「应用」页开启 `-y`。
  ///
  /// 模型永远不能传这个开关；默认关闭。
  final bool supportsOwnerSkipPermissions;

  /// 是否支持续接本机 CLI 会话（owner 设置 + 上次 session_id）。
  ///
  /// 模型永远不能传 session id；默认关闭。
  final bool supportsSessionResume;

  /// 是否在 owner 设置的工作目录里执行（如 `wrangler deploy` 需要
  /// wrangler.toml 所在目录）。
  ///
  /// 目录只能由本机 owner 在「应用」页设置，模型与远程请求者都不能传路径；
  /// 未设置或目录不存在时调用规范失败。默认关闭。
  final bool supportsWorkingDirectory;

  /// 是否可以在协作主题解析出的项目目录里执行（可选）。
  ///
  /// 目录由执行端按主题的 projectId 解析，模型与请求者都不能传路径；
  /// 解析不到时退回本机运行选项，再退回进程默认目录。默认关闭。
  final bool supportsProjectDirectory;

  /// 是否显式适配「远程应用会话」：文本进、文本出、可对话的 CLI 动作。
  ///
  /// 这是动作级的唯一入口标记；只有具备自身模型与多轮能力的 CLI 应用
  /// （当前 OpenCode / WorkBuddy）才标记。远程应用会话还要求
  /// [supportsSessionResume]、[supportsProjectDirectory] 与 `instruction` 必填。
  final bool remoteSession;

  /// 是否声明有可归一化的行式事件流（分身对话 §6.1）。
  ///
  /// 只有实测确认的事件流才开：开启后执行端逐行读 stdout，把事件映射成
  /// `thinking / tool_call / working` 进度帧；关闭时只发粗粒度 running → done。
  /// 标签或 remoteSession 都不代表流式，必须逐动作声明。
  final bool streaming;

  /// 交互回答的投递方式；默认 [AppInteractionTransport.stdinLine]，
  /// 保持现有 CLI 的 stdin 交互行为不变。
  final AppInteractionTransport interactionTransport;

  /// 续接会话时追加的开关；默认 `--resume`（WorkBuddy），
  /// OpenCode 使用 `--session`。只在 [supportsSessionResume] 为 true 时生效。
  final String resumeFlag;

  /// stdout 的解析格式；决定回复文本与 session id 如何提取。
  final AppInvokeOutputFormat outputFormat;

  /// 可选参数组：组内占位符都有非空值时整组追加，否则整组省略。
  ///
  /// 用于可选开关（如 `-m {model}`）：未填时不能留下悬空的 flag。
  final List<List<String>> optionalArgvGroups;

  /// 布尔开关参数 → 该参数为 true 时追加的字面量片段（如 `auto: ['--auto']`）。
  ///
  /// 参数仍必须是 schema 里声明的 boolean 字段，开关本身由代码写死，
  /// UI 只决定开/关；高风险开关在 schema 的 `x-lgroup.risk` 标出。
  final Map<String, List<String>> flagArgvGroups;

  /// 原生附件参数模板：有附件时对每个附件渲染一次并追加到 argv，如
  /// OpenCode `['-f', '{path}']`、Qoder CN `['--attachment', '{path}']`。
  ///
  /// 可用占位符只有 `{path}` / `{name}` / `{contentType}`；留空表示在指令后
  /// 追加附件清单，由应用的读文件工具自行查看。路径只能来自执行端下载结果。
  final List<String> attachmentArgv;

  /// 入口是脚本时使用的解释器（例如 Node CLI 用 `node`）；空串表示直接执行。
  ///
  /// 只在解析到的入口确实需要解释器时生效（`.exe` / `.cmd` / `.bat` 等直接启动）。
  final String interpreter;

  /// 受控调用固定注入的环境变量；代码写死，不接受模型或界面输入。
  final Map<String, String> environment;

  static final RegExp _placeholderPattern = RegExp(
    r'\{([A-Za-z_][A-Za-z0-9_]*)\}',
  );

  /// schema `properties` 里声明的参数名。
  Set<String> get parameterNames {
    final properties = parameters['properties'];
    if (properties is! Map) {
      return const <String>{};
    }
    return properties.keys.whereType<String>().toSet();
  }

  /// argv 模板里出现的所有占位符名字。
  Set<String> get placeholders {
    final result = <String>{};
    for (final token in argvTemplate) {
      for (final match in _placeholderPattern.allMatches(token)) {
        final name = match.group(1);
        if (name != null) {
          result.add(name);
        }
      }
    }
    return result;
  }

  /// 参数白名单：优先用 [allowedValues] 的显式覆盖，否则读 schema 的 `enum`。
  Set<String> allowedValuesFor(String parameter) {
    final explicit = allowedValues[parameter];
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    final properties = parameters['properties'];
    if (properties is! Map) {
      return const <String>{};
    }
    final schema = properties[parameter];
    if (schema is! Map) {
      return const <String>{};
    }
    final values = schema['enum'];
    if (values is List) {
      return values.whereType<String>().toSet();
    }
    // 数组参数的白名单写在 items.enum 里（如 WorkBuddy 的 allowedTools）。
    final items = schema['items'];
    if (items is Map && items['enum'] is List) {
      return (items['enum'] as List).whereType<String>().toSet();
    }
    return const <String>{};
  }

  /// 替换 argv 模板里的占位符；调用方必须先完成参数校验。
  List<String> renderArgv(Map<String, String> values) {
    return <String>[
      for (final token in argvTemplate)
        token.replaceAllMapped(_placeholderPattern, (match) {
          final name = match.group(1) ?? '';
          return values[name] ?? match.group(0)!;
        }),
    ];
  }

  /// 渲染可选参数组：只有组内的占位符都有非空值时才追加整组。
  List<String> renderOptionalArgv(Map<String, String> values) {
    final result = <String>[];
    for (final group in optionalArgvGroups) {
      if (group.isEmpty) {
        continue;
      }
      final names = <String>{};
      for (final token in group) {
        for (final match in _placeholderPattern.allMatches(token)) {
          final name = match.group(1);
          if (name != null) {
            names.add(name);
          }
        }
      }
      if (names.isEmpty ||
          names.any((name) => (values[name] ?? '').trim().isEmpty)) {
        continue;
      }
      for (final token in group) {
        result.add(
          token.replaceAllMapped(_placeholderPattern, (match) {
            final name = match.group(1) ?? '';
            return values[name] ?? match.group(0)!;
          }),
        );
      }
    }
    return result;
  }

  /// 渲染布尔开关：参数值为 true 时追加声明的字面量片段。
  List<String> renderFlagArgv(Map<String, dynamic> args) {
    final result = <String>[];
    for (final entry in flagArgvGroups.entries) {
      if (args[entry.key] != true) {
        continue;
      }
      result.addAll(entry.value);
    }
    return result;
  }

  /// 渲染原生附件参数：对每个附件把 [attachmentArgv] 展开一次并追加到 argv。
  List<String> renderAttachmentArgv(List<AppInvokeAttachment> attachments) {
    final result = <String>[];
    if (attachments.isEmpty || attachmentArgv.isEmpty) {
      return result;
    }
    for (final attachment in attachments) {
      for (final token in attachmentArgv) {
        result.add(
          token.replaceAllMapped(_placeholderPattern, (match) {
            return switch (match.group(1) ?? '') {
              'path' => attachment.path,
              'name' => attachment.name,
              'contentType' => attachment.contentType,
              _ => match.group(0)!,
            };
          }),
        );
      }
    }
    return result;
  }

  /// 读取单个参数的 schema；不存在时返回 null。
  Map<String, dynamic>? schemaFor(String parameter) {
    final properties = parameters['properties'];
    if (properties is! Map) {
      return null;
    }
    final schema = properties[parameter];
    if (schema is! Map) {
      return null;
    }
    return <String, dynamic>{
      for (final entry in schema.entries) '${entry.key}': entry.value,
    };
  }

  /// 可选参数组里出现的全部占位符名。
  Set<String> get optionalPlaceholders {
    final result = <String>{};
    for (final group in optionalArgvGroups) {
      for (final token in group) {
        for (final match in _placeholderPattern.allMatches(token)) {
          final name = match.group(1);
          if (name != null) {
            result.add(name);
          }
        }
      }
    }
    return result;
  }
}

/// 一次应用调用的结果分类。
///
/// [notInstalled] 是一等公民的规范失败：调用方据此提示用户去安装，不抛异常、
/// 不自动安装、不写错误日志。
enum AppInvokeOutcome {
  launched,
  notInstalled,
  unsupported,
  invalidArguments,
  denied,
  failed,
  timedOut,

  /// 执行端收到取消帧并终止进程树（§6.1）。
  canceled,
}

/// 一次应用调用的结果。
class AppInvokeResult {
  const AppInvokeResult({
    required this.outcome,
    required this.message,
    required this.elapsed,
    this.exitCode,
    this.stdout = '',
    this.stderr = '',
    this.sessionId = '',
    this.reply = '',
  });

  final AppInvokeOutcome outcome;
  final String message;
  final Duration elapsed;
  final int? exitCode;
  final String stdout;
  final String stderr;

  /// 本次调用产生/续接的会话 id（支持会话续接的动作才有）。
  ///
  /// 远程应用会话把它回传给服务端，由服务端按任务保存，下一轮再带下来。
  final String sessionId;

  /// 面向会话的回复文本：按动作声明的 [AppInvokeOutputFormat] 从 stdout
  /// 提取；提取不到时为空串，由调用方决定回落到原始输出。
  final String reply;

  /// [launched] 涵盖「只启动」与「等待退出且正常结束」两种成功情形。
  bool get ok => outcome == AppInvokeOutcome.launched;
}
