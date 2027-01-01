import '../models/quick_tool.dart';
import 'quick_tool_registry.dart';

/// 内置快捷入口的稳定 id。用户启用态按这个 id 持久化，改名等于丢配置。
const String jsConsoleQuickToolId = 'builtin_js_console';
const String opencodeCleanerQuickToolId = 'builtin_opencode_cleaner';
const String qrCodeQuickToolId = 'builtin_qr_code';
const String musicPlayerQuickToolId = 'builtin_music_player';
const String keyboardMusicQuickToolId = 'builtin_keyboard_music';
const String bookmarksQuickToolId = 'builtin_web_bookmarks';
const String dualScreenQuickToolId = 'builtin_dual_screen';
const String filesQuickToolId = 'builtin_files_browser';
const String screenshotQuickToolId = 'builtin_screenshot';

/// JS 控制台为官方插件包；入口随账号插件清单与本机安装态显隐/置灰。
const String jsConsoleQuickToolPluginId = 'com.dobuilder.js_console';

/// OpenCode 额度为官方插件包；入口随账号插件清单与本机安装态显隐/置灰。
const String opencodePluginId = 'com.dobuilder.opencode';

/// 二维码已迁为随包分发的插件包；入口随账号插件清单与本机安装态出现/置灰。
const String qrCodeQuickToolPluginId = 'com.dobuilder.qr_code';

/// 网址收藏已迁为随包分发的插件包；入口随账号插件清单与本机安装态出现/置灰。
const String bookmarksQuickToolPluginId = 'com.dobuilder.web_bookmarks';

/// 音乐键盘已迁为官方插件包；入口随账号插件清单与本机安装态出现/置灰。
const String keyboardMusicQuickToolPluginId = 'com.dobuilder.keyboard_music';

/// 音乐已彻底插件化：快捷入口随 `com.dobuilder.music` 安装态出现/置灰。
const String musicPluginQuickToolPluginId = 'com.dobuilder.music';

const QuickTool jsConsoleQuickTool = QuickTool(
  id: jsConsoleQuickToolId,
  iconKey: 'terminal',
  label: 'JS 控制台',
  kind: QuickToolKind.plugin,
  builtIn: true,
  pluginId: jsConsoleQuickToolPluginId,
);

const QuickTool opencodeCleanerQuickTool = QuickTool(
  id: opencodeCleanerQuickToolId,
  iconKey: 'clean',
  label: 'OpenCode 额度',
  kind: QuickToolKind.opencodeCleaner,
  builtIn: true,
  pluginId: opencodePluginId,
);

/// 翻倍入口固定在快捷栏第一个独立分组，不可编辑/移除。
const QuickTool dualScreenQuickTool = QuickTool(
  id: dualScreenQuickToolId,
  iconKey: 'split',
  label: '双屏',
  kind: QuickToolKind.dualScreen,
  builtIn: true,
  pinned: true,
);

/// 文件浏览已从侧栏移到顶部快捷入口：固定在快捷栏第一个独立分组，
/// 不可关闭/移除，保证移除侧栏入口后仍然始终可达；点击跳转到 files 分区，
/// 保险箱门禁由分区自身（个人数据组）继续把关。
const QuickTool filesQuickTool = QuickTool(
  id: filesQuickToolId,
  iconKey: 'folder',
  label: '文件浏览',
  kind: QuickToolKind.section,
  sectionId: 'files',
  builtIn: true,
  pinned: true,
);

/// 截图：点击后截整屏并打开选区浮层，保存进资料库或复制到剪贴板。
const QuickTool screenshotQuickTool = QuickTool(
  id: screenshotQuickToolId,
  iconKey: 'screenshot',
  label: '截图',
  kind: QuickToolKind.screenshot,
  builtIn: true,
);

const QuickTool qrCodeQuickTool = QuickTool(
  id: qrCodeQuickToolId,
  iconKey: 'qr',
  label: '二维码',
  kind: QuickToolKind.plugin,
  builtIn: true,
  pluginId: qrCodeQuickToolPluginId,
);

const QuickTool musicPlayerQuickTool = QuickTool(
  id: musicPlayerQuickToolId,
  iconKey: 'music',
  label: '音乐',
  kind: QuickToolKind.plugin,
  builtIn: true,
  pluginId: musicPluginQuickToolPluginId,
);

const QuickTool keyboardMusicQuickTool = QuickTool(
  id: keyboardMusicQuickToolId,
  iconKey: 'piano',
  label: '音乐键盘',
  kind: QuickToolKind.plugin,
  builtIn: true,
  pluginId: keyboardMusicQuickToolPluginId,
);

const QuickTool bookmarksQuickTool = QuickTool(
  id: bookmarksQuickToolId,
  iconKey: 'bookmarks',
  label: '网址收藏',
  kind: QuickToolKind.plugin,
  builtIn: true,
  pluginId: bookmarksQuickToolPluginId,
);

/// 随程序发布的内置入口；用户可在「管理快捷入口」里打开或关闭。
final List<QuickToolProvider> kBuiltInQuickToolProviders = <QuickToolProvider>[
  const QuickToolProvider(tool: jsConsoleQuickTool),
  const QuickToolProvider(tool: dualScreenQuickTool),
  const QuickToolProvider(tool: filesQuickTool),
  const QuickToolProvider(tool: screenshotQuickTool),
  const QuickToolProvider(tool: opencodeCleanerQuickTool),
  const QuickToolProvider(tool: qrCodeQuickTool),
  const QuickToolProvider(tool: musicPlayerQuickTool),
  const QuickToolProvider(tool: keyboardMusicQuickTool),
  const QuickToolProvider(tool: bookmarksQuickTool),
];
