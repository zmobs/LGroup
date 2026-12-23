import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';
import 'package:path/path.dart' as p;

import '../core/atomic_file.dart';
import '../data/app_config.dart';

class ProjectFileException implements Exception {
  const ProjectFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 读取/保存文本时识别的编码，保存时按原文件编码写回。
enum _TextEncoding { utf8, utf8Bom, utf16Le, utf16Be, gbk }

class ProjectFileItem {
  const ProjectFileItem({
    required this.path,
    required this.name,
    required this.isDirectory,
  });

  final String path;
  final String name;
  final bool isDirectory;

  // 用完整路径判断：用户对单个文件选择过「以文本打开」时，放行的是路径而不是
  // 扩展名，只有传路径才能命中那条规则。
  bool get isTextFile => !isDirectory && ProjectFileService.isTextFile(path);

  bool get isImage => !isDirectory && ProjectFileService.isImageFile(path);
}

class ProjectFileService {
  static const int maxTextFileBytes = 5 * 1024 * 1024;
  static const int maxImageFileBytes = 25 * 1024 * 1024;
  static const int _textProbeBytes = 8 * 1024;

  /// 用户选择"默认以文本打开此类文件"时记住的扩展名。
  static final Set<String> _customTextExtensions = <String>{};

  /// 用户在「文件阅读」里禁用掉的内置文本后缀。
  static final Set<String> _removedTextExtensions = <String>{};

  /// 用户在「文件阅读」里给图片阅读器追加的后缀。
  static final Set<String> _customImageExtensions = <String>{};

  /// 用户在「文件阅读」里禁用掉的内置图片后缀。
  static final Set<String> _removedImageExtensions = <String>{};

  /// 用户对单个文件点了「以文本打开」但没勾选默认时，本次运行内按文本处理的
  /// 绝对路径。只放行这一个文件，不改变同扩展名其他文件的判定。
  static final Set<String> _acceptedTextPaths = <String>{};

  static const String _removedTextExtensionsKey = 'removedTextFileExtensions';
  static const String _customImageExtensionsKey = 'imageFileExtensions';
  static const String _removedImageExtensionsKey = 'removedImageFileExtensions';

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.wbmp',
  };

  static const Set<String> _textExtensions = {
    '.txt',
    '.md',
    '.markdown',
    '.json',
    '.jsonc',
    '.yaml',
    '.yml',
    '.toml',
    '.ini',
    '.cfg',
    '.conf',
    '.properties',
    // PEM 证书 / 私钥按 RFC 7468 本身就是文本，直接按文本打开。
    '.pem',
    '.xml',
    '.html',
    '.htm',
    '.css',
    '.scss',
    '.sass',
    '.less',
    '.js',
    '.jsx',
    '.mjs',
    '.cjs',
    '.ts',
    '.tsx',
    '.vue',
    '.svelte',
    '.dart',
    '.java',
    '.kt',
    '.kts',
    '.gradle',
    '.groovy',
    '.py',
    '.rb',
    '.php',
    '.go',
    '.rs',
    '.c',
    '.h',
    '.cc',
    '.cpp',
    '.hpp',
    '.cs',
    '.m',
    '.mm',
    '.swift',
    '.lua',
    '.pl',
    '.r',
    '.sql',
    '.sh',
    '.bash',
    '.zsh',
    '.ps1',
    '.bat',
    '.cmd',
    '.dockerfile',
    '.env',
    '.gitignore',
    '.gitattributes',
    '.editorconfig',
    '.lock',
    '.log',
    '.csv',
    '.tsv',
  };

  static const Set<String> _textFileNames = {
    'dockerfile',
    'makefile',
    'cmakelists.txt',
    'license',
    'readme',
    'changelog',
    '.gitignore',
    '.gitattributes',
    '.editorconfig',
    '.env',
  };

