import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/data/app_config.dart';
import 'package:dobuilder_app_kit/services/file_association_service.dart';
import 'package:dobuilder_app_kit/services/project_file_service.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 按指定端序把字符串编码成 UTF-16 字节，默认带 BOM。
List<int> _utf16Bytes(
  String text, {
  required bool littleEndian,
  bool bom = true,
}) {
  final bytes = <int>[
    if (bom) ...(littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]),
  ];
  for (final unit in text.codeUnits) {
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

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('do_builder_files_');
    // 每个用例都从空偏好开始，避免相互污染全局的自定义扩展名。
    await ProjectFileService.loadCustomTextExtensions(
      config: AppConfig(
        rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
      ),
    );
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  test('detects text files by name and extension', () {
    expect(ProjectFileService.isTextFile('notes.md'), isTrue);
    expect(ProjectFileService.isTextFile('src/main.dart'), isTrue);
    expect(ProjectFileService.isTextFile('Dockerfile'), isTrue);
    expect(ProjectFileService.isTextFile('.gitignore'), isTrue);
    expect(ProjectFileService.isTextFile('server.pem'), isTrue);
    expect(ProjectFileService.isTextFile('photo.png'), isFalse);
    expect(ProjectFileService.isTextFile('archive.zip'), isFalse);
    // 「打开方式」与文本白名单共用一份数据，PEM 和其他文本类型不能再漂移。
    if (Platform.isWindows) {
      expect(FileAssociationService.textExtensions, contains('.pem'));
      expect(
        FileAssociationService.textExtensions.toSet(),
        ProjectFileService.supportedTextExtensions,
      );
    }
  });

  test('every supported text extension is recognized case-insensitively', () {
    for (final extension in ProjectFileService.supportedTextExtensions) {
      expect(
        ProjectFileService.isTextFile('sample$extension'),
        isTrue,
        reason: '应识别文本扩展名 $extension',
      );
      expect(
        ProjectFileService.isTextFile('SAMPLE${extension.toUpperCase()}'),
        isTrue,
        reason: '扩展名应大小写不敏感：$extension',
      );
    }
  });

  test('binary formats stay unsupported by the text editor', () {
    for (final name in [
      'archive.zip',
      'setup.exe',
      'library.dll',
      'manual.pdf',
      'report.docx',
      'key.p12',
      'key.pfx',
      'key.der',
      'store.jks',
      'movie.mp4',
    ]) {
      expect(ProjectFileService.isTextFile(name), isFalse, reason: name);
    }
    // 图片仍按图片预览，不会被当成文本。
    expect(ProjectFileService.isImageFile('photo.png'), isTrue);
    expect(ProjectFileService.isTextFile('photo.png'), isFalse);
  });

  test('detects images and reads image bytes', () async {
    expect(ProjectFileService.isImageFile('photo.png'), isTrue);
    expect(ProjectFileService.isImageFile(r'assets\photo.JPEG'), isTrue);
    expect(ProjectFileService.isImageFile('notes.md'), isFalse);

    final image = File(p.join(tempDirectory.path, 'pixel.png'));
    await image.writeAsBytes([1, 2, 3, 4]);

    final bytes = await ProjectFileService.readImageFile(image.path);
    expect(bytes, [1, 2, 3, 4]);
  });

  test('lists directories first and reads and writes text', () async {
    final notes = File(p.join(tempDirectory.path, 'notes.md'));
    final image = File(p.join(tempDirectory.path, 'photo.png'));
    final folders = Directory(p.join(tempDirectory.path, 'src'));
    await notes.writeAsString('hello');
    await image.writeAsBytes([0, 1, 2]);
    await folders.create();

    final items = await ProjectFileService.listDirectory(tempDirectory.path);
    expect(items.map((item) => item.name), ['src', 'notes.md', 'photo.png']);
    expect(items.first.isDirectory, isTrue);

    final content = await ProjectFileService.readTextFile(notes.path);
    expect(content, 'hello');

    await ProjectFileService.writeTextFile(notes.path, 'updated');
    expect(await notes.readAsString(), 'updated');
  });

  test('probes file content before trusting an unknown extension', () async {
    final textFile = File(p.join(tempDirectory.path, 'manual.pub'));
    await textFile.writeAsString('name: demo\nversion: 1.0\n');
    final binaryFile = File(p.join(tempDirectory.path, 'binary.pub'));
    await binaryFile.writeAsBytes([0x50, 0x4B, 0x03, 0x04, 0, 0, 0, 0]);

    expect(await ProjectFileService.looksLikeText(textFile.path), isTrue);
    expect(await ProjectFileService.looksLikeText(binaryFile.path), isFalse);
  });

  test('detects and decodes UTF-16 text with BOM', () async {
    const content = '第一行\nsecond line 😀\n';
    for (final littleEndian in [true, false]) {
      final file = File(
        p.join(
          tempDirectory.path,
          littleEndian ? 'utf16le.note' : 'utf16be.note',
        ),
      );
      await file.writeAsBytes(_utf16Bytes(content, littleEndian: littleEndian));

      expect(
        await ProjectFileService.looksLikeText(file.path),
        isTrue,
        reason: 'UTF-16 ${littleEndian ? 'LE' : 'BE'} 应被识别为文本',
      );
      expect(await ProjectFileService.readTextFile(file.path), content);
    }
  });

  test('detects UTF-16 text without BOM by alternating NUL bytes', () async {
    const content = 'name: demo\nversion: 1.0\n';
    final file = File(p.join(tempDirectory.path, 'bomless.note'));
    await file.writeAsBytes(
      _utf16Bytes(content, littleEndian: true, bom: false),
    );

    expect(await ProjectFileService.looksLikeText(file.path), isTrue);
    expect(await ProjectFileService.readTextFile(file.path), content);
  });

  test('falls back to GBK for ANSI Chinese text', () async {
    const content = '中文配置\n第二行\n';
    final file = File(p.join(tempDirectory.path, 'ansi.note'));
    await file.writeAsBytes(gbk.encode(content));

    expect(await ProjectFileService.looksLikeText(file.path), isTrue);
    expect(await ProjectFileService.readTextFile(file.path), content);
  });

  test('strips UTF-8 BOM when reading text', () async {
    final file = File(p.join(tempDirectory.path, 'bom.txt'));
    await file.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode('带 BOM 的文本\n')]);

    expect(await ProjectFileService.readTextFile(file.path), '带 BOM 的文本\n');
  });

  test('saves text back in its original UTF-16 encoding', () async {
    const updated = '更新后的内容\n第二行\n';
    for (final littleEndian in [true, false]) {
      final file = File(
        p.join(
          tempDirectory.path,
          littleEndian ? 'save-utf16le.txt' : 'save-utf16be.txt',
        ),
      );
      await file.writeAsBytes(_utf16Bytes('旧内容\n', littleEndian: littleEndian));

      await ProjectFileService.writeTextFile(file.path, updated);

      final bytes = await file.readAsBytes();
      expect(bytes.sublist(0, 2), littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]);
      expect(await ProjectFileService.readTextFile(file.path), updated);
    }
  });

  test('saves GBK text back as GBK', () async {
    const updated = '更新配置\n';
    final file = File(p.join(tempDirectory.path, 'save-ansi.txt'));
    await file.writeAsBytes(gbk.encode('旧配置\n'));

    await ProjectFileService.writeTextFile(file.path, updated);

    expect(await ProjectFileService.readTextFile(file.path), updated);
    expect(gbk.decode(await file.readAsBytes()), updated);
  });

  test('keeps UTF-8 BOM when saving', () async {
    final file = File(p.join(tempDirectory.path, 'save-bom.txt'));
    await file.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode('旧内容\n')]);

    await ProjectFileService.writeTextFile(file.path, '新内容\n');

    final bytes = await file.readAsBytes();
    expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
    expect(await ProjectFileService.readTextFile(file.path), '新内容\n');
  });

  test('remembers extensions chosen to open as text by default', () async {
    final config = AppConfig(
      rootDirectory: Directory(p.join(tempDirectory.path, 'config')),
    );
    expect(ProjectFileService.isTextFile('manual.pub'), isFalse);

    await ProjectFileService.addCustomTextExtension('.PUB', config: config);

    expect(ProjectFileService.isTextFile('manual.pub'), isTrue);
    expect(ProjectFileService.isTextFile('MANUAL.PUB'), isTrue);
    expect(ProjectFileService.supportedTextExtensions, contains('.pub'));
    expect(await config.readTextFileExtensions(), ['.pub']);

    await ProjectFileService.loadCustomTextExtensions(config: config);
    expect(ProjectFileService.isTextFile('manual.pub'), isTrue);
  });

  test(
    'accepts one unknown file as text without remembering its extension',
    () async {
      final token = File(p.join(tempDirectory.path, 'secret.token'));
      await token.writeAsString('token: demo\n');
      expect(ProjectFileService.isTextFile(token.path), isFalse);

      ProjectFileService.acceptTextFile(token.path);

      expect(ProjectFileService.isTextFile(token.path), isTrue);
      // 只放行被接受的那一个路径：同扩展名的其他文件仍按未知类型处理。
      expect(
        ProjectFileService.isTextFile(
          p.join(tempDirectory.path, 'other.token'),
        ),
        isFalse,
      );
      expect(
        ProjectFileService.supportedTextExtensions,
        isNot(contains('.token')),
      );
    },
  );
}
