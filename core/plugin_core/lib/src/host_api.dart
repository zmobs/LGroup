/// 插件可调用的 Host API 目录（纯 Dart，无执行体）。
///
/// 这里只描述「有哪些动作、参数、返回、权限与约束」，真正实现仍在 Flutter 宿主
/// （`PluginUiActionRegistry`）。目录用于：
///
/// - 生成插件 SDK 文档与 `pluginctl docs`；
/// - 宿主加载/安装时展示动作说明；
/// - 漂移测试：每个已注册的宿主动作都必须在这里有声明，权限/超时/官方专属
///   标记也要与实现一致。
///
/// 新增宿主动作时先加 spec，再实现 handler，最后补测试。
library;

import 'plugin_access.dart';

/// 一条 Host API 动作的契约描述。
final class PluginHostActionSpec {
  const PluginHostActionSpec({
    required this.id,
    required this.group,
    required this.summary,
    this.params = const <String, Object?>{},
    this.returns = const <String, String>{},
    this.permissions = const <String>{},
    this.access = const PluginActionAccess(),
    this.timeoutSeconds,
    this.apiVersion = 1,
  });

  /// 动作 id，也就是 `manifest.uses` / `ui.json` 里写的字符串。
  final String id;

  /// 文档分组（`ui` / `sqlite` / `system` ...）。
  final String group;

  final String summary;

  /// JSON Schema 形式的参数定义；只作为开发者参考与文档，宿主目前不统一校验。
  final Map<String, Object?> params;

  /// 返回字段说明：`state.xxx` / `form.xxx` → 含义。
  final Map<String, String> returns;

  /// 必需的 `manifest.permissions`；空集合表示没有权限要求。
  final Set<String> permissions;

  /// 调用方策略：发布者 / 插件 id / 信任级别 / 入口 / 额外能力。
  final PluginActionAccess access;

  /// 动作在页面里的超时；null 表示用页面默认 10 秒。
  final int? timeoutSeconds;

  final int apiVersion;

  Map<String, Object?> toJson() {
    final accessJson = access.toJson();
    return <String, Object?>{
      'id': id,
      'group': group,
      'summary': summary,
      'params': params,
      'returns': returns,
      if (permissions.isNotEmpty) 'permissions': permissions.toList()..sort(),
      if (accessJson.isNotEmpty) 'access': accessJson,
      if (timeoutSeconds != null) 'timeoutSeconds': timeoutSeconds,
      'apiVersion': apiVersion,
    };
  }
}

PluginHostActionSpec _spec(
  String id, {
  required String group,
  required String summary,
  Map<String, Object?> properties = const <String, Object?>{},
  List<String> required = const <String>[],
  Map<String, String> returns = const <String, String>{},
  Set<String> permissions = const <String>{},
  PluginActionAccess access = const PluginActionAccess(),
  int? timeoutSeconds,
  int apiVersion = 1,
}) {
  return PluginHostActionSpec(
    id: id,
    group: group,
    summary: summary,
    params: <String, Object?>{
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': true,
    },
    returns: returns,
    permissions: permissions,
    access: access,
    timeoutSeconds: timeoutSeconds,
    apiVersion: apiVersion,
  );
}

Map<String, Object?> _str([String? description]) => <String, Object?>{
  'type': 'string',
  if (description != null) 'description': description,
};

Map<String, Object?> _int([String? description]) => <String, Object?>{
  'type': 'integer',
  if (description != null) 'description': description,
};

Map<String, Object?> _bool([String? description]) => <String, Object?>{
  'type': 'boolean',
  if (description != null) 'description': description,
};

Map<String, Object?> _array(
  String description, {
  Map<String, Object?>? items,
}) => <String, Object?>{
  'type': 'array',
  'description': description,
  if (items != null) 'items': items,
};

Map<String, Object?> _object(String description) => <String, Object?>{
  'type': 'object',
  'description': description,
};

/// 允许由插件作为能力提供者实现的宿主动作 id。
///
/// 插件在 `manifest.provides` 里声明这些动作，并在自己的 `manifest.actions` /
/// 脚本里实现同名动作；调用方仍按原动作 id 调用，由宿主解析并路由到选中的
/// 提供者（多个提供者时让用户选择，没有插件提供者时回落到宿主内置实现）。
const Set<String> kPluginProvidedActions = <String>{
  'calendar.workday',
  'browser.open',
  'media.ffmpeg.status',
  'media.ffmpeg.install',
  'media.probe',
  'media.transcode.start',
  'media.transcode.status',
  'media.transcode.cancel',
};

PluginHostActionSpec? pluginHostActionById(String id) {
  for (final spec in kPluginHostActions) {
    if (spec.id == id) {
      return spec;
    }
  }
  return null;
}