  static bool isTextFile(String nameOrPath) {
    final name = p.basename(nameOrPath).toLowerCase();
    if (_textFileNames.contains(name)) {
      return true;
    }
    final extension = p.extension(name);
    if (!_removedTextExtensions.contains(extension) &&
        (_textExtensions.contains(extension) ||
            _customTextExtensions.contains(extension))) {
      return true;
    }
    // 用户对单个文件确认过「以文本打开」：只放行这个绝对路径。传进来的如果
    // 只是文件名（列表渲染等），不在这里做绝对路径归一化，避免每行都算路径。
    return p.isAbsolute(nameOrPath) &&
        _acceptedTextPaths.contains(_pathKey(nameOrPath));
  }

  static String _pathKey(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// 记下用户已确认「以文本打开」的单个文件。
  ///
  /// 与 [addCustomTextExtension] 的区别：这里不记住扩展名，只影响当前文件，
  /// 下次启动或打开同类型的其他文件仍会重新询问。
  static void acceptTextFile(String path) {
    if (path.trim().isEmpty) {
      return;
    }
    _acceptedTextPaths.add(_pathKey(path));
  }

  static bool isImageFile(String nameOrPath) {
    final extension = p.extension(p.basename(nameOrPath)).toLowerCase();
    if (_removedImageExtensions.contains(extension)) {
      return false;
    }
    return _imageExtensions.contains(extension) ||
        _customImageExtensions.contains(extension);
  }

  static Set<String> get supportedTextExtensions {
    return <String>{..._textExtensions, ..._customTextExtensions}
      ..removeAll(_removedTextExtensions);
  }

  /// 用户是否已自定义文本后缀（「文件阅读」面板据此提示）。
  static bool get hasCustomTextExtensions => _customTextExtensions.isNotEmpty;

  static Set<String> get supportedImageExtensions {
    return <String>{..._imageExtensions, ..._customImageExtensions}
      ..removeAll(_removedImageExtensions);
  }

  static bool isSupportedFile(String nameOrPath) {
    return isTextFile(nameOrPath) || isImageFile(nameOrPath);
  }

  /// 启动时载入用户记住的扩展名，供同步的 [isTextFile] 使用。
  static Future<void> loadCustomTextExtensions({AppConfig? config}) async {
    final source = config ?? AppConfig.instance;
    final extensions = await source.readTextFileExtensions();
    final removed = await source.readStringListSetting(
      _removedTextExtensionsKey,
    );
    _customTextExtensions
      ..clear()
      ..addAll(extensions.map((extension) => extension.toLowerCase()));
    _removedTextExtensions
      ..clear()
      ..addAll(removed.map((extension) => extension.toLowerCase()));
  }

  /// 启动时载入图片阅读器追加 / 禁用的后缀。
  static Future<void> loadCustomImageExtensions({AppConfig? config}) async {
    final source = config ?? AppConfig.instance;
    final added = await source.readStringListSetting(_customImageExtensionsKey);
    final removed = await source.readStringListSetting(
      _removedImageExtensionsKey,
    );
    _customImageExtensions
      ..clear()
      ..addAll(added.map((extension) => extension.toLowerCase()));
    _removedImageExtensions
      ..clear()
      ..addAll(removed.map((extension) => extension.toLowerCase()));
  }

  /// 记住某个扩展名，以后同类文件直接以文本打开，不再询问。
  static Future<void> addCustomTextExtension(
    String extension, {
    AppConfig? config,
  }) async {
    final normalized = extension.toLowerCase();
    if (!normalized.startsWith('.')) {
      return;
    }
    _removedTextExtensions.remove(normalized);
    if (!_customTextExtensions.add(normalized)) {
      return;
    }
    final source = config ?? AppConfig.instance;
    try {
      await source.writeStringListSetting(
        _removedTextExtensionsKey,
        _removedTextExtensions.toList()..sort(),
      );
      await source.writeTextFileExtensions(
        _customTextExtensions.toList()..sort(),
      );
    } catch (_) {
      // 写配置失败不影响本次打开，只是下次启动不会保留这个偏好。
    }
  }

  /// 给图片阅读器追加一个后缀。
  static Future<void> addCustomImageExtension(
    String extension, {
    AppConfig? config,
  }) async {
    final normalized = extension.toLowerCase();
    if (!normalized.startsWith('.')) {
      return;
    }
    _removedImageExtensions.remove(normalized);
    if (!_customImageExtensions.add(normalized)) {
      return;
    }
    final source = config ?? AppConfig.instance;
    try {
      await source.writeStringListSetting(
        _removedImageExtensionsKey,
        _removedImageExtensions.toList()..sort(),
      );
      await source.writeStringListSetting(
        _customImageExtensionsKey,
        _customImageExtensions.toList()..sort(),
      );
    } catch (_) {
      // 写配置失败不影响本次打开，只是下次启动不会保留这个偏好。
    }
  }

  /// 从文本阅读器移除一个后缀：内置的记入禁用表，自定义的直接删掉。
  static Future<void> removeTextExtension(
    String extension, {
    AppConfig? config,
  }) async {
    final normalized = extension.toLowerCase();
    if (normalized.isEmpty) {
      return;
    }
    _customTextExtensions.remove(normalized);
    if (_textExtensions.contains(normalized)) {
      _removedTextExtensions.add(normalized);
    } else {
      _removedTextExtensions.remove(normalized);
    }
    final source = config ?? AppConfig.instance;
    try {
      await source.writeTextFileExtensions(
        _customTextExtensions.toList()..sort(),
      );
      await source.writeStringListSetting(
        _removedTextExtensionsKey,
        _removedTextExtensions.toList()..sort(),
      );
    } catch (_) {
      // 写配置失败不影响本次会话的判定。
    }
  }

  /// 从图片阅读器移除一个后缀：内置的记入禁用表，自定义的直接删掉。
  static Future<void> removeImageExtension(
    String extension, {
    AppConfig? config,
  }) async {
    final normalized = extension.toLowerCase();
    if (normalized.isEmpty) {
      return;
    }
    _customImageExtensions.remove(normalized);
    if (_imageExtensions.contains(normalized)) {
      _removedImageExtensions.add(normalized);
    } else {
      _removedImageExtensions.remove(normalized);
    }
    final source = config ?? AppConfig.instance;
    try {
      await source.writeStringListSetting(
        _customImageExtensionsKey,
        _customImageExtensions.toList()..sort(),
      );
      await source.writeStringListSetting(
        _removedImageExtensionsKey,
        _removedImageExtensions.toList()..sort(),
      );
    } catch (_) {
      // 写配置失败不影响本次会话的判定。
    }
  }

  /// 读取文件头判断是否适合作为文本打开，用于扩展名未知时的兜底。
  /// 二进制内容（含 NUL 或大量控制字符）返回 false，避免打开后乱码。
  ///
  /// NUL 不再直接判死：UTF-16 文本的 ASCII 部分天然带 NUL，Windows 上
  /// `reg export`、PowerShell 5 的 `>` 输出都是这种编码。带 BOM 或字节
  /// 交替为零时按 UTF-16 解码后再判断。
  static Future<bool> looksLikeText(String path) async {
    final file = File(path);
    RandomAccessFile? handle;
    try {
      handle = await file.open();
      final bytes = await handle.read(_textProbeBytes);
      if (bytes.isEmpty) {
        return true;
      }
      final text = _decodeProbe(bytes);
      if (text == null) {
        return false;
      }
      if (text.isEmpty) {
        return true;
      }
      var control = 0;
      var total = 0;
      for (final rune in text.runes) {
        total++;
        final isAllowedWhitespace =
            rune == 0x09 || rune == 0x0A || rune == 0x0D;
        if ((rune < 0x20 && !isAllowedWhitespace) || rune == 0xFFFD) {
          control++;
        }
      }
      return total == 0 || control / total < 0.05;
    } on FileSystemException {
      return false;
    } finally {
      await handle?.close();
    }
  }

  /// 把文件字节解码成文本：UTF-8（含 BOM）→ UTF-16（BOM / 交替 NUL）→
  /// GBK（中文 Windows 的 ANSI 文本）。都失败时按 UTF-8 容错解码，保证
  /// 已确认「以文本打开」的文件至少不会抛异常。
  static String decodeTextBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      return '';
    }
    if (_hasPrefix(bytes, const [0xEF, 0xBB, 0xBF])) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    if (_hasPrefix(bytes, const [0xFF, 0xFE])) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: true);
    }
    if (_hasPrefix(bytes, const [0xFE, 0xFF])) {
      return _decodeUtf16(bytes.sublist(2), littleEndian: false);
    }
    final bomlessUtf16 = _decodeBomlessUtf16(bytes);
    if (bomlessUtf16 != null) {
      return bomlessUtf16;
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
  }

  /// 探测用解码：无法确认是文本（例如随机二进制）时返回 null。
  static String? _decodeProbe(Uint8List bytes) {
    if (_hasPrefix(bytes, const [0xFF, 0xFE]) ||
        _hasPrefix(bytes, const [0xFE, 0xFF])) {
      return decodeTextBytes(bytes);
    }
    if (bytes.contains(0)) {
      // 没有 UTF-16 BOM 时，只有字节明显按两个一组交替为零才当作 UTF-16；
      // 其余带 NUL 的内容按二进制处理。
      return _decodeBomlessUtf16(bytes);
    }
    return decodeTextBytes(bytes);
  }

  static bool _hasPrefix(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) {
      return false;
    }
    for (var index = 0; index < prefix.length; index++) {
      if (bytes[index] != prefix[index]) {
        return false;
      }
    }
    return true;
  }

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final length = bytes.length ~/ 2;
    final units = Uint16List(length);
    for (var index = 0; index < length; index++) {
      final first = bytes[index * 2];
      final second = bytes[index * 2 + 1];
      units[index] = littleEndian
          ? (second << 8) | first
          : (first << 8) | second;
    }
    return String.fromCharCodes(units);
  }

  /// 无 BOM 的 UTF-16 常见于截断或二次转码的文件：ASCII 字符会让偶数位或
  /// 奇数位字节大量为零，按比例判定方向，避免把普通二进制当成文本。
  static String? _decodeBomlessUtf16(Uint8List bytes) {
    final littleEndian = _bomlessUtf16LittleEndian(bytes);
    if (littleEndian == null) {
      return null;
    }
    return _decodeUtf16(bytes, littleEndian: littleEndian);
  }

  /// 返回 true 表示 UTF-16LE，false 表示 UTF-16BE，null 表示看不出是 UTF-16。
  static bool? _bomlessUtf16LittleEndian(Uint8List bytes) {
    final pairs = bytes.length ~/ 2;
    if (pairs < 4) {
      return null;
    }
    var evenZero = 0;
    var oddZero = 0;
    for (var index = 0; index < pairs; index++) {
      if (bytes[index * 2] == 0) {
        evenZero++;
      }
      if (bytes[index * 2 + 1] == 0) {
        oddZero++;
      }
    }
    final evenRatio = evenZero / pairs;
    final oddRatio = oddZero / pairs;
    if (oddRatio > 0.3 && evenRatio < 0.05) {
      return true;
    }
    if (evenRatio > 0.3 && oddRatio < 0.05) {
      return false;
    }
    return null;
  }

  static Future<List<ProjectFileItem>> listDirectory(String path) async {
    final directory = Directory(path);
    if (!await directory.exists()) {
      throw const ProjectFileException('目录不存在或已被移动');
    }

    final items = <ProjectFileItem>[];
    try {
      await for (final entity in directory.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (entity is Directory) {
          items.add(
            ProjectFileItem(path: entity.path, name: name, isDirectory: true),
          );
        } else if (entity is File) {
          items.add(
            ProjectFileItem(path: entity.path, name: name, isDirectory: false),
          );
        }
      }
    } on FileSystemException catch (error) {
      throw ProjectFileException('无法读取目录：${error.message}');
    }

    items.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return items;
  }

  static Future<String> readTextFile(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw const ProjectFileException('文件不存在或已被移动');
    }

    final length = await file.length();
    if (length > maxTextFileBytes) {
      throw const ProjectFileException('文件超过 5 MB，暂不支持在应用内编辑');
    }

    try {
      final bytes = await file.readAsBytes();
      final text = decodeTextBytes(bytes);
      return text.startsWith('\uFEFF') ? text.substring(1) : text;
    } on FileSystemException catch (error) {
      throw ProjectFileException('无法读取文件：${error.message}');
    }
  }

  static Future<Uint8List> readImageFile(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw const ProjectFileException('文件不存在或已被移动');
    }

    final length = await file.length();
    if (length > maxImageFileBytes) {
      throw const ProjectFileException('图片超过 25 MB，暂不支持预览');
    }

    try {
      return await file.readAsBytes();
    } on FileSystemException catch (error) {
      throw ProjectFileException('无法读取图片：${error.message}');
    }
  }

  static Future<void> writeTextFile(String path, String content) async {
    final file = File(path);
    try {
      // 保留原文件编码：UTF-16 的 .ps1 / .reg 写成 UTF-8 会破坏文件，
      // GBK 的旧文本也不应该因为一次编辑就变成乱码。
      final encoding = await _detectExistingEncoding(file);
      await writeBytesAtomically(file, _encodeText(content, encoding));
    } on FileSystemException catch (error) {
      throw ProjectFileException('无法保存文件：${error.message}');
    }
  }

  static Future<_TextEncoding> _detectExistingEncoding(File file) async {
    try {
      if (!await file.exists()) {
        return _TextEncoding.utf8;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        return _TextEncoding.utf8;
      }
      if (_hasPrefix(bytes, const [0xEF, 0xBB, 0xBF])) {
        return _TextEncoding.utf8Bom;
      }
      if (_hasPrefix(bytes, const [0xFF, 0xFE])) {
        return _TextEncoding.utf16Le;
      }
      if (_hasPrefix(bytes, const [0xFE, 0xFF])) {
        return _TextEncoding.utf16Be;
      }
      final littleEndian = _bomlessUtf16LittleEndian(bytes);
      if (littleEndian == true) {
        return _TextEncoding.utf16Le;
      }
      if (littleEndian == false) {
        return _TextEncoding.utf16Be;
      }
      try {
        utf8.decode(bytes);
        return _TextEncoding.utf8;
      } on FormatException {
        try {
          gbk.decode(bytes);
          return _TextEncoding.gbk;
        } catch (_) {
          return _TextEncoding.utf8;
        }
      }
    } on FileSystemException {
      return _TextEncoding.utf8;
    }
  }

  static List<int> _encodeText(String content, _TextEncoding encoding) {
    switch (encoding) {
      case _TextEncoding.utf8:
        return utf8.encode(content);
      case _TextEncoding.utf8Bom:
        return <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(content)];
      case _TextEncoding.utf16Le:
        return _encodeUtf16(content, littleEndian: true);
      case _TextEncoding.utf16Be:
        return _encodeUtf16(content, littleEndian: false);
      case _TextEncoding.gbk:
        try {
          return gbk.encode(content);
        } catch (_) {
          // 新内容含有 GBK 表示不了的字符时退回 UTF-8，至少不丢内容。
          return utf8.encode(content);
        }
    }
  }

  static List<int> _encodeUtf16(String content, {required bool littleEndian}) {
    final bytes = <int>[
      if (littleEndian) ...[0xFF, 0xFE] else ...[0xFE, 0xFF],
    ];
    for (final unit in content.codeUnits) {
      if (littleEndian) {
        bytes
          ..add(unit & 0xFF)
          ..add(unit >> 8);
      } else {
        bytes
          ..add(unit >> 8)
          ..add(unit & 0xFF);
      }
    }
    return bytes;
  }
}
