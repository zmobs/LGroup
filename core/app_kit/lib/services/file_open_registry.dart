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
