import 'package:path/path.dart' as p;

import '../data/app_config.dart';
import '../data/library_media_types.dart';
import '../models/library_item.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'project_file_service.dart';

/// 文件种类：只描述「这是什么」，不描述「由谁打开」。
enum FileOpenKind {
  text,
  image,
  audio,
  video,
  document,
  archive,
  database,
  binary,
}

/// 打开方式的来源。
enum FileOpenOrigin { builtIn, plugin, system }

/// 文件打开时交给宿主页面执行的动作。
///
/// 注册表只负责「谁支持这个文件」与排序；具体展示、页内预览、系统打开和插件
/// 跳转由宿主通过这个接口承接，避免 core/app_kit 反向依赖桌面页面。
abstract interface class FileOpenHost {
  /// 在文件浏览页内预览/编辑文本或图片。
  Future<void> previewInPage(String path);

  /// 交给系统默认关联程序打开。
  Future<void> openSystem(String path);

  /// 透传给插件注册的打开方式。
  Future<void> openWithPlugin(PluginFileOpenOpener opener, String path);
}

/// 一次打开请求：路径 + 宿主实现。
class FileOpenInvocation {
  const FileOpenInvocation({required this.path, required this.host});

  final String path;
  final FileOpenHost host;
}

/// 一个已注册的文件实现器。
///
/// 每种实现器可以覆盖多个扩展名：内置文本/图片阅读器、插件打开方式与系统
/// 默认程序都实现同一接口，由 [FileOpenRegistry] 统一排序与分发。
abstract interface class FileOpenHandler {
  String get id;
  String get label;
  FileOpenOrigin get origin;
  String get actionLabel;
  String get description;

  bool supports(String path);

  Future<void> open(FileOpenInvocation invocation);
}

/// 应用内置的阅读能力。
///
/// 「文件浏览」的支持类型表按它分组：一行就是一个内置阅读器，
/// 交给系统默认程序或插件打开方式处理的格式不再进入这张表。
enum FileReadCapability { text, image }

extension FileReadCapabilityMeta on FileReadCapability {
  /// 这一行对应的文件种类；与 [FileOpenRegistry.kindForPath] 同一语义。
  FileOpenKind get kind => switch (this) {
    FileReadCapability.text => FileOpenKind.text,
    FileReadCapability.image => FileOpenKind.image,
  };

  /// 这一行的打开方式说明。
  String get actionLabel => switch (this) {
    FileReadCapability.text => '页内编辑',
    FileReadCapability.image => '页内预览',
  };

  /// 注册表里对应实现器的稳定 id。
  String get handlerId => switch (this) {
    FileReadCapability.text => textFileOpenerId,
    FileReadCapability.image => imageFileOpenerId,
  };

  String get label => switch (this) {
    FileReadCapability.text => '文本阅读器',
    FileReadCapability.image => '图片查看器',
  };

  String get description => switch (this) {
    FileReadCapability.text =>
      '页内直接编辑保存；Dockerfile、README、.gitignore 等常见无后缀文件也按文本打开。',
    FileReadCapability.image => '页内预览，支持缩放平移。',
  };
}

/// 内置文本阅读器实现器 id。
const String textFileOpenerId = 'builtin_text';

/// 内置图片查看器实现器 id。
const String imageFileOpenerId = 'builtin_image';

/// 系统默认程序实现器 id。
const String systemFileOpenerId = 'system';

/// 内置文本/图片阅读器的统一实现器。
class BuiltInFileOpenHandler implements FileOpenHandler {
  const BuiltInFileOpenHandler(this.capability);

  final FileReadCapability capability;

  @override
  String get id => capability.handlerId;

  @override
  String get label => capability.label;

  @override
  FileOpenOrigin get origin => FileOpenOrigin.builtIn;

  @override
  String get actionLabel => capability.actionLabel;

  @override
  String get description => capability.description;

