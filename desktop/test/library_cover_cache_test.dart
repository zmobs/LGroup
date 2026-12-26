import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show MemoryImage;
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/library/library_cover_cache.dart';

void main() {
  test('封面缓存按资料库目录与条目隔离，并按短地址解析', () {
    final cache = LibraryCoverCache.instance;
    cache.clear();
    final dataDir = Directory.systemTemp.createTempSync('library_cover_');
    addTearDown(() {
      cache.clear();
      if (dataDir.existsSync()) {
        dataDir.deleteSync(recursive: true);
      }
    });

    final bytes = Uint8List.fromList(List<int>.generate(64, (i) => i));
    expect(cache.put(dataDir, 'item-a', bytes), isTrue);
    final uri = cache.uriFor('item-a');
    expect(uri, 'library-cover://item/item-a');
    final provider = cache.providerFor(dataDir, uri);
    expect(provider, isA<MemoryImage>());
    expect((provider! as MemoryImage).bytes, bytes);

    expect(cache.providerFor(dataDir, 'library-cover://item/missing'), isNull);
    expect(cache.providerFor(dataDir, 'packages/icon.png'), isNull);

    final otherDir = Directory.systemTemp.createTempSync('library_cover_2_');
    addTearDown(() {
      if (otherDir.existsSync()) {
        otherDir.deleteSync(recursive: true);
      }
    });
    expect(cache.providerFor(otherDir, uri), isNull);

    expect(
      cache.put(
        dataDir,
        'too-large',
        Uint8List(LibraryCoverCache.maxBytes + 1),
      ),
      isFalse,
    );
  });
}
