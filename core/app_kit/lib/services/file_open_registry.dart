import 'package:path/path.dart' as p;

import '../data/app_config.dart';
import '../data/library_media_types.dart';
import '../models/library_item.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'project_file_service.dart';

/// 文件种类：只描述「这是什么」，不描述「在哪里打开」。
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

/// 打开动作：页面按它决定把文件交给谁。
enum FileOpenAction {
  /// 页内文本编辑并保存。
  editText,

  /// 页内图片预览（缩放、平移）。
  previewImage,

  /// 交给系统默认关联程序；插件注册的打开方式由 [FileOpenRegistry.openersForPath] 提供。
  openSystem,
}

/// 应用内置的阅读能力。
///
/// 「文件浏览」的支持类型表按它分组：一行就是一个内置阅读器，
/// 交给系统默认程序或插件打开方式处理的格式不再进入这张表。
enum FileReadCapability { text, image }

extension FileReadCapabilityMeta on FileReadCapability {
  /// 这一行对应的文件种类；与 [FileOpenPlan.kind] 同一语义。
  FileOpenKind get kind => switch (this) {
    FileReadCapability.text => FileOpenKind.text,
    FileReadCapability.image => FileOpenKind.image,
  };

  /// 这一行的打开方式；与 [FileOpenPlan.action] 同一语义。
  FileOpenAction get action => switch (this) {
    FileReadCapability.text => FileOpenAction.editText,
    FileReadCapability.image => FileOpenAction.previewImage,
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

  FileOpenAction get action => capability.action;

  String get label => capability.label;

  String get description => capability.description;
}

/// 一个文件的打开方案。
class FileOpenPlan {
  const FileOpenPlan({required this.kind, required this.action});

  final FileOpenKind kind;
  final FileOpenAction action;

  @override
  String toString() => 'FileOpenPlan(${kind.name} -> ${action.name})';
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
}

/// 文件种类与打开方式的唯一判定入口。
///
/// 判定本身不复制扩展名表：文本/图片复用 [ProjectFileService]（含用户自定义与
/// 禁用的后缀）。音频等交给「加入资料库 / 交给系统默认程序 / 插件注册打开方式」，
/// 宿主不再内置任何音乐或播放器概念。新增一种内置阅读能力时改这里 + 页面的
/// `switch (plan.action)` 分支。
class FileOpenRegistry {
  const FileOpenRegistry._();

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
    final extension = p.extension(path).toLowerCase();
    if (!extension.startsWith('.') || extension.length < 2) {
      return const <PluginFileOpenOpener>[];
    }
    final bare = extension.substring(1);
    return <PluginFileOpenOpener>[
      for (final opener in _pluginOpeners)
        if (opener.extensions.contains(bare)) opener,
    ];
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

  static FileOpenPlan resolve(String path) {
    if (ProjectFileService.isTextFile(path)) {
      return const FileOpenPlan(
        kind: FileOpenKind.text,
        action: FileOpenAction.editText,
      );
    }
    if (ProjectFileService.isImageFile(path)) {
      return const FileOpenPlan(
        kind: FileOpenKind.image,
        action: FileOpenAction.previewImage,
      );
    }
    final extension = p.extension(path).toLowerCase();
    if (databaseExtensions.contains(extension)) {
      return const FileOpenPlan(
        kind: FileOpenKind.database,
        action: FileOpenAction.openSystem,
      );
    }

    return switch (LibraryMediaTypes.kindForPath(path)) {
      // heic/heif 等资料库认识但当前无法在页内渲染的图片，先交系统程序。
      LibraryMediaKind.image => const FileOpenPlan(
        kind: FileOpenKind.image,
        action: FileOpenAction.openSystem,
      ),
      LibraryMediaKind.audio => const FileOpenPlan(
        kind: FileOpenKind.audio,
        action: FileOpenAction.openSystem,
      ),
      LibraryMediaKind.video => const FileOpenPlan(
        kind: FileOpenKind.video,
        action: FileOpenAction.openSystem,
      ),
      LibraryMediaKind.document => const FileOpenPlan(
        kind: FileOpenKind.document,
        action: FileOpenAction.openSystem,
      ),
      LibraryMediaKind.archive => const FileOpenPlan(
        kind: FileOpenKind.archive,
        action: FileOpenAction.openSystem,
      ),
      LibraryMediaKind.other => const FileOpenPlan(
        kind: FileOpenKind.binary,
        action: FileOpenAction.openSystem,
      ),
    };
  }
}
