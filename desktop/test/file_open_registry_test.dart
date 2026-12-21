import 'package:dobuilder_app_kit/services/file_open_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  FileOpenPlan resolve(String path) => FileOpenRegistry.resolve(path);

  test('文本优先于资料库的文档分类', () {
    for (final path in <String>[
      'notes.md',
      'data.csv',
      'config.json',
      'scripts/run.ps1',
      'README',
      'Makefile',
      r'C:\work\notes.txt',
    ]) {
      final plan = resolve(path);
      expect(plan.kind, FileOpenKind.text, reason: path);
      expect(plan.action, FileOpenAction.editText, reason: path);
    }
  });

  test('Flutter 可渲染的图片走页内预览', () {
    for (final path in <String>['photo.png', 'a.jpeg', 'b.webp', 'c.gif']) {
      final plan = resolve(path);
      expect(plan.kind, FileOpenKind.image, reason: path);
      expect(plan.action, FileOpenAction.previewImage, reason: path);
    }
  });

  test('仅资料库认识的图片（heic）先交给系统程序', () {
    final plan = resolve('IMG_0001.HEIC');
    expect(plan.kind, FileOpenKind.image);
    expect(plan.action, FileOpenAction.openSystem);
  });

  test('音频（含 ncm）交给音乐模块', () {
    for (final path in <String>['song.mp3', 'song.flac', 'song.ncm']) {
      final plan = resolve(path);
      expect(plan.kind, FileOpenKind.audio, reason: path);
      expect(plan.action, FileOpenAction.playAudio, reason: path);
    }
  });

  test('视频、文档、压缩包、数据库与未知文件交系统程序', () {
    final expectations = <String, FileOpenKind>{
      'movie.mp4': FileOpenKind.video,
      'doc.pdf': FileOpenKind.document,
      'sheet.xlsx': FileOpenKind.document,
      'pack.zip': FileOpenKind.archive,
      'app.db': FileOpenKind.database,
      'app.sqlite3': FileOpenKind.database,
      'unknown.bin': FileOpenKind.binary,
      'no-extension': FileOpenKind.binary,
    };
    for (final entry in expectations.entries) {
      final plan = resolve(entry.key);
      expect(plan.kind, entry.value, reason: entry.key);
      expect(plan.action, FileOpenAction.openSystem, reason: entry.key);
    }
  });

  test('判定不区分大小写', () {
    expect(resolve('A.TXT').action, FileOpenAction.editText);
    expect(resolve('A.PNG').action, FileOpenAction.previewImage);
    expect(resolve('A.MP4').kind, FileOpenKind.video);
  });
}
