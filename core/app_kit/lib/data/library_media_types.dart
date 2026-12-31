import 'package:path/path.dart' as p;

import '../models/library_item.dart';

/// 资料库的媒体类型判定（图标、打开方式、MIME）。
///
/// 只负责「这是什么种类的文件」；文件落到哪个分类桶由
/// `data/library_type_rules.dart` 的全局后缀规则决定。
class LibraryMediaTypes {
  LibraryMediaTypes._();

  static const List<String> imageExtensions = <String>[
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'bmp',
    'heic',
    'heif',
  ];

  static const List<String> videoExtensions = <String>[
    'mp4',
    'mov',
    'm4v',
    'avi',
    'mkv',
    'webm',
    'wmv',
    'flv',
    'mpg',
    'mpeg',
    '3gp',
    'ts',
    'm2ts',
  ];

  static const List<String> audioExtensions = <String>[
    'mp3',
    'flac',
    'wav',
    'ogg',
    'oga',
    'm4a',
    'aac',
    'opus',
  ];

  static const List<String> archiveExtensions = <String>[
    'zip',
    'rar',
    '7z',
    'tar',
    'gz',
  ];

  static const Set<String> _documentExtensions = <String>{
    'pdf',
    'doc',
    'docx',
    'txt',
    'md',
    'markdown',
    'rtf',
    'xls',
    'xlsx',
    'csv',
    'ppt',
    'pptx',
    'json',
    'xml',
    'html',
    'htm',
  };

  static final Map<String, String> _mimeByExtension = <String, String>{
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'm4v': 'video/x-m4v',
    'avi': 'video/x-msvideo',
    'mkv': 'video/x-matroska',
    'pdf': 'application/pdf',
    'zip': 'application/zip',
    'rar': 'application/vnd.rar',
    '7z': 'application/x-7z-compressed',
    'tar': 'application/x-tar',
    'gz': 'application/gzip',
    'txt': 'text/plain',
    'md': 'text/markdown',
    'json': 'application/json',
    'xml': 'application/xml',
    'html': 'text/html',
    'htm': 'text/html',
  };

  /// 文档类后缀。文本类后缀归 [ProjectFileService] 判定，两者有重叠
  /// （txt、md、csv 等），打开方式以 [FileOpenRegistry.handlersForPath] 的
  /// 内置实现器顺序为准；这里的列表只供「支持类型」展示用。
  static Set<String> get documentExtensions => _documentExtensions;

  static String extensionOf(String path) {
    final extension = p.extension(path).toLowerCase();
    return extension.isEmpty ? '' : extension.substring(1);
  }

  static LibraryMediaKind kindForPath(String path) {
    final extension = extensionOf(path);
    if (imageExtensions.contains(extension)) {
      return LibraryMediaKind.image;
    }
    if (videoExtensions.contains(extension)) {
      return LibraryMediaKind.video;
    }
    if (audioExtensions.contains(extension)) {
      return LibraryMediaKind.audio;
    }
    if (archiveExtensions.contains(extension)) {
      return LibraryMediaKind.archive;
    }
    if (_documentExtensions.contains(extension)) {
      return LibraryMediaKind.document;
    }
    return LibraryMediaKind.other;
  }

  static bool isImagePath(String path) =>
      kindForPath(path) == LibraryMediaKind.image;

  static bool isVideoPath(String path) =>
      kindForPath(path) == LibraryMediaKind.video;

  static String mimeForPath(String path) {
    return _mimeByExtension[extensionOf(path)] ?? '';
  }

  static String extensionForSave(String path) {
    final extension = p.extension(path);
    if (extension.isEmpty) {
      return '';
    }
    if (!RegExp(r'^\.[A-Za-z0-9]{1,10}$').hasMatch(extension)) {
      return '';
    }
    return extension.toLowerCase();
  }
}