  @override
  bool supports(String path) => switch (capability) {
    FileReadCapability.text => ProjectFileService.isTextFile(path),
    FileReadCapability.image => ProjectFileService.isImageFile(path),
  };

  @override
  Future<void> open(FileOpenInvocation invocation) =>
      invocation.host.previewInPage(invocation.path);
}

/// 系统默认程序实现器：兜底且永远可用，排在内置与插件之后。
class SystemFileOpenHandler implements FileOpenHandler {
  const SystemFileOpenHandler();

  @override
  String get id => systemFileOpenerId;

  @override
  String get label => '交给系统默认程序';

  @override
  FileOpenOrigin get origin => FileOpenOrigin.system;

  @override
  String get actionLabel => '系统打开';

  @override
  String get description => '用系统默认关联程序打开该文件。';

  @override
  bool supports(String path) => true;

  @override
  Future<void> open(FileOpenInvocation invocation) =>
      invocation.host.openSystem(invocation.path);
}

/// 插件在 manifest.fileOpeners 里注册的一种文件打开方式。
class PluginFileOpenOpener {
  const PluginFileOpenOpener({
    required this.pluginId,
    required this.pluginName,
    required this.id,
    required this.label,
    required this.extensions,
    required this.action,
  });

  final String pluginId;
  final String pluginName;
  final String id;
  final String label;
  final List<String> extensions;
  final String action;

  /// 菜单里展示的名称：插件名与打开方式名相同则只显示一次。
  String get displayLabel =>
      pluginName == label ? label : '$pluginName · $label';

  bool supportsPath(String path) {
    final extension = p.extension(path).toLowerCase();
    if (!extension.startsWith('.') || extension.length < 2) {
      return false;
    }
    return extensions.contains(extension.substring(1));
  }
}

/// 插件打开方式对应的实现器。
class PluginFileOpenHandler implements FileOpenHandler {
  const PluginFileOpenHandler(this.opener);

  final PluginFileOpenOpener opener;

  @override
  String get id => 'plugin:${opener.pluginId}:${opener.id}';

  @override
  String get label => opener.displayLabel;

  @override
  FileOpenOrigin get origin => FileOpenOrigin.plugin;

  @override
  String get actionLabel => '插件打开';

  @override
  String get description => '由插件「${opener.pluginName}」打开。';

  @override
  bool supports(String path) => opener.supportsPath(path);

  @override
  Future<void> open(FileOpenInvocation invocation) =>
      invocation.host.openWithPlugin(opener, invocation.path);
}

/// 「文件浏览」支持类型表的一行。
class FileReadCapabilitySupport {
  const FileReadCapabilitySupport({
    required this.capability,
    required this.extensions,
  });

  final FileReadCapability capability;

  /// 后缀（不带点，小写且已排序）。
  final List<String> extensions;

  FileOpenKind get kind => capability.kind;

  String get actionLabel => capability.actionLabel;

  String get label => capability.label;

  String get description => capability.description;
}

/// 文件种类与打开方式的唯一判定入口。
///
/// 判定本身不复制扩展名表：文本/图片复用 [ProjectFileService]（含用户自定义与
/// 禁用的后缀）。内置实现器、插件打开方式与系统默认程序统一注册在这里，页面
/// 只消费 [handlersForPath] 返回的有序候选，不再按文件类型写分发 switch。
class FileOpenRegistry {
  const FileOpenRegistry._();

  /// 内置实现器，顺序即默认优先级：文本优先于图片。
  static const List<FileOpenHandler> builtInHandlers = <FileOpenHandler>[
    BuiltInFileOpenHandler(FileReadCapability.text),
    BuiltInFileOpenHandler(FileReadCapability.image),
  ];

  /// 系统默认程序实现器。
  static const SystemFileOpenHandler systemHandler = SystemFileOpenHandler();

  /// 数据库文件先交给系统程序；后续接入插件打开方式时只改注册表。
  static const Set<String> databaseExtensions = <String>{
    '.db',
    '.sqlite',
    '.sqlite3',
    '.db3',
  };

