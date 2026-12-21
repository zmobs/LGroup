import 'dart:io';

import 'package:dobuilder_app_kit/core/artifact_resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('do_builder_artifact_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  Future<File> writeArtifact(
    List<String> segments, {
    required DateTime modified,
    String content = 'x',
  }) async {
    final file = File(p.joinAll([root.path, ...segments]));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    await file.setLastModified(modified);
    return file;
  }

  test('picks the newest file across timestamped output folders', () async {
    final now = DateTime.now();
    await writeArtifact([
      'pack-a',
      'geo_client_admin.exe',
    ], modified: now.subtract(const Duration(days: 1)));
    final newest = await writeArtifact([
      'pack-b',
      'geo_client_admin.exe',
    ], modified: now);

    final resolved = await ArtifactResolver.findLatest(
      p.join(root.path, '*', 'geo_client_admin.exe'),
    );

    expect(resolved, newest.path);
  }, skip: !Platform.isWindows);

  test('only matches the file name, not other artifacts', () async {
    final now = DateTime.now();
    await writeArtifact([
      'pack-a',
      'other.exe',
    ], modified: now.add(const Duration(minutes: 5)));
    final target = await writeArtifact([
      'pack-a',
      'geo_client_admin.exe',
    ], modified: now);

    final resolved = await ArtifactResolver.findLatest(
      p.join(root.path, '*', 'geo_client_admin.exe'),
    );

    expect(resolved, target.path);
  }, skip: !Platform.isWindows);

  test('accepts a plain path without wildcards', () async {
    final file = await writeArtifact([
      'pack-a',
      'geo_client_admin.exe',
    ], modified: DateTime.now());

    expect(
      await ArtifactResolver.findLatest(file.path),
      p.normalize(file.path),
    );
    expect(await ArtifactResolver.findLatest('${file.path}.missing'), isNull);
  });

  test('returns null when nothing matches', () async {
    await writeArtifact(['pack-a', 'readme.txt'], modified: DateTime.now());

    expect(
      await ArtifactResolver.findLatest(
        p.join(root.path, '*', 'geo_client_admin.exe'),
      ),
      isNull,
    );
    expect(await ArtifactResolver.findLatest('   '), isNull);
  });

  test('** walks nested folders', () async {
    final deep = await writeArtifact([
      'a',
      'b',
      'c',
      'geo_client_admin.exe',
    ], modified: DateTime.now());

    final resolved = await ArtifactResolver.findLatest(
      p.join(root.path, '**', 'geo_client_admin.exe'),
    );

    expect(resolved, deep.path);
  }, skip: !Platform.isWindows);

  test('lists all historical artifacts newest first', () async {
    final now = DateTime.now();
    final oldest = await writeArtifact([
      'pack-a',
      'geo_client_admin.exe',
    ], modified: now.subtract(const Duration(days: 2)));
    final middle = await writeArtifact([
      'pack-b',
      'geo_client_admin.exe',
    ], modified: now.subtract(const Duration(days: 1)));
    final newest = await writeArtifact([
      'pack-c',
      'geo_client_admin.exe',
    ], modified: now);
    await writeArtifact(['pack-d', 'other.exe'], modified: now);

    final artifacts = await ArtifactResolver.listArtifacts(
      p.join(root.path, '*', 'geo_client_admin.exe'),
    );

    expect(artifacts.map((item) => item.path).toList(), [
      newest.path,
      middle.path,
      oldest.path,
    ]);
    expect(artifacts.first.modified, await newest.lastModified());
  }, skip: !Platform.isWindows);

  test(
    'listArtifacts deduplicates ** matches and skips missing files',
    () async {
      final now = DateTime.now();
      final artifact = await writeArtifact([
        'a',
        'b',
        'geo_client_admin.exe',
      ], modified: now);

      final artifacts = await ArtifactResolver.listArtifacts(
        p.join(root.path, '**', 'geo_client_admin.exe'),
      );

      expect(artifacts.map((item) => item.path).toList(), [artifact.path]);
      expect(
        await ArtifactResolver.listArtifacts(
          p.join(root.path, '*', 'missing.exe'),
        ),
        isEmpty,
      );
    },
    skip: !Platform.isWindows,
  );
}
