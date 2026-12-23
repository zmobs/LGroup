import 'package:path/path.dart' as p;

import '../data/app_config.dart';
import '../data/library_media_types.dart';
import '../models/library_item.dart';
import 'music_library_service.dart';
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
///
/// 新增格式时优先扩展这里（例如未来的 `previewPdf` / `openPlugin`），
/// 不要在页面、目录树里各写一套扩展名判断。
enum FileOpenAction {
  /// 页内文本编辑并保存。
  editText,

  /// 页内图片预览（缩放、平移）。
  previewImage,

  /// 交给「音乐」模块播放（链接入曲库，不复制文件）。
  playAudio,

  /// 交给系统默认关联程序。
  openSystem,
}

/// 应用内置的阅读能力。
///
/// 「文件阅读」的支持类型表按它分组：一行就是一个内置阅读器，
/// 交给系统默认程序打开的格式不再进入这张表。
enum FileReadCapability { text, image, audio }

extension FileReadCapabilityMeta on FileReadCapability {
  /// 这一行对应的文件种类；与 [FileOpenPlan.kind] 同一语义。
  FileOpenKind get kind => switch (this) {
    FileReadCapability.text => FileOpenKind.text,
    FileReadCapability.image => FileOpenKind.image,
    FileReadCapability.audio => FileOpenKind.audio,
  };

  /// 这一行的打开方式；与 [FileOpenPlan.action] 同一语义。
  FileOpenAction get action => switch (this) {
    FileReadCapability.text => FileOpenAction.editText,
    FileReadCapability.image => FileOpenAction.previewImage,
    FileReadCapability.audio => FileOpenAction.playAudio,
  };

  String get label => switch (this) {
    FileReadCapability.text => '文本阅读器',
    FileReadCapability.image => '图片查看器',
    FileReadCapability.audio => '音乐播放器',
  };

  String get description => switch (this) {
    FileReadCapability.text =>
      '页内直接编辑保存；Dockerfile、README、.gitignore 等常见无后缀文件也按文本打开。',
    FileReadCapability.image => '页内预览，支持缩放平移。',
    FileReadCapability.audio => '交给「音乐」模块播放，ncm 会先解密转换。',
  };
}

/// 「文件阅读」支持类型表的一行。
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

/// 文件种类与打开方式的唯一判定入口。
///
/// 判定本身不复制扩展名表：文本/图片复用 [ProjectFileService]（含用户自定义与
/// 禁用的后缀），音频复用 [MusicLibraryService] 的基础后缀并叠加用户在
/// 「文件阅读」里的增删。新增一种内置阅读能力时改这里 + 页面的
/// `switch (plan.action)` 分支。
class FileOpenRegistry {
  const FileOpenRegistry._();

  /// 数据库文件先交给系统程序；后续接入 sqlite 插件时只改这里的 action。
  static const Set<String> databaseExtensions = <String>{
    '.db',
    '.sqlite',
    '.sqlite3',
    '.db3',
  };

  static const String _audioExtensionsKey = 'audioFileExtensions';
  static const String _removedAudioExtensionsKey = 'removedAudioFileExtensions';

  /// 用户在「文件阅读」里给音乐播放器追加的后缀（不带点）。
  static final Set<String> _customAudioExtensions = <String>{};

  /// 用户在「文件阅读」里从音乐播放器移除的内置后缀（不带点）。
  static final Set<String> _removedAudioExtensions = <String>{};

  static final RegExp _extensionPattern = RegExp(r'^[a-z0-9][a-z0-9+_-]*$');

  static Set<String> get _baseAudioExtensions => <String>{
    ...MusicLibraryService.supportedExtensions.map((e) => e.toLowerCase()),
    'ncm',
  };

  /// 音乐播放器当前支持的后缀（不带点）。
  static Set<String> get supportedAudioExtensions =>
      <String>{..._baseAudioExtensions, ..._customAudioExtensions}
        ..removeAll(_removedAudioExtensions);