  static List<PluginFileOpenOpener> _pluginOpeners =
      const <PluginFileOpenOpener>[];

  /// 当前已安装并启用插件注册的文件打开方式。
  static List<PluginFileOpenOpener> get pluginOpeners => _pluginOpeners;

  /// 插件打开方式对应的实现器。
  static List<FileOpenHandler> get pluginHandlers => <FileOpenHandler>[
    for (final opener in _pluginOpeners) PluginFileOpenHandler(opener),
  ];

  /// 按插件目录同步注册的打开方式；安装/卸载/启停后由菜单直接读取最新值。
  static void syncPluginOpeners(Iterable<PluginHostEntry> entries) {
    final openers = <PluginFileOpenOpener>[];
    for (final entry in entries) {
      if (!entry.usable || entry.manifest.fileOpeners.isEmpty) {
        continue;
      }
      for (final opener in entry.manifest.fileOpeners) {
        openers.add(
          PluginFileOpenOpener(
            pluginId: entry.manifest.id,
            pluginName: entry.manifest.name,
            id: opener.id,
            label: opener.label,
            extensions: opener.extensions,
            action: opener.action,
          ),
        );
      }
    }
    _pluginOpeners = List<PluginFileOpenOpener>.unmodifiable(openers);
  }

  /// 某个文件可用的插件打开方式（后缀大小写不敏感、不带点）。
  static List<PluginFileOpenOpener> openersForPath(String path) {
    return <PluginFileOpenOpener>[
      for (final opener in _pluginOpeners)
        if (opener.supportsPath(path)) opener,
    ];
  }

  /// 某个文件的有序打开候选：内置实现器 → 插件实现器 → 系统默认程序。
  ///
  /// 内置实现器同一时刻最多命中一个（文本优先于图片），保证同后缀不会同时
  /// 出现两个内置入口；系统实现器恒在最后作为兜底。
  static List<FileOpenHandler> handlersForPath(String path) {
    final handlers = <FileOpenHandler>[];
    for (final handler in builtInHandlers) {
      if (handler.supports(path)) {
        handlers.add(handler);
        break;
      }
    }
    handlers.addAll(pluginHandlers.where((handler) => handler.supports(path)));
    handlers.add(systemHandler);
    return handlers;
  }

  /// 默认打开方式：候选列表的第一项。
  static FileOpenHandler defaultHandlerForPath(String path) =>
      handlersForPath(path).first;

  /// 按稳定 id 取当前注册的实现器（内置 + 插件 + 系统）。
  static FileOpenHandler? handlerById(String id) {
    for (final handler in builtInHandlers) {
      if (handler.id == id) {
        return handler;
      }
    }
    for (final handler in pluginHandlers) {
      if (handler.id == id) {
        return handler;
      }
    }
    if (systemHandler.id == id) {
      return systemHandler;
    }
    return null;
  }

  /// 「文件浏览」支持类型表：每行一个内置阅读器，只列应用自己打开的能力。
  static List<FileReadCapabilitySupport> readCapabilities() {
    List<String> withoutDot(Set<String> raw) {
      return raw
          .map(
            (e) => e.startsWith('.')
                ? e.substring(1).toLowerCase()
                : e.toLowerCase(),
          )
          .toList()
        ..sort();
    }

    // 判定顺序：文本 → 图片。同一后缀只归第一个命中的阅读器。
    final text = withoutDot(ProjectFileService.supportedTextExtensions);
    final image = withoutDot(ProjectFileService.supportedImageExtensions)
        .where((e) => !text.contains(e))
        .toList();

    return [
      FileReadCapabilitySupport(
        capability: FileReadCapability.text,
        extensions: text,
      ),
      FileReadCapabilitySupport(
        capability: FileReadCapability.image,
        extensions: image,
      ),
    ];
  }

