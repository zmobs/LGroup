import '../models/quick_tool.dart';
import 'plugins/plugin_catalog_service.dart';
import 'quick_tool_registry.dart';

/// 内置快捷入口的稳定 id。用户启用态按这个 id 持久化，改名等于丢配置。
const String openFileQuickToolId = 'builtin_open_file';
const String consoleQuickToolId = 'builtin_js_console';
const String opencodeCleanerQuickToolId = 'builtin_opencode_cleaner';
const String qrCodeQuickToolId = 'builtin_qr_code';
const String musicPlayerQuickToolId = 'builtin_music_player';
const String keyboardMusicQuickToolId = 'builtin_keyboard_music';
const String bookmarksQuickToolId = 'builtin_web_bookmarks';
const String dualScreenQuickToolId = 'builtin_dual_screen';
const String filesQuickToolId = 'builtin_files_browser';

/// 二维码已迁为随包分发的插件包；入口随安装态出现/消失。
const String qrCodeQuickToolPluginId = 'com.dobuilder.qr_code';

/// 网址收藏已迁为随包分发的插件包；入口随安装态出现/消失。
const String bookmarksQuickToolPluginId = 'com.dobuilder.web_bookmarks';

/// 音乐键盘已迁为官方插件包；入口随安装态出现/消失。
const String keyboardMusicQuickToolPluginId = 'com.dobuilder.keyboard_music';

/// 音乐已彻底插件化：快捷入口随 `com.dobuilder.music` 安装态出现/消失。
const String musicPluginQuickToolPluginId = 'com.dobuilder.music';

const QuickTool openFileQuickTool = QuickTool(
  id: openFileQuickToolId,
  iconKey: 'file',
  label: '打开文件',
  kind: QuickToolKind.openFile,
  builtIn: true,
);

const QuickTool consoleQuickTool = QuickTool(
  id: consoleQuickToolId,
  iconKey: 'terminal',
  label: 'JS 控制台',
  kind: QuickToolKind.console,
  builtIn: true,
);

const QuickTool opencodeCleanerQuickTool = QuickTool(
  id: opencodeCleanerQuickToolId,
  iconKey: 'clean',
  label: 'OpenCode 工具',
  kind: QuickToolKind.opencodeCleaner,
  builtIn: true,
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
  const QuickToolProvider(tool: openFileQuickTool),
  const QuickToolProvider(tool: consoleQuickTool),
  const QuickToolProvider(tool: dualScreenQuickTool),
  const QuickToolProvider(tool: filesQuickTool),
  const QuickToolProvider(tool: opencodeCleanerQuickTool),
  QuickToolProvider(tool: qrCodeQuickTool, isAvailable: _isQrCodeAvailable),
  QuickToolProvider(
    tool: musicPlayerQuickTool,
    isAvailable: _isMusicPluginAvailable,
  ),
  QuickToolProvider(
    tool: keyboardMusicQuickTool,
    isAvailable: _isKeyboardMusicAvailable,
  ),
  QuickToolProvider(
    tool: bookmarksQuickTool,
    isAvailable: _isBookmarksAvailable,
  ),
];

bool _isPluginAvailable(String pluginId) {
  final entry = PluginCatalogService.instance.entryFor(pluginId);
  return entry != null && entry.usable;
}

bool _isQrCodeAvailable() => _isPluginAvailable(qrCodeQuickToolPluginId);

bool _isMusicPluginAvailable() =>
    _isPluginAvailable(musicPluginQuickToolPluginId);

bool _isKeyboardMusicAvailable() =>
    _isPluginAvailable(keyboardMusicQuickToolPluginId);

bool _isBookmarksAvailable() => _isPluginAvailable(bookmarksQuickToolPluginId);