  /// 「文件阅读」支持类型表：每行一个内置阅读器，只列应用自己打开的能力。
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

    // 判定顺序：文本 → 图片 → 音频。同一后缀只归第一个命中的阅读器。
    final text = withoutDot(ProjectFileService.supportedTextExtensions);
    final image = withoutDot(ProjectFileService.supportedImageExtensions)
        .where((e) => !text.contains(e))
        .toList();
    final audio =
        supportedAudioExtensions
            .where((e) => !text.contains(e) && !image.contains(e))
            .toList()
          ..sort();

    return [
      FileReadCapabilitySupport(
        capability: FileReadCapability.text,
        extensions: text,
      ),
      FileReadCapabilitySupport(
        capability: FileReadCapability.image,
        extensions: image,
      ),
      FileReadCapabilitySupport(
        capability: FileReadCapability.audio,
        extensions: audio,
      ),
    ];
  }

  /// 启动时载入用户对三个内置阅读器的后缀增删。
  static Future<void> loadCapabilityExtensions({AppConfig? config}) async {
    final source = config ?? AppConfig.instance;
    await ProjectFileService.loadCustomTextExtensions(config: source);
    await ProjectFileService.loadCustomImageExtensions(config: source);
    final added = await source.readStringListSetting(_audioExtensionsKey);
    final removed = await source.readStringListSetting(
      _removedAudioExtensionsKey,
    );
    _customAudioExtensions
      ..clear()
      ..addAll(added.map((e) => _normalize(e)).whereType<String>());
    _removedAudioExtensions
      ..clear()
      ..addAll(removed.map((e) => _normalize(e)).whereType<String>());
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
        break;
      case FileReadCapability.image:
        await ProjectFileService.addCustomImageExtension(
          '.$extension',
          config: config,
        );
        break;
      case FileReadCapability.audio:
        _removedAudioExtensions.remove(extension);
        _customAudioExtensions.add(extension);
        await _persistAudioExtensions(config);
        break;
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
        break;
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
        break;
      case FileReadCapability.audio:
        if (!supportedAudioExtensions.contains(extension)) {
          return;
        }
        _customAudioExtensions.remove(extension);
        if (_baseAudioExtensions.contains(extension)) {
          _removedAudioExtensions.add(extension);
        }
        await _persistAudioExtensions(config);
        break;
    }
  }

  static Future<void> _persistAudioExtensions(AppConfig config) async {
    await config.writeStringListSetting(
      _audioExtensionsKey,
      _customAudioExtensions.toList()..sort(),
    );
    await config.writeStringListSetting(
      _removedAudioExtensionsKey,
      _removedAudioExtensions.toList()..sort(),
    );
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
    final audioExtension = extension.startsWith('.')
        ? extension.substring(1)
        : extension;
    if (supportedAudioExtensions.contains(audioExtension)) {
      return const FileOpenPlan(
        kind: FileOpenKind.audio,
        action: FileOpenAction.playAudio,
      );
    }
    // 用户从音乐播放器移除的内置音频后缀：不再交给音乐模块，也不落回
    // 资料库分类里的 audio 分支，直接交系统程序。
    if (_removedAudioExtensions.contains(audioExtension)) {
      return const FileOpenPlan(
        kind: FileOpenKind.audio,
        action: FileOpenAction.openSystem,
      );
    }
    if (databaseExtensions.contains(extension)) {
      return const FileOpenPlan(
        kind: FileOpenKind.database,
        action: FileOpenAction.openSystem,
      );
    }

    return switch (LibraryMediaTypes.kindForPath(path)) {
      LibraryMediaKind.audio => const FileOpenPlan(
        kind: FileOpenKind.audio,
        action: FileOpenAction.playAudio,
      ),
      // heic/heif 等资料库认识但当前无法在页内渲染的图片，先交系统程序。
      LibraryMediaKind.image => const FileOpenPlan(
        kind: FileOpenKind.image,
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