  /// 启动时载入用户对内置阅读器的后缀增删。
  static Future<void> loadCapabilityExtensions({AppConfig? config}) async {
    final source = config ?? AppConfig.instance;
    await ProjectFileService.loadCustomTextExtensions(config: source);
    await ProjectFileService.loadCustomImageExtensions(config: source);
  }

  /// 给某个内置阅读器添加后缀；成功返回 null，失败返回给用户看的提示。
  ///
  /// 同一后缀只归属一个阅读器：加到这一行时会从其他行移除，
  /// 避免「表格里同一后缀出现两次，实际打开却只认第一个」。
  static Future<String?> addExtension(
    FileReadCapability capability,
    String raw, {
    AppConfig? config,
  }) async {
    final extension = _normalize(raw);
    if (extension == null) {
      return '后缀只能包含字母、数字、+、-、_';
    }
    final source = config ?? AppConfig.instance;
    for (final other in FileReadCapability.values) {
      if (other == capability) {
        continue;
      }
      await _disableExtension(other, extension, source);
    }
    await _enableExtension(capability, extension, source);
    return null;
  }

  /// 从某个内置阅读器移除后缀（内置后缀会被记住为禁用，可再次加回）。
  static Future<void> removeExtension(
    FileReadCapability capability,
    String raw, {
    AppConfig? config,
  }) async {
    final extension = _normalize(raw);
    if (extension == null) {
      return;
    }
    await _disableExtension(
      capability,
      extension,
      config ?? AppConfig.instance,
    );
  }

  static Future<void> _enableExtension(
    FileReadCapability capability,
    String extension,
    AppConfig config,
  ) async {
    switch (capability) {
      case FileReadCapability.text:
        await ProjectFileService.addCustomTextExtension(
          '.$extension',
          config: config,
        );
      case FileReadCapability.image:
        await ProjectFileService.addCustomImageExtension(
          '.$extension',
          config: config,
        );
    }
  }

  static Future<void> _disableExtension(
    FileReadCapability capability,
    String extension,
    AppConfig config,
  ) async {
    switch (capability) {
      case FileReadCapability.text:
        if (!ProjectFileService.supportedTextExtensions.contains(
          '.$extension',
        )) {
          return;
        }
        await ProjectFileService.removeTextExtension(
          '.$extension',
          config: config,
        );
      case FileReadCapability.image:
        if (!ProjectFileService.supportedImageExtensions.contains(
          '.$extension',
        )) {
          return;
        }
        await ProjectFileService.removeImageExtension(
          '.$extension',
          config: config,
        );
    }
  }

  /// 把用户输入归一化成不带点的小写后缀；非法输入返回 null。
  static String? _normalize(String raw) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty) {
      return null;
    }
    final extension = trimmed.startsWith('.') ? trimmed.substring(1) : trimmed;
    if (!_extensionPattern.hasMatch(extension)) {
      return null;
    }
    return extension;
  }

  static final RegExp _extensionPattern = RegExp(r'^[a-z0-9][a-z0-9+_-]*$');

  /// 文件种类判定，与默认打开实现器保持一致。
  static FileOpenKind kindForPath(String path) {
    if (ProjectFileService.isTextFile(path)) {
      return FileOpenKind.text;
    }
    if (ProjectFileService.isImageFile(path)) {
      return FileOpenKind.image;
    }
    final extension = p.extension(path).toLowerCase();
    if (databaseExtensions.contains(extension)) {
      return FileOpenKind.database;
    }

    return switch (LibraryMediaTypes.kindForPath(path)) {
      // heic/heif 等资料库认识但当前无法在页内渲染的图片，先交系统程序。
      LibraryMediaKind.image => FileOpenKind.image,
      LibraryMediaKind.audio => FileOpenKind.audio,
      LibraryMediaKind.video => FileOpenKind.video,
      LibraryMediaKind.document => FileOpenKind.document,
      LibraryMediaKind.archive => FileOpenKind.archive,
      LibraryMediaKind.other => FileOpenKind.binary,
    };
  }
}