/// 所有 Host API 动作，按分组顺序排列。
final List<PluginHostActionSpec>
kPluginHostActions = List<PluginHostActionSpec>.unmodifiable(<
  PluginHostActionSpec
>[
  // ------------------------------------------------------------- calendar
  _spec(
    'calendar.dataset.fetch',
    group: 'calendar',
    summary:
        '读取宿主已验签的日历数据集（holidays / workdays / coverage / timezone）；'
        '只允许官方插件调用，网络与验签都在宿主完成。',
    properties: <String, Object?>{
      'datasetId': _str('数据集 id，例如 cn-workday'),
      'refresh': _bool('是否先触发一次本机采集或分发同步'),
    },
    required: <String>['datasetId'],
    returns: <String, String>{
      'state.dataset': '已验签的数据集对象（id / version / timezone / coverage / holidays / workdays）',
      'state.source': 'dataset',
    },
    access: const PluginActionAccess(publishers: <String>{'com.dobuilder'}),
    timeoutSeconds: 60,
  ),
  _spec(
    'calendar.workday',
    group: 'calendar',
    summary:
        '工作日业务能力（可由插件实现并声明在 manifest.provides）：按 calendarId 区分区域，'
        '支持 describe / snapshot / classify。',
    properties: <String, Object?>{
      'op': _str('操作：describe / snapshot / classify'),
      'calendarId': _str('日历 id，例如 cn-workday'),
      'from': _str('classify 起始日期 yyyy-MM-dd'),
      'to': _str('classify 结束日期 yyyy-MM-dd'),
      'refresh': _bool('snapshot 时是否强制刷新'),
    },
    required: <String>['op'],
    returns: <String, String>{
      'state.calendars': 'describe 返回的可用日历列表',
      'state.calendarId': '日历 id',
      'state.days': 'snapshot / classify 返回的日期分类映射',
    },
    access: const PluginActionAccess(publishers: <String>{'com.dobuilder'}),
    timeoutSeconds: 30,
  ),

  // ---------------------------------------------------------------- ui
  _spec(
    'ui.close',
    group: 'ui',
    summary: '关闭当前插件页（宿主内建，不需要注册实现）。',
    returns: <String, String>{'close': '宿主收到后关闭页面'},
  ),
  _spec(
    'ui.cancel',
    group: 'ui',
    summary: '取消在途动作或常驻 job（宿主内建）。',
    properties: <String, Object?>{
      'job': _str('要取消的 job id'),
      'action': _str('要取消的动作 id'),
      'params': _object('只取消参数完全相同的调用'),
    },
  ),
  _spec(
    'ui.set_form',
    group: 'ui',
    summary:
        '把参数字段写入 form，用于按钮打开弹窗等纯页面交互（宿主内建）；'
        '键名就是字段名，带点的键写嵌套字段。',
  ),
  _spec(
    'ui.set_busy',
    group: 'ui',
    summary: '设置/清除页面手动忙碌态（宿主内建）。',
    properties: <String, Object?>{
      'value': _bool('目标忙碌态，缺省 true'),
    },
  ),
  _spec(
    'plugin.reload',
    group: 'ui',
    summary: '重新加载页面：静态页重跑 onLoad，脚本 UI 重跑 onLoad + render（宿主内建）。',
  ),
  _spec(
    'ui.navigate',
    group: 'ui',
    summary: '脚本 UI 内打开下一个页面：快照当前页后以新 page/params 重跑 onLoad + render（宿主内建）。',
    properties: <String, Object?>{
      'page': _str('页面名，落在 ctx.meta.page'),
      'params': _object('页面参数，落在 ctx.meta.params'),
    },
  ),
  _spec('ui.back', group: 'ui', summary: '回到上一个页面，恢复它的组件树、state 与 form（宿主内建）。'),
  _spec(
    'ui.pick_file',
    group: 'ui',
    summary: '弹出系统文件/目录选择器，返回用户选中的路径。',
    properties: <String, Object?>{
      'title': _str('对话框标题'),
      'extensions': _array('允许的扩展名，如 ["db","sqlite"]', items: _str()),
      'multiple': _bool('是否多选'),
      'directory': _bool('是否选择目录'),
      'initialDirectory': _str('初始目录'),
    },
    returns: <String, String>{
      'state.pickedCancelled': '用户是否取消',
      'state.pickedPath': '第一个选中路径',
      'state.pickedPaths': '全部选中路径',
      'state.pickedName': '第一个路径的文件名',
      'state.pickedCount': '选中数量',
    },
    permissions: const <String>{'files'},
    timeoutSeconds: 600,
  ),
  _spec(
    'ui.save_file',
    group: 'ui',
    summary: '弹出系统保存对话框，只返回目标路径，不写文件。',
    properties: <String, Object?>{
      'title': _str('对话框标题'),
      'fileName': _str('建议文件名'),
      'extensions': _array('允许的扩展名', items: _str()),
      'initialDirectory': _str('初始目录'),
    },
    returns: <String, String>{
      'state.pickedCancelled': '用户是否取消',
      'state.pickedPath': '目标路径',
      'state.pickedName': '目标文件名',
    },
    permissions: const <String>{'files'},
    timeoutSeconds: 600,
  ),
  _spec(
    'files.data.resolve',
    group: 'files',
    summary:
        '把相对应用数据目录的路径解析为绝对路径（路径不能越出数据目录）；'
        '仅官方插件可调用，用于访问随应用升级保留的旧数据目录。',
    properties: <String, Object?>{
      'relativePath': _str('相对应用数据目录的路径，如 music_data/music.db'),
    },
    required: <String>['relativePath'],
    returns: <String, String>{
      'state.path': '解析后的绝对路径',
      'state.exists': '路径是否存在',
      'state.isDirectory': '是否为目录（不存在时为 false）',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'files.data.list',
    group: 'files',
    summary: '列出应用数据目录内某个目录的子项（路径不能越出数据目录）；仅官方插件可调用。',
    properties: <String, Object?>{
      'relativePath': _str('相对应用数据目录的目录路径；省略表示数据目录根'),
      'recursive': _bool('是否递归列出，默认 false'),
    },
    returns: <String, String>{
      'state.entries': '数组：name / relativePath / isDirectory / sizeBytes',
      'state.count': '条目数量',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 60,
  ),
  _spec(
    'files.data.rename',
    group: 'files',
    summary:
        '重命名或移动应用数据目录内的文件/目录（两端都不能越出数据目录）；'
        '目标已存在时拒绝。仅官方插件可调用。',
    properties: <String, Object?>{
      'relativePath': _str('源路径，相对应用数据目录'),
      'newRelativePath': _str('目标路径，相对应用数据目录'),
    },
    required: <String>['relativePath', 'newRelativePath'],
    returns: <String, String>{
      'state.renamed': '是否完成重命名',
      'state.fromRelativePath': '源相对路径',
      'state.toRelativePath': '目标相对路径',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 60,
  ),

  // -------------------------------------------------------------- motto
  _spec(
    'motto.load',
    group: 'motto',
    summary: '读取座右铭配置。',
    returns: <String, String>{
      'form.mottos': '座右铭列表',
      'form.intervalSeconds': '切换间隔（秒）',
      'form.fontFamily': '字体',
      'form.fontSize': '字号',
    },
  ),
  _spec(
    'motto.status',
    group: 'motto',
    summary: '读取座右铭卡片当前轮播到的文案与样式（供卡片 tick 使用）。',
    properties: <String, Object?>{
      'compact': _bool('是否紧凑槽位（顶部 116px；兼容保留，字号不再按槽位封顶）'),
    },
    returns: <String, String>{
      'state.motto.empty': '是否还没有座右铭',
      'state.motto.text': '当前轮播到的文案',
      'state.motto.fontFamily': '字体',
      'state.motto.fontSize': '用户设置的字号（卡片空间不足时自动缩放）',
      'state.motto.intervalSeconds': '切换间隔（秒）',
    },
  ),
  _spec(
    'motto.save',
    group: 'motto',
    summary: '保存座右铭配置。',
    properties: <String, Object?>{
      'mottos': _array('座右铭字符串列表（最多 10 条）', items: _str()),
      'intervalSeconds': _int('切换间隔 1~3600 秒'),
      'fontFamily': _str('字体'),
      'fontSize': _int('字号'),
    },
    returns: <String, String>{'toast': '“已保存”', 'close': '保存后关闭页面'},
  ),

  // ------------------------------------------------------------ network
  _spec(
    'network.public_ip',
    group: 'network',
    summary: '查询公网出口 IP 与局域网地址（只读）。',
    returns: <String, String>{
      'state.publicIp': '公网 IP',
      'state.location': '归属地',
      'state.isp': '运营商',
      'state.source': '数据来源',
      'state.localAddresses': '局域网地址列表',
    },
    permissions: const <String>{'network'},
  ),
  _spec(
    'network.load',
    group: 'network',
    summary: '刷新公网 IP、局域网地址与历史记录。',
    returns: <String, String>{
      'state.publicIp': '公网 IP',
      'state.publicSummary': '归属地/运营商摘要',
      'state.publicError': '公网 IP 查询失败原因',
      'state.local': '局域网地址列表',
      'state.history': '历史记录列表',
    },
    permissions: const <String>{'network'},
  ),
  _spec(
    'network.clear_history',
    group: 'network',
    summary: '清空本机保存的 IP 查看历史。',
    returns: <String, String>{
      'state.history': '空列表',
      'state.historyCount': '0',
    },
  ),

  // -------------------------------------------------------- system_info
  _spec(
    'system_info.load',
    group: 'system_info',
    summary: '读取系统信息刷新间隔。',
    returns: <String, String>{'form.intervalSeconds': '刷新间隔（秒）'},
  ),
  _spec(
    'system_info.save',
    group: 'system_info',
    summary: '保存系统信息刷新间隔（1~60 秒）。',
    properties: <String, Object?>{'intervalSeconds': _int('1~60 秒')},
    returns: <String, String>{'toast': '“已保存”', 'close': '保存后关闭'},
  ),

  // ---------------------------------------------------------- js_console
  _spec(
    'js_console.load',
    group: 'js_console',
    summary: '读取 JS 控制台当前会话输出与历史命令。',
    returns: <String, String>{
      'state.lines': '输出行（最近 300 行，含 text / tone）',
      'state.history': '历史命令（最近 50 条，最新在前）',
      'state.statusText': '当前会话状态提示',
      'state.continuation': '是否处于续行输入',
      'state.prompt': '当前提示符 > 或 ...',
      'form.input': '输入框内容',
    },
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'js_console.submit',
    group: 'js_console',
    summary: '提交一行（或多行）JavaScript；括号/引号未闭合时进入续行。',
    properties: <String, Object?>{'input': _str('要执行的 JavaScript 文本')},
    required: const <String>['input'],
    returns: <String, String>{
      'state.lines': '执行后的输出行',
      'state.history': '更新后的历史命令',
      'state.continuation': '是否进入续行输入',
      'form.input': '清空输入框',
    },
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'js_console.clear',
    group: 'js_console',
    summary: '清空 JS 控制台输出（保留运行时与历史命令）。',
    returns: <String, String>{'state.lines': '空列表', 'state.lineCount': '0'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'js_console.reset',
    group: 'js_console',
    summary: '销毁当前 QuickJS 运行时并重建会话，变量和函数丢失。',
    returns: <String, String>{
      'state.lines': '包含「会话已重置」提示的输出行',
      'state.continuation': '是否处于续行输入',
    },
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'js_console.recall',
    group: 'js_console',
    summary: '把一条历史命令回填到输入框。',
    properties: <String, Object?>{'text': _str('要回填的命令文本')},
    required: const <String>['text'],
    returns: <String, String>{'form.input': '回填后的输入内容'},
    access: kOfficialPluginActionAccess,
  ),

  // ----------------------------------------------------------------- qr
  _spec(
    'qr.generate',
    group: 'qr',
    summary: '在本机生成二维码 PNG data URL。',
    properties: <String, Object?>{'text': _str('最多 256 个字符')},
    returns: <String, String>{
      'state.qrImage': 'data:image/png;base64,...',
      'state.qrText': '生成时使用的文本',
    },
  ),
  _spec(
    'qr.save',
    group: 'qr',
    summary: '把文本重新渲染成 PNG 并弹出保存对话框。',
    properties: <String, Object?>{'text': _str('最多 256 个字符')},
    returns: <String, String>{'toast': '保存结果提示'},
    permissions: const <String>{'files'},
  ),

  // ------------------------------------------------------ web_bookmarks
  _spec(
    'web_bookmarks.load',
    group: 'web_bookmarks',
    summary: '读取全部网址收藏。',
    returns: <String, String>{
      'state.bookmarks': '收藏列表',
      'state.rows': '按分组拍平的列表行（含表头与图标 data URL）',
      'state.count': '数量',
      'state.groupCount': '分组数量',
      'state.empty': '是否为空',
    },
  ),
  _spec(
    'web_bookmarks.save',
    group: 'web_bookmarks',
    summary: '新增或修改一条网址收藏。',
    properties: <String, Object?>{
      'id': _str('为空表示新增'),
      'title': _str('标题；留空时抓取网页标题'),
      'url': _str('http/https 网址'),
      'group': _str('分组名；留空为未分组'),
    },
    returns: <String, String>{
      'state.bookmarks': '更新后的列表',
      'state.rows': '按分组拍平的列表行（含表头）',
      'form': '清空编辑表单并收起弹窗',
    },
    // 保存时可能顺手抓一次页面标题与站点图标。
    timeoutSeconds: 30,
  ),
  _spec(
    'web_bookmarks.delete',
    group: 'web_bookmarks',
    summary: '删除一条网址收藏。',
    properties: <String, Object?>{'id': _str('收藏 id')},
    returns: <String, String>{'state.bookmarks': '更新后的列表'},
  ),
  _spec(
    'web_bookmarks.open',
    group: 'web_bookmarks',
    summary: '用系统默认浏览器打开一条收藏。',
    properties: <String, Object?>{'id': _str('收藏 id')},
  ),
  _spec(
    'web_bookmarks.select',
    group: 'web_bookmarks',
    summary: '把一条收藏载入编辑表单。',
    properties: <String, Object?>{'id': _str('收藏 id')},
    returns: <String, String>{
      'form.editOpen': '置 true，交给 dialog.bind 打开弹窗',
      'form.editId': '正在编辑的 id',
      'form.title': '标题',
      'form.url': '网址',
      'form.group': '分组名',
    },
  ),
  _spec(
    'web_bookmarks.reset',
    group: 'web_bookmarks',
    summary: '清空新增/编辑表单。',
    returns: <String, String>{'form': '空表单'},
  ),

  // ------------------------------------------------------------ opencode
  _spec(
    'opencode_tool.load',
    group: 'opencode',
    summary: '读取 OpenCode 额度插件页配置（含额度 Key 状态）。',
    returns: <String, String>{
      'form.apiKey': '已保存的 Key',
      'form.hasApiKey': '是否已保存 Key',
      'form.uninstall': '清理时是否卸载',
      'form.customPaths': '自定义数据目录',
      'form.reinstallCommand': '重装命令',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'opencode_quota.load',
    group: 'opencode',
    summary: '读取 OpenCode 额度查询配置。',
    returns: <String, String>{
      'form.apiKey': '已保存的 Key',
      'form.hasApiKey': '是否已保存 Key',
    },
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'opencode_quota.save',
    group: 'opencode',
    summary: '保存 OpenCode 额度 Key，并顺带查询一次。',
    properties: <String, Object?>{
      'apiKey': _str('OpenCode Go API Key'),
      'close': _bool('保存后是否关闭页面'),
    },
    returns: <String, String>{'form.hasApiKey': '是否已保存 Key'},
    access: kOfficialPluginActionAccess,
  ),

  // ---------------------------------------------------------- app_traces
  _spec(
    'app_traces.load',
    group: 'app_traces',
    summary: '读取应用清理设置。',
    returns: <String, String>{
      'form.uninstall': '是否卸载',
      'form.customPaths': '自定义目录',
      'form.reinstallCommand': '重装命令',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'app_traces.save_settings',
    group: 'app_traces',
    summary: '保存应用清理设置。',
    properties: <String, Object?>{
      'customPaths': _str('换行分隔的自定义目录'),
      'reinstallCommand': _str('重装命令'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'app_traces.scan',
    group: 'app_traces',
    summary: '按插件清理规则扫描应用数据与缓存。',
    properties: <String, Object?>{'customPaths': _str('换行分隔的目录')},
    returns: <String, String>{
      'state.locations': '扫描到的位置',
      'state.existsCount': '存在的目录数',
      'state.totalBytes': '总大小',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 300,
  ),
  _spec(
    'app_traces.clean',
    group: 'app_traces',
    summary: '清理扫描到的应用数据，可选卸载。',
    properties: <String, Object?>{
      'customPaths': _str('换行分隔的目录'),
      'uninstall': _bool('是否同时卸载'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 600,
  ),
  _spec(
    'app_traces.kill_processes',
    group: 'app_traces',
    summary: '结束占用的应用进程。',
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'app_traces.reinstall',
    group: 'app_traces',
    summary: '执行插件配置的重装命令。',
    properties: <String, Object?>{'reinstallCommand': _str('覆盖默认命令')},
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 960,
  ),

  // ------------------------------------------------------------- cleaner
  _spec(
    'cleaner.scan',
    group: 'cleaner',
    summary: '扫描全部清理项并返回可清理大小。',
    returns: <String, String>{
      'state.categories': '清理项列表',
      'state.totalBytes': '总大小',
      'state.totalFiles': '总文件数',
      'form.selected': '默认勾选状态',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 300,
  ),
  _spec(
    'cleaner.clean',
    group: 'cleaner',
    summary: '清理选中的项目，完成后重新扫描。',
    properties: <String, Object?>{
      'ids': _array('要清理的项 id', items: _str()),
      'selection': _array('与分类顺序对应的布尔数组', items: _bool()),
    },
    returns: <String, String>{
      'state.lastFreedBytes': '本次释放字节数',
      'state.lastFailed': '失败项数',
      'state.categories': '刷新后的列表',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 900,
  ),

  // --------------------------------------------------------------- hosts
  _spec(
    'hosts.load',
    group: 'hosts',
    summary: '读取并解析系统 hosts 文件。',
    returns: <String, String>{
      'state.entries': 'hosts 条目',
      'state.elevated': '是否有管理员权限',
      'form.text': '原始文本',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'hosts.save',
    group: 'hosts',
    summary: '把编辑器文本写入系统 hosts 文件。',
    properties: <String, Object?>{'text': _str('完整 hosts 文本')},
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 600,
  ),
  _spec(
    'hosts.apply',
    group: 'hosts',
    summary: '按条目操作（新增/修改/启停/删除）更新 hosts。',
    properties: <String, Object?>{
      'op': _str('add / update / toggle / delete'),
      'entry': _object('条目定位信息'),
      'enabled': _bool('启停状态'),
      'ip': _str('IP 地址'),
      'hostnames': _str('域名'),
      'comment': _str('备注'),
      'text': _str('完整 hosts 文本'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
  ),

  // ------------------------------------------------------------- startup
  _spec(
    'startup.load',
    group: 'startup',
    summary: '列出注册表 Run 与启动文件夹里的登录启动项。',
    returns: <String, String>{'state.items': '启动项列表', 'state.count': '数量'},
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'startup.set_enabled',
    group: 'startup',
    summary: '启用或停用一个启动项。',
    properties: <String, Object?>{
      'item': _object('启动项定位信息'),
      'enabled': _bool('目标状态'),
    },
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'startup.delete',
    group: 'startup',
    summary: '删除一个启动项。',
    properties: <String, Object?>{'item': _object('启动项定位信息')},
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'startup.add',
    group: 'startup',
    summary: '新增一个登录启动项。',
    properties: <String, Object?>{
      'name': _str('名称'),
      'command': _str('启动命令'),
      'scope': _str('user / machine'),
    },
    permissions: const <String>{'process'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'startup.copy_command',
    group: 'startup',
    summary: '复制某个启动项的启动命令到剪贴板。',
    properties: <String, Object?>{'item': _object('启动项定位信息')},
    permissions: const <String>{'clipboard'},
    access: kOfficialPluginActionAccess,
  ),
  _spec(
    'startup.export',
    group: 'startup',
    summary: '把当前启动项列表导出成文本文件。',
    returns: <String, String>{'toast': '导出结果提示'},
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 600,
  ),

  // -------------------------------------------------------- input.keyboard
  _spec(
    'input.keyboard.start',
    group: 'input',
    summary: '开始全局键盘捕获，返回会话 id 与按键状态通道。仅 Windows、仅插件页前台（声明式或脚本 UI）。',
    returns: <String, String>{
      'state.sessionId': '捕获会话 id',
      'state.captureSession': '与 sessionId 相同的便捷字段',
      'state.pressedCount': '当前按下的键数',
    },
    permissions: const <String>{'input.keyboard', 'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'input.keyboard.stop',
    group: 'input',
    summary: '停止全局键盘捕获并归还系统键盘。',
    properties: <String, Object?>{'id': _str('捕获会话 id；省略时关闭当前插件的捕获')},
    permissions: const <String>{'input.keyboard'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'input.keyboard.diagnostics',
    group: 'input',
    summary: '读取捕获会话的原生运行快照。',
    properties: <String, Object?>{'id': _str('捕获会话 id')},
    permissions: const <String>{'input.keyboard'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // ----------------------------------------------------------- audio.synth
  _spec(
    'audio.synth.start',
    group: 'audio',
    summary: '打开（或复用）合成音频设备，与键盘捕获共用同一套音源。',
    properties: <String, Object?>{
      'volume': _int('音量 0~100，缺省沿用上次'),
      'instrument': _str('音色：marimba / chip / typewriter'),
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'audio.synth.stop',
    group: 'audio',
    summary: '关闭合成音频设备；捕获期间原生层会忽略。',
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.synth.note_on',
    group: 'audio',
    summary: '播放一个音符（不经过键盘钩子）。',
    properties: <String, Object?>{
      'vk': _int('Windows 虚拟键码'),
      'scan': _int('扫描码；缺省 0'),
      'volume': _int('本次音量 0~100，可选'),
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.synth.note_off',
    group: 'audio',
    summary: '停止一个音符；当前原生音源为一次性采样，保留该动作用于以后的可持续音色。',
    properties: <String, Object?>{'vk': _int('Windows 虚拟键码')},
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.synth.set_instrument',
    group: 'audio',
    summary: '切换合成音色。',
    properties: <String, Object?>{
      'instrument': _str('音色：marimba / chip / typewriter'),
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.synth.set_volume',
    group: 'audio',
    summary: '设置合成音量。',
    properties: <String, Object?>{'volume': _int('音量 0~100')},
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // --------------------------------------------------------- audio.sequence
  _spec(
    'audio.sequence.play',
    group: 'audio',
    summary: '播放一段音符序列，并在任务中心登记执行记录；支持进度与取消。',
    properties: <String, Object?>{
      'notes': _array(
        '音符数组，每项 {vk, scan?, beats?}',
        items: _object('音符：vk 0~255，beats 相对时值'),
      ),
      'bpm': _int('速度 20~400，默认 120'),
      'instrument': _str('音色：marimba / chip / typewriter'),
      'volume': _int('音量 0~100'),
      'label': _str('任务中心显示名'),
    },
    required: <String>['notes'],
    returns: <String, String>{
      'state.runId': '序列 runId',
      'state.taskId': '任务中心记录 id',
      'state.noteCount': '音符数',
      'state.durationMs': '预计总时长',
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'audio.sequence.stop',
    group: 'audio',
    summary: '停止当前插件或指定 runId 的音频序列。',
    properties: <String, Object?>{'runId': _str('序列 id；省略时停止当前插件的全部序列')},
    returns: <String, String>{'state.stoppedCount': '停止数量'},
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.sequence.status',
    group: 'audio',
    summary: '查询当前插件的音频序列进度。',
    returns: <String, String>{'state.runs': '正在播放的序列列表', 'state.count': '数量'},
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // -------------------------------------------------------------- browser
  _spec(
    'browser.status',
    group: 'browser',
    summary: '查询宿主内置浏览器是否可用及其渲染引擎（Windows WebView2 / macOS WKWebView）。',
    returns: <String, String>{
      'state.supported': '当前平台是否有可用的系统 WebView 运行时',
      'state.platform': '宿主平台 id（windows / macos / linux）',
      'state.engine': '渲染引擎名（WebView2 / WKWebView）；不可用时为空',
      'state.version': '引擎版本；未知时为空',
      'state.message': '面向用户的状态说明',
      'state.cefComponentInstalled': '可选 CEF 内核组件是否已安装',
      'state.cefComponentSupported': '当前平台是否有可用的 CEF 组件产物',
      'state.cefComponentVersion': 'CEF 组件版本；目录未就绪时省略',
      'state.cefAvailable': 'CEF 组件布局完整且原生桥接探测可用时为 true',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.open',
    group: 'browser',
    summary:
        '打开一个 http/https 地址：优先路由到已安装的 browser.open 能力提供者'
        '（多个时由用户选择），没有插件提供者时使用内置浏览器窗口；'
        '内置浏览器在 CEF 可选组件已安装且原生桥接可用时优先走 CEF 内核，'
        '否则回退系统 WebView（WebView2 / WKWebView）；'
        '同一插件重复调用会替换旧窗口，资料目录按插件隔离。',
    properties: <String, Object?>{
      'url': _str('要打开的 http/https 地址'),
      'title': _str('窗口标题；省略时使用页面标题'),
      'userAgent': _str('本次会话的初始 User-Agent；省略时使用引擎默认值'),
      'cookies': _array(
        '首次加载前写入的 Cookie 数组：{name, value, domain?, path?}',
        items: _object('Cookie 对象'),
      ),
      'engine': _str(
        '内核偏好：auto（默认，CEF 可用则优先）/ cef（强制 CEF）/ system（强制系统 WebView）',
      ),
    },
    required: <String>['url'],
    returns: <String, String>{
      'state.opened': '是否已打开',
      'state.url': '规范化后的地址',
      'state.title': '窗口标题',
      'state.engine': '实际使用的渲染引擎',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'browser.close',
    group: 'browser',
    summary: '关闭当前插件打开的内置浏览器窗口；未打开时返回 false。',
    returns: <String, String>{'state.closed': '是否真的关闭了一个窗口'},
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.eval',
    group: 'browser',
    summary: '在当前插件的内置浏览器页面中执行 JavaScript 并返回结果。',
    properties: <String, Object?>{'script': _str('要执行的 JavaScript 代码')},
    required: <String>['script'],
    returns: <String, String>{
      'state.result': '执行结果；对象/数组会序列化为 JSON 字符串',
      'state.type': '结果类型名',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'browser.navigate',
    group: 'browser',
    summary: '让当前插件的内置浏览器页面跳转到指定 http/https 地址。',
    properties: <String, Object?>{'url': _str('要打开的 http/https 地址')},
    required: <String>['url'],
    returns: <String, String>{
      'state.navigated': '是否已发起跳转',
      'state.url': '规范化后的地址',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.history',
    group: 'browser',
    summary: '控制当前插件内置浏览器页面后退、前进或刷新。',
    properties: <String, Object?>{'op': _str('操作：back / forward / reload')},
    required: <String>['op'],
    returns: <String, String>{
      'state.op': '执行的操作',
      'state.navigated': '是否已发起页面导航',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.url',
    group: 'browser',
    summary: '读取当前插件内置浏览器页面地址。',
    returns: <String, String>{'state.url': '当前页面地址；未就绪时为空'},
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.state',
    group: 'browser',
    summary:
        '读取当前插件内置浏览器会话的状态快照（地址、标题、加载中、能否前进后退）；'
        '尚未打开时 opened=false。',
    returns: <String, String>{
      'state.opened': '浏览器窗口是否已打开',
      'state.url': '当前页面地址',
      'state.title': '当前页面标题',
      'state.isLoading': '页面是否正在加载',
      'state.canGoBack': '当前是否可以后退',
      'state.canGoForward': '当前是否可以前进',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.ua',
    group: 'browser',
    summary: '读取或设置当前插件内置浏览器的 User-Agent。',
    properties: <String, Object?>{'userAgent': _str('新的 User-Agent；省略时只读取当前值')},
    returns: <String, String>{
      'state.userAgent': '当前 User-Agent',
      'state.updated': '本次是否修改过 User-Agent',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.cookies',
    group: 'browser',
    summary: '读取、设置或删除当前插件内置浏览器在指定地址下的 Cookie。',
    properties: <String, Object?>{
      'op': _str('操作：list（默认）/ set / delete / clear'),
      'url': _str('目标 http/https 地址'),
      'name': _str('Cookie 名（set/delete 必填）'),
      'value': _str('Cookie 值（set 必填）'),
      'domain': _str('Cookie 域；省略时由地址推导'),
      'path': _str('Cookie 路径；默认 /'),
    },
    required: <String>['url'],
    returns: <String, String>{
      'state.cookies': 'list 时返回的 Cookie 列表',
      'state.changed': 'set 时是否写入成功',
      'state.deleted': 'delete 时是否删除成功',
      'state.cleared': 'clear 时是否清理成功',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.cef.status',
    group: 'browser',
    summary:
        '查询可选 CEF 浏览器内核组件是否已安装、版本与磁盘占用；'
        '未安装时页面据此渲染安装引导。',
    returns: <String, String>{
      'state.componentId': '组件 id（cef）',
      'state.componentVersion': '已安装或待安装的版本',
      'state.installed': '是否已安装且入口可用',
      'state.supported': '当前平台是否有可用产物',
      'state.sizeBytes': '产物大小（字节）；0 表示定义里没写',
      'state.executable': '入口文件名（不含安装目录）',
      'state.message': '面向用户的状态说明',
      'state.runtimeDir': '内核运行目录（相对安装根）',
      'state.runtimeReady': '库文件与资源目录是否齐全',
      'state.missingPaths': '内核缺失的关键文件/目录相对路径列表',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.cef.install',
    group: 'browser',
    summary:
        '安装可选 CEF 浏览器内核组件：sha256 校验后解包，'
        '已装同一版本时直接返回。',
    returns: <String, String>{
      'state.installed': '安装完成后恒为 true',
      'state.componentVersion': '安装到的版本',
      'state.installDir': '安装目录',
      'state.installProgress': '进度百分比',
      'state.runtimeDir': '内核运行目录（相对安装根）',
      'state.runtimeReady': '库文件与资源目录是否齐全',
      'state.missingPaths': '内核缺失的关键文件/目录相对路径列表',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 600,
  ),
  _spec(
    'browser.network',
    group: 'browser',
    summary:
        '读取或清空内置浏览器捕获到的网络请求记录：Windows/macOS 通过页面内 fetch / XHR '
        '钩子记录 URL、方法、请求头、请求体、状态码与响应体（截断保存）；'
        'Windows 另包含原生请求回调的 URL、方法、请求头与跳转信息。',
    properties: <String, Object?>{
      'op': _str('操作：list（默认）/ clear'),
      'urlContains': _str('list 时按 URL 子串过滤（不区分大小写）'),
      'method': _str('list 时按请求方法过滤（如 GET / POST）'),
    },
    returns: <String, String>{
      'state.supported': '当前平台是否支持请求捕获',
      'state.count': 'list 时过滤后的记录条数',
      'state.totalCount': 'list 时的记录总条数',
      'state.entries': 'list 时的请求记录列表',
      'state.cleared': 'clear 时是否已清空',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  _spec(
    'browser.screenshot',
    group: 'browser',
    summary:
        '截取当前插件内置浏览器页面的部分区域：可传 CSS 选择器截取元素，'
        '或传 rect（视口 CSS 像素坐标）截取指定矩形；返回 base64 PNG。',
    properties: <String, Object?>{
      'selector': _str('CSS 选择器；省略时按 rect 截图'),
      'rect': _object('视口坐标矩形：{x, y, width, height}（CSS 像素）'),
    },
    returns: <String, String>{
      'state.imageBase64': 'PNG 图片的 base64 数据',
      'state.mimeType': '图片 MIME 类型',
      'state.selector': '按选择器截图时回显选择器',
      'state.rect': '按矩形截图时回显矩形',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),

  _spec(
    'browser.session.open',
    group: 'browser',
    summary:
        '打开一个无头（CEF windowless）浏览器自动化会话并返回 sessionId；'
        '会话按调用插件隔离，默认使用临时资料目录，空闲超时自动回收。',
    properties: <String, Object?>{
      'url': _str('要打开的 http/https 地址'),
      'viewportWidth': _int('视口宽度（CSS 像素，320-4096，默认 1280）'),
      'viewportHeight': _int('视口高度（CSS 像素，240-4096，默认 720）'),
      'userAgent': _str('会话初始 User-Agent；省略时使用默认值'),
      'cookies': _array(
        '首次加载前写入的 Cookie 数组：{name, value, domain?, path?}',
        items: _object('Cookie 对象'),
      ),
      'ephemeral': _bool('是否使用结束后删除的临时资料目录（默认 true）'),
    },
    required: <String>['url'],
    returns: <String, String>{
      'state.sessionId': '新会话句柄，后续 browser.page.* 动作都带上它',
      'state.url': '规范化后的地址',
      'state.engine': '渲染引擎（CEF）',
      'state.headless': '恒为 true',
      'state.ephemeral': '是否临时资料目录',
      'state.viewportWidth': '有效视口宽度',
      'state.viewportHeight': '有效视口高度',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'browser.session.close',
    group: 'browser',
    summary: '关闭指定的无头浏览器自动化会话并清理临时资料目录。',
    properties: <String, Object?>{'sessionId': _str('会话句柄')},
    required: <String>['sessionId'],
    returns: <String, String>{'state.closed': '是否已关闭'},
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.session.list',
    group: 'browser',
    summary: '列出当前插件仍打开的无头浏览器自动化会话。',
    returns: <String, String>{
      'state.count': '会话数量',
      'state.sessions': '会话列表：sessionId / ephemeral / viewportWidth / viewportHeight',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.page.goto',
    group: 'browser',
    summary:
        '让无头会话跳转到 http/https 地址，并按 waitUntil 等待页面就绪'
        '（load 默认 / domcontentloaded / networkidle / none）。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'url': _str('目标 http/https 地址'),
      'waitUntil': _str('等待条件：load（默认）/ domcontentloaded / networkidle / none'),
      'timeoutMs': _int('等待超时（毫秒，1000-60000，默认 15000）'),
    },
    required: <String>['sessionId', 'url'],
    returns: <String, String>{
      'state.url': '跳转后的当前地址',
      'state.title': '页面标题',
      'state.waitUntil': '实际使用的等待条件',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 70,
  ),
  _spec(
    'browser.page.evaluate',
    group: 'browser',
    summary: '在无头会话的当前页面中执行 JavaScript 并返回结果。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'script': _str('要执行的 JavaScript 代码'),
    },
    required: <String>['sessionId', 'script'],
    returns: <String, String>{
      'state.result': '执行结果；对象/数组会序列化为 JSON 字符串',
      'state.type': '结果类型名',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'browser.page.wait_for',
    group: 'browser',
    summary: '轮询等待 CSS 选择器出现，或等待 JavaScript 表达式返回真值。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'selector': _str('要等待出现的 CSS 选择器'),
      'function': _str('返回真值即满足的 JavaScript 表达式'),
      'timeoutMs': _int('等待超时（毫秒，1000-60000，默认 15000）'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.matched': '恒为 true（超时返回失败）',
      'state.selector': '按选择器等待时回显',
      'state.function': '按表达式等待时回显',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 70,
  ),
  _spec(
    'browser.page.click',
    group: 'browser',
    summary:
        '点击页面元素：按 CSS 选择器查找，或按可见文本查找按钮/链接；'
        '可传 waitFor 在点击后等待某个选择器出现。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'selector': _str('CSS 选择器'),
      'text': _str('按可见文本/aria-label 查找可点击元素'),
      'waitFor': _str('点击后等待出现的 CSS 选择器'),
      'timeoutMs': _int('waitFor 超时（毫秒，1000-60000，默认 15000）'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.clicked': '恒为 true（未找到返回失败）',
      'state.selector': '按选择器点击时回显',
      'state.text': '按文本点击时回显',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 70,
  ),
  _spec(
    'browser.page.fill',
    group: 'browser',
    summary: '向输入框/文本域/contenteditable 元素填写值并触发 input/change 事件。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'selector': _str('CSS 选择器'),
      'value': _str('要填写的值'),
    },
    required: <String>['sessionId', 'selector'],
    returns: <String, String>{
      'state.filled': '恒为 true（未找到返回失败）',
      'state.selector': '回显选择器',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.page.content',
    group: 'browser',
    summary: '读取页面或指定元素的 HTML 或文本内容。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'selector': _str('CSS 选择器；省略时读取整页'),
      'textOnly': _bool('是否只取文本（默认 false 取 HTML）'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.found': '指定选择器是否命中（整页时恒为 true）',
      'state.content': 'HTML 或文本内容',
      'state.selector': '回显选择器',
      'state.textOnly': '回显 textOnly',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.page.screenshot',
    group: 'browser',
    summary:
        '对无头会话页面截图：可传 CSS 选择器截取元素、rect 截取区域，'
        '省略时截取整个视口；返回 base64 PNG。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'selector': _str('CSS 选择器；省略时按 rect 或视口截图'),
      'rect': _object('视口坐标矩形：{x, y, width, height}（CSS 像素）'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.imageBase64': 'PNG 图片的 base64 数据',
      'state.mimeType': '图片 MIME 类型',
      'state.selector': '按选择器截图时回显',
      'state.rect': '按矩形截图时回显',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'browser.page.cookies',
    group: 'browser',
    summary: '读取、设置、删除或清空无头会话在指定地址下的 Cookie。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'op': _str('操作：list（默认）/ set / delete / clear'),
      'url': _str('目标 http/https 地址；省略时用当前页面地址'),
      'name': _str('Cookie 名（set/delete 必填）'),
      'value': _str('Cookie 值（set 必填）'),
      'domain': _str('Cookie 域；省略时由地址推导'),
      'path': _str('Cookie 路径；默认 /'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.url': '实际操作的地址',
      'state.count': 'list 时的 Cookie 数量',
      'state.cookies': 'list 时的 Cookie 列表',
      'state.changed': 'set 是否成功',
      'state.deleted': 'delete 是否成功',
      'state.cleared': 'clear 是否成功',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'browser.page.network',
    group: 'browser',
    summary:
        '读取或清空无头会话通过 CDP Network 域捕获到的网络请求记录'
        '（含请求头/请求体/状态码/响应体截断 64KB，可按 URL 子串与方法过滤）。',
    properties: <String, Object?>{
      'sessionId': _str('会话句柄'),
      'op': _str('操作：list（默认）/ clear'),
      'urlContains': _str('list 时按 URL 子串过滤（不区分大小写）'),
      'method': _str('list 时按请求方法过滤（如 GET / POST）'),
    },
    required: <String>['sessionId'],
    returns: <String, String>{
      'state.supported': '当前平台是否支持请求捕获',
      'state.count': 'list 时过滤后的记录条数',
      'state.totalCount': 'list 时的记录总条数',
      'state.entries': 'list 时的请求记录列表',
      'state.cleared': 'clear 时是否已清空',
    },
    permissions: const <String>{'component.browser'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // ---------------------------------------------------------------- media
  _spec(
    'media.ffmpeg.status',
    group: 'media',
    summary:
        '查询当前媒体提供者（有插件提供者时由用户选择，默认内置 ffmpeg 组件）'
        '是否已安装、版本与磁盘占用；未安装时页面据此渲染安装引导。',
    returns: <String, String>{
      'state.componentId': '组件 id（ffmpeg）',
      'state.componentVersion': '已安装或待安装的版本',
      'state.installed': '是否已安装且入口可用',
      'state.supported': '当前平台是否有可用产物',
      'state.sizeBytes': '产物大小（字节）；0 表示定义里没写',
      'state.executable': '入口文件名（不含安装目录）',
    },
    permissions: const <String>{'component.media'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'media.ffmpeg.install',
    group: 'media',
    summary:
        '通过当前媒体提供者安装 ffmpeg 组件（默认内置组件：sha256 校验后解包，'
        '已装同一版本时直接返回）。',
    returns: <String, String>{
      'state.installed': '安装完成后恒为 true',
      'state.componentVersion': '安装到的版本',
      'state.installDir': '安装目录',
    },
    permissions: const <String>{'component.media'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 600,
  ),
  _spec(
    'media.probe',
    group: 'media',
    summary:
        '通过当前媒体提供者（有插件提供者时由用户选择，默认内置 ffprobe）'
        '读取媒体文件的容器、流与时长，返回结构化 JSON；只读。',
    properties: <String, Object?>{'input': _str('输入文件的绝对路径')},
    required: <String>['input'],
    returns: <String, String>{
      'state.format': '容器信息（format_name / duration / size）',
      'state.streams': '视频/音频/字幕流列表',
      'state.durationSec': '总时长（秒）',
    },
    permissions: const <String>{'component.media', 'files'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'media.transcode.start',
    group: 'media',
    summary:
        '通过当前媒体提供者启动一次转码/重封装任务并立即返回 job id；'
        '有插件提供者时由用户选择，后续 status/cancel 回到启动它的提供者。'
        '进度通过 job.report 推送，取消用 ui.cancel。'
        '参数结构化白名单，宿主拼 argv，不接受任意命令行参数。',
    properties: <String, Object?>{
      'input': _str('输入文件绝对路径'),
      'output': _str('输出文件绝对路径（父目录必须已存在）'),
      'copy': _bool('只重封装不重编码（-c copy）'),
      'startSec': _int('从第几秒开始'),
      'durationSec': _int('处理多长（秒）'),
      'videoCodec': _str('视频编码：h264 / hevc / vp9 / av1 / copy'),
      'audioCodec': _str('音频编码：aac / opus / mp3 / copy / none'),
      'crf': _int('恒定质量 0~51（仅软件编码生效）'),
      'preset': _str('编码速度：ultrafast / veryfast / medium / slow'),
      'scale': _str('缩放表达式，如 1280:-2'),
    },
    required: <String>['input', 'output'],
    returns: <String, String>{
      'state.transcodeJobId': '本次任务的 job id',
      'state.transcodeProgress': '进度百分比（0~100，未知时为 -1）',
      'state.transcodeTotalMs': '输入总时长（毫秒）；0 表示未知',
      'state.videoEncoder': '探测后实际选中的视频编码器（只重封装时为空）',
      'state.audioEncoder': '探测后实际选中的音频编码器（只重封装时为空）',
    },
    permissions: const <String>{'component.media', 'files'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'media.transcode.status',
    group: 'media',
    summary: '查询转码任务进度（由启动该任务的提供者执行）：百分比、已处理时长、倍速与是否结束。',
    properties: <String, Object?>{
      'jobId': _str('media.transcode.start 返回的 job id'),
    },
    required: <String>['jobId'],
    returns: <String, String>{
      'state.found': '宿主是否还持有该任务',
      'state.progress': '百分比（0~100，未知时为 -1）',
      'state.outTimeMs': '已处理时长（毫秒）',
      'state.speed': '编码倍速，如 1.42x',
      'state.done': '是否已结束',
    },
    permissions: const <String>{'component.media'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: const <PluginExposure>{
        PluginExposure.ui,
        PluginExposure.script,
      },
    ),
  ),
  _spec(
    'media.transcode.cancel',
    group: 'media',
    summary:
        '取消转码任务（由启动该任务的提供者执行）；'
        '已写出的半成品输出需要调用方自行清理。',
    properties: <String, Object?>{
      'jobId': _str('media.transcode.start 返回的 job id'),
    },
    required: <String>['jobId'],
    returns: <String, String>{'state.cancelled': '是否发出了取消信号'},
    permissions: const <String>{'component.media'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: const <PluginExposure>{
        PluginExposure.ui,
        PluginExposure.script,
      },
    ),
  ),

  // --------------------------------------------------------------- native
  _spec(
    'native.start',
    group: 'native',
    summary: '启动或复用一个插件自带的 sidecar 进程，并打开宿主会话。',
    returns: <String, String>{
      'state.sessionId': '原生会话 id',
      'state.pid': 'sidecar 进程 pid',
      'state.running': '是否已启动',
    },
    permissions: const <String>{'native'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'native.call',
    group: 'native',
    summary: '向当前原生 sidecar 发送一条命令并等待响应。',
    properties: <String, Object?>{
      'command': _str('sidecar 命令名，例如 start / stop / diagnostics'),
      'params': _object('命令参数'),
      'id': _str('会话 id；省略时使用当前插件的原生会话'),
    },
    returns: <String, String>{
      'state.response': 'sidecar 返回的 state',
      'state.running': '命令执行后是否仍在运行',
    },
    permissions: const <String>{'native'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'native.stop',
    group: 'native',
    summary: '关闭原生会话并停止 sidecar 进程。',
    properties: <String, Object?>{'id': _str('会话 id；省略时关闭当前插件会话')},
    permissions: const <String>{'native'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'native.status',
    group: 'native',
    summary: '读取原生 sidecar 的运行诊断。',
    properties: <String, Object?>{'id': _str('会话 id；省略时读取当前插件会话')},
    returns: <String, String>{
      'state.running': 'sidecar 是否在运行',
      'state.diagnostics': 'sidecar 返回的诊断对象',
    },
    permissions: const <String>{'native'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // -------------------------------------------------------------- sqlite
  _spec(
    'sqlite.open',
    group: 'sqlite',
    summary: '打开用户选中的 SQLite 文件并建立插件会话。',
    properties: <String, Object?>{'path': _str('数据库路径')},
    returns: <String, String>{
      'state.sessionId': '会话 id',
      'state.dbPath': '数据库路径',
      'state.tables': '表列表',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.close',
    group: 'sqlite',
    summary: '关闭数据库会话。',
    properties: <String, Object?>{'id': _str('会话 id')},
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.tables',
    group: 'sqlite',
    summary: '重新读取表列表。',
    properties: <String, Object?>{'id': _str('会话 id')},
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.table',
    group: 'sqlite',
    summary: '读取一张表的列与分页数据。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'page': _int('页号，从 0 开始'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.page',
    group: 'sqlite',
    summary: '上一页 / 下一页。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'page': _int('当前页号'),
      'direction': _str('prev / next'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.row.load',
    group: 'sqlite',
    summary: '读取一行到编辑表单。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'rowid': _int('行 id'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.row.blank',
    group: 'sqlite',
    summary: '为新增打开空白行表单。',
    properties: <String, Object?>{'id': _str('会话 id'), 'table': _str('表名')},
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.row.insert',
    group: 'sqlite',
    summary: '插入一行并刷新当前页。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'values': _object('列名 → 值'),
      'page': _int('当前页号'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.row.update',
    group: 'sqlite',
    summary: '按 rowid 更新一行。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'rowid': _int('行 id'),
      'values': _object('列名 → 值'),
      'page': _int('当前页号'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.row.delete',
    group: 'sqlite',
    summary: '按 rowid 删除一行。',
    properties: <String, Object?>{
      'id': _str('会话 id'),
      'table': _str('表名'),
      'rowid': _int('行 id'),
      'page': _int('当前页号'),
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),
  _spec(
    'sqlite.exec',
    group: 'sqlite',
    summary: '执行原始 SQL（页面必须二次确认）。',
    properties: <String, Object?>{'id': _str('会话 id'), 'sql': _str('完整 SQL')},
    returns: <String, String>{
      'state.sqlKind': 'select / mutate',
      'state.sqlColumns': '结果列',
      'state.sqlRows': '结果行',
      'state.sqlAffected': '影响行数',
    },
    permissions: const <String>{'files'},
    access: kOfficialPluginActionAccess,
    timeoutSeconds: 120,
  ),

  // ------------------------------------------------------- server_manager
  _spec(
    'server_manager.config.get',
    group: 'server_manager',
    summary: '读取保险箱里当前插件名下第一条服务器连接配置（不含私钥明文）。',
    returns: <String, String>{
      'form.entryId': '保险箱条目 id',
      'form.host': '主机',
      'form.user': '用户',
      'form.port': '端口',
      'form.identityFile': '私钥路径',
      'form.knownHostsFile': 'known_hosts 路径',
      'form.remoteBinary': '远端 CLI 路径',
      'form.hasPrivateKey': '是否保存了 PEM 私钥内容',
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.config.set',
    group: 'server_manager',
    summary: '把 SSH 连接配置写入保险箱（当前插件名下条目）。',
    properties: <String, Object?>{
      'entryId': _int('要更新的保险箱条目 id；留空则更新第一条或新建'),
      'title': _str('服务器显示名'),
      'host': _str('主机'),
      'user': _str('用户'),
      'port': _int('端口'),
      'identityFile': _str('私钥路径'),
      'privateKey': _str('PEM 私钥内容（保存在密钥项）'),
      'knownHostsFile': _str('known_hosts 路径'),
      'remoteBinary': _str('远端 CLI 路径'),
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.identity.import',
    group: 'server_manager',
    summary: '读取用户选中的私钥文件内容（校验 PEM 完整性），供写入保险箱。',
    properties: <String, Object?>{'path': _str('私钥文件路径')},
    required: <String>['path'],
    returns: <String, String>{'state.privateKey': 'PEM 私钥内容'},
    permissions: const <String>{'vault', 'files'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'server_manager.ping',
    group: 'server_manager',
    summary: '探测远端 CLI 是否可用。',
    properties: <String, Object?>{'entryId': _int('保险箱条目 id，缺省用第一条')},
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.env',
    group: 'server_manager',
    summary: '读取远端环境信息。',
    properties: <String, Object?>{'entryId': _int('保险箱条目 id，缺省用第一条')},
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.apps.list',
    group: 'server_manager',
    summary: '列出远端受管应用。',
    properties: <String, Object?>{'entryId': _int('保险箱条目 id，缺省用第一条')},
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.apps.show',
    group: 'server_manager',
    summary: '查看单个应用详情。',
    properties: <String, Object?>{
      'entryId': _int('保险箱条目 id，缺省用第一条'),
      'id': _str('应用 id'),
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'server_manager.apps.deploy',
    group: 'server_manager',
    summary: '部署指定版本。',
    properties: <String, Object?>{
      'entryId': _int('保险箱条目 id，缺省用第一条'),
      'id': _str('应用 id'),
      'version': _str('版本号'),
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 600,
  ),
  for (final action in const <String>['start', 'stop', 'restart', 'rollback'])
    _spec(
      'server_manager.apps.$action',
      group: 'server_manager',
      summary: '应用生命周期：$action。',
      properties: <String, Object?>{
        'entryId': _int('保险箱条目 id，缺省用第一条'),
        'id': _str('应用 id'),
      },
      permissions: const <String>{'vault'},
      access: const PluginActionAccess(
        pluginIds: <String>{'com.dqq.server_manager'},
      ),
      timeoutSeconds: action == 'rollback' ? 600 : 300,
    ),
  _spec(
    'server_manager.apps.logs',
    group: 'server_manager',
    summary: '读取应用日志。',
    properties: <String, Object?>{
      'entryId': _int('保险箱条目 id，缺省用第一条'),
      'id': _str('应用 id'),
      'lines': _int('行数'),
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 120,
  ),
  _spec(
    'server_manager.apps.health',
    group: 'server_manager',
    summary: 'Read managed app health.',
    properties: <String, Object?>{
      'entryId': _int('保险箱条目 id，缺省用第一条'),
      'id': _str('应用 id'),
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dqq.server_manager'},
    ),
    timeoutSeconds: 120,
  ),

  // ------------------------------------------------- go-server-manager (gsm)
  _spec(
    'gsm.config.get',
    group: 'gsm',
    summary: 'Read go-server-manager connection config.',
    returns: <String, String>{
      'form.serverUrl': 'server url',
      'form.appId': 'app id',
      'form.keyVersion': 'key version',
      'form.key': 'base64 aes-256 key',
      'form.configured': 'whether configured',
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.config.set',
    group: 'gsm',
    summary: 'Save go-server-manager connection config.',
    properties: <String, Object?>{
      'serverUrl': _str('https url of go-server-manager'),
      'appId': _str('app id, usually admin'),
      'keyVersion': _int('key version'),
      'key': _str('base64 aes-256 key'),
      'insecureTls': _bool('allow self-signed certificate'),
      'timeoutSeconds': _int('request timeout 5-120s'),
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.ping',
    group: 'gsm',
    summary: 'Verify connection and admin key.',
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.status',
    group: 'gsm',
    summary: 'Read machine status and managed apps.',
    returns: <String, String>{
      'state.machine': 'machine status',
      'state.apps': 'managed apps',
      'state.version': 'manager version',
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.apps.list',
    group: 'gsm',
    summary: 'List managed apps.',
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.apps.get',
    group: 'gsm',
    summary: 'Read one managed app.',
    properties: <String, Object?>{'id': _str('app id')},
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'gsm.apps.create',
    group: 'gsm',
    summary: 'Create a managed app from the bundled template.',
    properties: <String, Object?>{
      'id': _str('app id'),
      'name': _str('display name'),
      'port': _int('port, 0 for auto'),
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 600,
  ),
  _spec(
    'gsm.apps.delete',
    group: 'gsm',
    summary: 'Delete a managed app.',
    properties: <String, Object?>{
      'id': _str('app id'),
      'keepData': _bool('keep app data'),
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 300,
  ),
  for (final action in const <String>['start', 'stop', 'restart'])
    _spec(
      'gsm.apps.$action',
      group: 'gsm',
      summary: 'Managed app lifecycle: $action.',
      properties: <String, Object?>{'id': _str('app id')},
      permissions: const <String>{'network'},
      access: const PluginActionAccess(
        pluginIds: <String>{'com.dobuilder.server_manager'},
      ),
      timeoutSeconds: 300,
    ),
  _spec(
    'gsm.apps.rotate',
    group: 'gsm',
    summary: 'Rotate the app encryption key.',
    properties: <String, Object?>{
      'id': _str('app id'),
      'revokePrevious': _bool('revoke previous version'),
    },
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 300,
  ),
  _spec(
    'gsm.apps.logs',
    group: 'gsm',
    summary: 'Read managed app logs.',
    properties: <String, Object?>{'id': _str('app id'), 'lines': _int('lines')},
    permissions: const <String>{'network'},
    access: const PluginActionAccess(
      pluginIds: <String>{'com.dobuilder.server_manager'},
    ),
    timeoutSeconds: 120,
  ),
  // ---------------------------------------------------------------- vault
  _spec(
    'vault.status',
    group: 'vault',
    summary: '查看保险箱解锁状态与当前插件名下的条目数量（不需解锁也能调用）。',
    returns: <String, String>{
      'state.unlocked': '保险箱是否已解锁',
      'state.entryCount': '当前插件创建的条目数量；未解锁时为 0',
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.entries.list',
    group: 'vault',
    summary: '列出当前插件名下的保险箱条目摘要（不含密钥项明文）。',
    returns: <String, String>{
      'state.entries': '条目摘要数组：id / title / username / website / group / notes / optionKeys / options（非密钥项）/ updatedAt',
      'state.unlocked': '保险箱是否已解锁',
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.entry.get',
    group: 'vault',
    summary: '读取当前插件名下的一条保险箱条目；密钥项默认打码，需显式 includeSecrets 才返回明文。',
    properties: <String, Object?>{
      'id': _int('条目 id'),
      'includeSecrets': _bool('是否返回密钥项明文，默认 false'),
    },
    required: <String>['id'],
    returns: <String, String>{
      'state.entry': '条目详情（options 里密钥项在未包含明文时 value 为空、hidden 为 true）',
    },
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.entry.save',
    group: 'vault',
    summary: '新建或更新当前插件名下的保险箱条目；新条目自动归属调用插件。',
    properties: <String, Object?>{
      'id': _int('更新时的条目 id；留空表示新建'),
      'title': _str('服务名称'),
      'username': _str('账号'),
      'website': _str('网站/主机'),
      'group': _str('分组名'),
      'notes': _str('备注'),
      'options': _array(
        '自定义选项数组',
        items: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'key': _str('选项名'),
            'value': _str('选项值'),
            'secret': _bool('是否密钥项（多行长文本）'),
          },
        },
      ),
    },
    returns: <String, String>{'state.entry': '保存后的条目详情'},
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.entry.delete',
    group: 'vault',
    summary: '删除当前插件名下的一条保险箱条目。',
    properties: <String, Object?>{'id': _int('条目 id')},
    required: <String>['id'],
    returns: <String, String>{'state.deleted': '是否已删除'},
    permissions: const <String>{'vault'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.store.get',
    group: 'vault',
    summary: '读取当前插件专属保险箱存储里的一个 key 的文本值。',
    properties: <String, Object?>{'key': _str('键名')},
    required: <String>['key'],
    returns: <String, String>{
      'state.found': '是否存在该 key',
      'state.value': '文本值；不存在时为空串',
    },
    permissions: const <String>{'vault.store'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.store.set',
    group: 'vault',
    summary: '写入当前插件专属保险箱存储的 key-value 文本（新建或覆盖）。',
    properties: <String, Object?>{
      'key': _str('键名，最长 128 字'),
      'value': _str('文本值，不超过 1 MiB'),
    },
    required: <String>['key', 'value'],
    returns: <String, String>{'state.saved': '是否已保存'},
    permissions: const <String>{'vault.store'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.store.delete',
    group: 'vault',
    summary: '删除当前插件专属保险箱存储里的一个 key。',
    properties: <String, Object?>{'key': _str('键名')},
    required: <String>['key'],
    returns: <String, String>{'state.deleted': '是否已删除'},
    permissions: const <String>{'vault.store'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.store.list',
    group: 'vault',
    summary: '列出当前插件专属保险箱存储的 key 摘要（只含 key / 大小 / 时间，不含值）。',
    returns: <String, String>{
      'state.entries': '条目摘要数组：key / valueBytes / createdAt / updatedAt',
      'state.unlocked': '保险箱是否已解锁',
    },
    permissions: const <String>{'vault.store'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.key.generate',
    group: 'vault',
    summary: '为当前插件生成一条身份依据（Ed25519 密钥对）；只返回公钥与指纹，私钥留在宿主持有。',
    properties: <String, Object?>{
      'label': _str('显示名，例如 书单 / 桌面版 XX'),
      'target': _str('绑定目标：网站域名:端口 或本机应用标识'),
      'targetKind': _str('目标类型：web 网站 / app 本机应用，缺省 web'),
      'requireConfirm': _bool('每次签名是否需要在宿主确认，缺省 true'),
    },
    required: <String>['label'],
    returns: <String, String>{
      'state.key': '身份依据公开字段：id / label / target / targetKind / publicKey / fingerprint / requireConfirm / createdAt / updatedAt',
    },
    permissions: const <String>{'vault.key'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.key.list',
    group: 'vault',
    summary: '列出当前插件名下的身份依据公开字段（绝不含私钥）。',
    returns: <String, String>{
      'state.keys': '身份依据公开字段数组',
      'state.unlocked': '保险箱是否已解锁',
    },
    permissions: const <String>{'vault.key'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.key.sign',
    group: 'vault',
    summary: '用当前插件名下某条身份依据的私钥对挑战串签名；私钥不出宿主，需要确认时由宿主弹窗。',
    properties: <String, Object?>{
      'id': _str('身份依据 id'),
      'challenge': _str('一次性挑战串，最长 512 字'),
    },
    required: <String>['id', 'challenge'],
    returns: <String, String>{
      'state.id': '身份依据 id',
      'state.algorithm': '签名算法（Ed25519）',
      'state.signature': '对 challenge 的 base64 签名',
      'state.publicKey': '对应公钥',
      'state.fingerprint': '公钥指纹',
      'state.signedAt': '签名时间（UTC ISO8601）',
    },
    permissions: const <String>{'vault.key'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'vault.key.delete',
    group: 'vault',
    summary: '删除当前插件名下的一条身份依据。',
    properties: <String, Object?>{'id': _str('身份依据 id')},
    required: <String>['id'],
    returns: <String, String>{'state.deleted': '是否已删除'},
    permissions: const <String>{'vault.key'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'clipboard.write',
    group: 'clipboard',
    summary: '把文本写入系统剪贴板。',
    properties: <String, Object?>{'text': _str('要复制的文本')},
    required: <String>['text'],
    returns: <String, String>{'state.copied': '是否已写入'},
    permissions: const <String>{'clipboard'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),

  // -------------------------------------------------------------- library
  _spec(
    'library.status',
    group: 'library',
    summary: '查看资料库中当前插件导入的条目数量与分类分布（不需解锁保险箱）。',
    returns: <String, String>{
      'state.itemCount': '当前插件导入的条目数',
      'state.totalItemCount': '资料库全部条目数（未声明 library.shared 时等于 itemCount）',
      'state.buckets': '当前插件条目按分类桶计数：photo/video/document/attachment',
    },
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.items.list',
    group: 'library',
    summary:
        '分页列出资料库条目；默认只返回当前插件拥有的条目（scope=own，含本插件沙盒私有条目），'
        'scope=shared 可读用户共享资料库的条目，scope=all 合并两者；'
        'scope 非 own 时必须额外声明 library.shared 权限；'
        '返回不透明 library://item/<id> 地址，不含本地文件路径。',
    properties: <String, Object?>{
      'bucket': _str('分类桶：photo / video / document / attachment'),
      'mediaKind': _str(
        '媒体类型：image / video / audio / document / archive / other',
      ),
      'extension': _str('文件后缀，如 mp3、pdf'),
      'query': _str('按文件名或备注模糊搜索'),
      'favorite': _bool('只返回收藏 / 未收藏条目'),
      'scope': _str(
        'own（默认，仅本插件）/ shared（共享只读，需 library.shared）/ all（本插件 + 共享，需 library.shared）',
      ),
      'limit': _int('每页条数 1~200，默认 100'),
      'offset': _int('偏移量，默认 0'),
    },
    returns: <String, String>{
      'state.items': '条目数组：id / uri / bucket / extension / mediaKind / fileName / mime / sizeBytes / width / height / durationMs / takenAt / importedAt / note / favorite / folderId / owned / visibility（private/shared）',
      'state.total': '过滤后的总条数',
      'state.count': '当前页条数',
      'state.offset': '当前偏移量',
      'state.hasMore': '是否还有下一页',
    },
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),
  _spec(
    'library.item.get',
    group: 'library',
    summary:
        '按条目 id 或 library://item/<id> 读取单条元数据；其他插件独占的条目不可见，'
        '读取用户共享条目需额外声明 library.shared。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
    },
    returns: <String, String>{'state.item': '条目详情，字段同 library.items.list 的元素'},
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.item.import',
    group: 'library',
    summary:
        '把用户选中（ui.pick_file）的文件或目录导入当前插件的私有沙盒（资料库内 '
        'plugins/<pluginId>/ 目录）并归当前插件所有，默认 visibility=private，'
        '不出现在用户资料库默认视图；.ncm 会先解密成 mp3/flac 再入库；'
        '同内容命中共享资料库时直接复用该条目（不改归属），命中本插件沙盒时视为重复，'
        '不会复制第二份；后续只能更新或删除本插件拥有的条目，分享到资料库请用 library.item.share。',
    properties: <String, Object?>{
      'paths': _array('本地文件或目录绝对路径数组，单次最多 100 个', items: _str()),
    },
    required: <String>['paths'],
    returns: <String, String>{
      'state.added': '新增条数',
      'state.duplicates': '命中已有条目数',
      'state.skipped': '跳过数',
      'state.failed': '失败数',
      'state.hasChanges': '是否发生变化',
      'state.summary': '导入结果摘要',
      'state.items': '涉及条目数组（字段同 library.items.list，owned 表示是否归当前插件）',
      'state.errors': '逐项失败原因',
    },
    permissions: const <String>{'library', 'files'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 600,
  ),
  _spec(
    'library.item.update',
    group: 'library',
    summary: '修改当前插件导入的资料库条目元数据（文件名 / 备注 / 收藏）；共享条目只读。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
      'fileName': _str('新文件名，1~200 个字符且不含路径分隔符'),
      'note': _str('备注，最长 2000 个字符'),
      'favorite': _bool('是否收藏'),
    },
    returns: <String, String>{'state.item': '更新后的条目详情'},
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.item.delete',
    group: 'library',
    summary:
        '删除当前插件导入的一条资料库条目并移除对象文件；'
        '必须显式传 confirm: true，且被日记引用的条目会被拒绝删除。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
      'confirm': _bool('二次确认标记，必须为 true'),
    },
    returns: <String, String>{
      'state.deleted': '是否已删除',
      'state.id': '被删除的条目 id',
    },
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
      requiresConfirmation: true,
    ),
  ),
  _spec(
    'library.item.share',
    group: 'library',
    summary:
        '把当前插件沙盒里的私有条目分享到用户资料库：对象文件从插件沙盒目录搬到共享库，'
        '条目变为 shared，其他声明 library.shared 的插件随后可只读访问；'
        '共享库已有相同内容时拒绝。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
    },
    returns: <String, String>{'state.item': '分享后的条目详情（visibility 为 shared）'},
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.item.unshare',
    group: 'library',
    summary:
        '把当前插件分享过的共享条目收回为私有：对象文件搬回该插件沙盒目录，'
        '其他插件不再可见；只能操作由本插件分享的条目。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
    },
    returns: <String, String>{'state.item': '收回后的条目详情（visibility 为 private）'},
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.folders.list',
    group: 'library',
    summary:
        '只读列出用户资料库文件夹树（插件不能新建、改名或删除文件夹）；'
        '需要额外声明 library.shared 权限。',
    returns: <String, String>{
      'state.folders': '文件夹数组：id / name / note / coverItemId / sortOrder / parentId / createdAt / updatedAt',
      'state.count': '文件夹数量',
    },
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'library.item.metadata',
    group: 'library',
    summary:
        '读取资料库音频条目的标签（标题/歌手/专辑/时长/码率）与歌词；'
        '歌词优先取音频内嵌内容，其次读取原文件同目录同名 .lrc；'
        '读取用户共享条目需额外声明 library.shared。',
    properties: <String, Object?>{
      'id': _str('条目 id'),
      'uri': _str('library://item/<id> 地址；与 id 二选一'),
    },
    returns: <String, String>{
      'state.metadata': '标签对象：title / artist / album / albumArtist / durationMs / bitrate / sampleRate',
      'state.lyrics': '歌词行数组：timeMs / text；无歌词为空数组',
      'state.lyricSource': '歌词来源：embedded / sidecar / 空字符串',
      'state.coverUri':
          '内嵌封面的不透明短地址 library-cover://item/<id>；无封面为空字符串，直接交给 image 组件 src',
    },
    permissions: const <String>{'library'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'library.item.resolve',
    group: 'library',
    summary:
        '按本地文件路径批量查找已导入的资料库条目（用于把旧数据里的文件路径换算成 '
        'library://item/<id> 引用）；返回不暴露本地路径，其他插件独占的条目视为不存在；'
        '命中用户共享条目需额外声明 library.shared。',
    properties: <String, Object?>{
      'paths': _array('本地文件绝对路径数组，单次最多 500 个', items: _str()),
    },
    required: <String>['paths'],
    returns: <String, String>{
      'state.entries':
          '数组：path（调用方传入的路径）/ item（字段同 library.items.list，找不到为 null）',
    },
    permissions: const <String>{'library', 'files'},
    access: const PluginActionAccess(
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 60,
  ),

  // -------------------------------------------------------- audio.playback
  _spec(
    'audio.playback.play',
    group: 'audio',
    summary:
        '把资料库里的音频条目装载为播放队列并开始播放；条目必须对当前插件可见且为音频，'
        '播放用户共享条目需额外声明 library.shared。'
        '播放状态变化和进度通过事件源 audio.playback 推送（channel 为当前插件 id）。',
    properties: <String, Object?>{
      'items': _array(
        '资料库条目 id 或 library://item/<id> 地址数组，最多 200 首',
        items: _str(),
      ),
      'startIndex': _int('从队列第几首开始，默认 0'),
      'positionMs': _int('从第几毫秒开始播放，默认 0'),
    },
    required: <String>['items'],
    returns: <String, String>{
      'state.initialized': '播放器是否已初始化',
      'state.playing': '是否正在播放',
      'state.volume': '音量 0~1',
      'state.positionMs': '当前播放位置（毫秒）',
      'state.durationMs': '当前曲目总时长（毫秒）',
      'state.currentItemId': '当前曲目的资料库条目 id',
      'state.currentUri': '当前曲目的 library://item/<id> 地址',
      'state.playMode': '播放模式：sequence / loopAll / loopOne / shuffle',
      'state.queueUris': '当前播放队列的条目地址数组',
      'state.queueLength': '队列长度',
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
    timeoutSeconds: 30,
  ),
  _spec(
    'audio.playback.status',
    group: 'audio',
    summary: '读取当前音频播放状态（曲目、进度、音量、队列）；未初始化时 playing=false。',
    returns: <String, String>{
      'state.initialized': '播放器是否已初始化',
      'state.playing': '是否正在播放',
      'state.volume': '音量 0~1',
      'state.positionMs': '当前播放位置（毫秒）',
      'state.durationMs': '当前曲目总时长（毫秒）',
      'state.currentItemId': '当前曲目的资料库条目 id',
      'state.currentUri': '当前曲目的 library://item/<id> 地址',
      'state.playMode': '播放模式：sequence / loopAll / loopOne / shuffle',
      'state.queueUris': '当前播放队列的条目地址数组',
      'state.queueLength': '队列长度',
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  for (final action in const <String>['toggle', 'stop', 'next', 'previous'])
    _spec(
      'audio.playback.$action',
      group: 'audio',
      summary: switch (action) {
        'toggle' => '切换播放 / 暂停。',
        'stop' => '暂停并把播放位置归零。',
        'next' => '切到下一首。',
        _ => '切到上一首。',
      },
      returns: <String, String>{
        'state.initialized': '播放器是否已初始化',
        'state.playing': '是否正在播放',
        'state.positionMs': '当前播放位置（毫秒）',
        'state.currentItemId': '当前曲目的资料库条目 id',
        'state.playMode': '播放模式：sequence / loopAll / loopOne / shuffle',
      },
      permissions: const <String>{'audio.output'},
      access: const PluginActionAccess(
        publishers: <String>{'com.dobuilder'},
        minTrust: PluginTrust.market,
        exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
      ),
    ),
  _spec(
    'audio.playback.cycle_play_mode',
    group: 'audio',
    summary: '按「顺序 → 列表循环 → 单曲循环 → 随机」切换播放模式。',
    returns: <String, String>{
      'state.playMode': '切换后的播放模式：sequence / loopAll / loopOne / shuffle',
      'state.playing': '是否正在播放',
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.playback.seek',
    group: 'audio',
    summary: '把播放位置跳到指定毫秒。',
    properties: <String, Object?>{'positionMs': _int('目标位置（毫秒，非负）')},
    required: <String>['positionMs'],
    returns: <String, String>{
      'state.playing': '是否正在播放',
      'state.positionMs': '跳转后的播放位置（毫秒）',
      'state.currentItemId': '当前曲目的资料库条目 id',
    },
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
  _spec(
    'audio.playback.set_volume',
    group: 'audio',
    summary: '设置播放音量（0~1）。',
    properties: <String, Object?>{
      'volume': <String, Object?>{'type': 'number', 'description': '音量，0~1'},
    },
    required: <String>['volume'],
    returns: <String, String>{'state.volume': '设置后的音量'},
    permissions: const <String>{'audio.output'},
    access: const PluginActionAccess(
      publishers: <String>{'com.dobuilder'},
      minTrust: PluginTrust.market,
      exposures: <PluginExposure>{PluginExposure.ui, PluginExposure.script},
    ),
  ),
]);
