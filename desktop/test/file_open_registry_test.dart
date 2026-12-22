import 'package:dobuilder_app_kit/services/file_open_registry.dart';
import 'package:dobuilder_app_kit/services/music_library_service.dart';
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

  test('支持类型分组覆盖全部后缀且不重复', () {
    final groups = FileOpenRegistry.supportedExtensionGroups();
    expect(groups, isNotEmpty);

    final seen = <String>{};
    for (final group in groups) {
      expect(group.extensions, isNotEmpty, reason: '${group.label} 不应为空');
      for (final extension in group.extensions) {
        expect(seen.add(extension), isTrue, reason: '后缀 $extension 重复出现在多个分组');
      }
    }

    // 每组的 kind/action 必须与 resolve 对该组首个后缀的判定一致：
    // 展示列表与实际打开行为不能漂移。
    for (final group in groups) {
      final plan = resolve('probe.${group.extensions.first}');
      expect(plan.kind, group.kind, reason: '${group.label} 与 resolve 不一致');
      expect(plan.action, group.action, reason: '${group.label} 与 resolve 不一致');
    }
  });

  test('音频组覆盖音乐模块后缀与 ncm，heic/heif 归系统打开的图片组', () {
    final groups = FileOpenRegistry.supportedExtensionGroups();

    final audio = groups.singleWhere(
      (g) => g.action == FileOpenAction.playAudio,
    );
    expect(
      audio.extensions,
      containsAll(<String>[...MusicLibraryService.supportedExtensions, 'ncm']),
    );

    final systemImage = groups
        .where(
          (g) =>
              g.kind == FileOpenKind.image &&
              g.action == FileOpenAction.openSystem,
        )
        .toList();
    expect(systemImage, hasLength(1));
    expect(
      systemImage.single.extensions,
      containsAll(<String>['heic', 'heif']),
    );
  });
}
