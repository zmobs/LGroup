import 'package:path/path.dart' as p;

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

/// 一个文件的打开方案。
class FileOpenPlan {
  const FileOpenPlan({required this.kind, required this.action});

  final FileOpenKind kind;
  final FileOpenAction action;

  @override
  String toString() => 'FileOpenPlan(${kind.name} -> ${action.name})';
}

/// 「支持类型」展示用的一组后缀。
class FileOpenExtensionGroup {
  const FileOpenExtensionGroup({
    required this.kind,
    required this.action,
    required this.label,
    required this.description,
    required this.extensions,
    this.hasCustomExtensions = false,
  });

  /// 文件种类；与 [FileOpenPlan.kind] 同一语义。
  final FileOpenKind kind;

  /// 这组文件被交给谁；与 [FileOpenPlan.action] 同一语义。
  final FileOpenAction action;

  /// 分组名，如「文本」「图片」。
  final String label;

  /// 一句话说明这组文件在页里怎么打开。
  final String description;

  /// 后缀（不带点，小写）。与 [resolve] 的判定顺序一致：同一后缀只出现
  /// 在先命中的那一组，不会重复列在两处。
  final List<String> extensions;

  /// 这组是否包含用户自定义后缀（目前只有文本组可能为 true）。
  final bool hasCustomExtensions;
}

/// 文件种类与打开方式的唯一判定入口。
///
/// 判定本身不复制扩展名表：文本/图片复用 [ProjectFileService]（含用户记住的
/// 自定义文本后缀），音视频/文档/压缩包复用 [LibraryMediaTypes]，音频支持
/// 范围复用 [MusicLibraryService]。新增一种格式时只改这里 + 页面的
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

  /// 「支持的文件类型」展示数据：按 [resolve] 的判定顺序把各源的后缀表
  /// 汇总成分组，同一后缀只落在先命中的分组，列表与实际打开行为不会漂移。
  ///
  /// 特殊文件名（Dockerfile、README、.gitignore 等，无后缀也按文本打开）
  /// 不进后缀列表，在文本组的说明里提示。
  static List<FileOpenExtensionGroup> supportedExtensionGroups() {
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

    // 判定顺序：文本 → 图片 → 音频 → 数据库 → 资料库分类。
    final text = withoutDot(ProjectFileService.supportedTextExtensions);
    final image = withoutDot(ProjectFileService.supportedImageExtensions)
        .where((e) => !text.contains(e))
        .toList();
    final audio =
        MusicLibraryService.supportedExtensions
            .map((e) => e.toLowerCase())
            .followedBy(const ['ncm'])
            .where((e) => !text.contains(e) && !image.contains(e))
            .toList()
          ..sort();
    final database = withoutDot(databaseExtensions)
        .where(
          (e) => !text.contains(e) && !image.contains(e) && !audio.contains(e),
        )
        .toList();
    final systemImage =
        LibraryMediaTypes.imageExtensions
            .where(
              (e) =>
                  !text.contains(e) &&
                  !image.contains(e) &&
                  !audio.contains(e) &&
                  !database.contains(e),
            )
            .toList()
          ..sort();
    final video =
        LibraryMediaTypes.videoExtensions
            .where(
              (e) =>
                  !text.contains(e) &&
                  !image.contains(e) &&
                  !audio.contains(e) &&
                  !database.contains(e) &&
                  !systemImage.contains(e),
            )
            .toList()
          ..sort();
    final document =
        LibraryMediaTypes.documentExtensions
            .where(
              (e) =>
                  !text.contains(e) &&
                  !image.contains(e) &&
                  !audio.contains(e) &&
                  !database.contains(e) &&
                  !systemImage.contains(e) &&
                  !video.contains(e),
            )
            .toList()
          ..sort();
    final archive =
        LibraryMediaTypes.archiveExtensions
            .where(
              (e) =>
                  !text.contains(e) &&
                  !image.contains(e) &&
                  !audio.contains(e) &&
                  !database.contains(e) &&
                  !systemImage.contains(e) &&
                  !video.contains(e) &&
                  !document.contains(e),
            )
            .toList()
          ..sort();

    final hasCustom = ProjectFileService.hasCustomTextExtensions;

    return [
      FileOpenExtensionGroup(
        kind: FileOpenKind.text,
        action: FileOpenAction.editText,
        label: '文本',
        description:
            '页内直接编辑保存；Dockerfile、README、.gitignore 等'
            '常见无后缀文件也按文本打开，还可以自定义更多后缀。',
        extensions: text,
        hasCustomExtensions: hasCustom,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.image,
        action: FileOpenAction.previewImage,
        label: '图片',
        description: '页内预览，支持缩放平移。',
        extensions: image,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.audio,
        action: FileOpenAction.playAudio,
        label: '音频',
        description: '交给「音乐」模块播放，ncm 会先解密转换。',
        extensions: audio,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.database,
        action: FileOpenAction.openSystem,
        label: '数据库',
        description: '交给系统默认程序。',
        extensions: database,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.image,
        action: FileOpenAction.openSystem,
        label: '图片（交给系统）',
        description: '资料库认识但页内暂不渲染，交给系统程序打开。',
        extensions: systemImage,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.video,
        action: FileOpenAction.openSystem,
        label: '视频',
        description: '交给系统默认程序打开。',
        extensions: video,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.document,
        action: FileOpenAction.openSystem,
        label: '文档',
        description: '交给系统默认程序打开；txt、md、csv 等文本后缀在「文本」组。',
        extensions: document,
      ),
      FileOpenExtensionGroup(
        kind: FileOpenKind.archive,
        action: FileOpenAction.openSystem,
        label: '压缩包',
        description: '交给系统默认程序打开。',
        extensions: archive,
      ),
    ];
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
    // 音频以音乐模块的可导入范围为准，覆盖 ncm。
    if (MusicLibraryService.isImportableFile(path)) {
      return const FileOpenPlan(
        kind: FileOpenKind.audio,
        action: FileOpenAction.playAudio,
      );
    }
    if (databaseExtensions.contains(p.extension(path).toLowerCase())) {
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
