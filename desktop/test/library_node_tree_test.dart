import 'package:lgroup_app_kit/models/library_bucket.dart';
import 'package:lgroup_app_kit/models/library_group.dart';
import 'package:lgroup_app_kit/models/library_item.dart';
import 'package:lgroup_app_kit/models/library_node.dart';
import 'package:lgroup_app_kit/services/library/library_node_tree.dart';
import 'package:flutter_test/flutter_test.dart';

LibraryItem _item(String id, LibraryBucket bucket, {String? folderId}) {
  return LibraryItem(
    id: id,
    bucket: bucket,
    extension: 'txt',
    mediaKind: LibraryMediaKind.document,
    sha256: id,
    fileName: '$id.txt',
    relativePath: 'objects/$id.txt',
    sizeBytes: 1,
    importedAt: 0,
    folderId: folderId,
  );
}

LibraryGroup _group(
  String id,
  String name, {
  String? parentId,
  int sortOrder = 0,
  int createdAt = 0,
}) {
  return LibraryGroup(
    id: id,
    name: name,
    parentId: parentId,
    sortOrder: sortOrder,
    createdAt: createdAt,
    updatedAt: createdAt,
  );
}

void main() {
  final folders = <LibraryGroup>[
    _group('a', '项目', sortOrder: 0),
    _group('b', '2026', parentId: 'a', sortOrder: 0),
    _group('c', '孤儿', parentId: 'missing', sortOrder: 0),
    _group('d', '素材', sortOrder: 1),
  ];

  test('默认文件夹承接未分组与悬空 folder_id', () {
    final items = <LibraryItem>[
      _item('loose', LibraryBucket.document),
      _item('filed', LibraryBucket.document, folderId: 'a'),
      _item('child', LibraryBucket.document, folderId: 'b'),
      _item('dangling', LibraryBucket.document, folderId: 'gone'),
      _item('otherBucket', LibraryBucket.photo),
    ];

    expect(
      LibraryNodeTree.defaultFolderCount(
        folders,
        items,
        LibraryBucket.document,
      ),
      2,
    );
    final counts = LibraryNodeTree.folderCounts(
      folders,
      items,
      LibraryBucket.document,
    );
    expect(counts['a'], 2); // a 自己 + 子文件夹 b
    expect(counts['b'], 1);
    expect(counts['c'], 0);
    expect(counts['d'], 0);
  });

  test('文件夹树顶格摊平，孤儿按根级处理，路径不带默认文件夹前缀', () {
    final entries = LibraryNodeTree.orderedFolders(folders);
    final byId = {for (final entry in entries) entry.group.id: entry};

    expect(byId['a']!.depth, 0);
    expect(byId['a']!.path, '项目');
    expect(byId['b']!.depth, 1);
    expect(byId['b']!.path, '项目 / 2026');
    expect(byId['c']!.depth, 0);
    expect(byId['c']!.path, '孤儿');
    expect(byId['d']!.depth, 0);
  });

  test('父子成环也不会无限递归', () {
    final cyclic = <LibraryGroup>[
      _group('x', 'X', parentId: 'y'),
      _group('y', 'Y', parentId: 'x'),
    ];
    final entries = LibraryNodeTree.orderedFolders(cyclic);
    expect(entries.map((entry) => entry.group.id).toSet(), {'x', 'y'});
    expect(LibraryNodeTree.subtreeIds(cyclic, 'x'), contains('x'));
  });

  test('左栏节点：三个派生视图在顶部，实体文件夹在下方', () {
    final nodes = LibraryNodeTree.build(
      folders: folders,
      bucketAllCount: 9,
      diaryCount: 4,
      defaultFolderCount: 2,
      folderCounts: const {'a': 5, 'b': 3},
      typeLabel: '混合',
    );

    expect(nodes.first.kind, LibraryNodeKind.defaultFolder);
    expect(nodes.first.name, '默认文件夹');
    expect(nodes.first.count, 2);
    expect(nodes[1].kind, LibraryNodeKind.diaryView);
    expect(nodes[1].isReadOnly, isTrue);
    expect(nodes[1].subtitle, contains('混合'));
    // 「全部」排在视图组末尾，不抢默认焦点。
    expect(nodes[2].kind, LibraryNodeKind.bucketAll);
    expect(nodes[2].name, '全部');
    expect(nodes[2].subtitle, contains('混合'));
    // 前三个都是派生视图；第 4 个起才是实体文件夹。
    expect(nodes.take(3).every((node) => node.isView), isTrue);
    expect(nodes.where((node) => node.isRealFolder), hasLength(4));
    expect(
      nodes.map((node) => node.id),
      containsAll(<String>[
        libraryAllViewId,
        libraryDiaryViewId,
        libraryDefaultFolderId,
        'a',
        'b',
      ]),
    );
  });

  test('混合（bucket 为 null）计数跨全部类型', () {
    final items = <LibraryItem>[
      _item('p', LibraryBucket.photo, folderId: 'a'),
      _item('d1', LibraryBucket.document),
      _item('d2', LibraryBucket.document, folderId: 'a'),
      _item('v', LibraryBucket.video),
    ];

    expect(
      LibraryNodeTree.defaultFolderCount(folders, items, null),
      2,
    ); // d1 和 v 未归档
    final counts = LibraryNodeTree.folderCounts(folders, items, null);
    expect(counts['a'], 2); // p + d2，跨相册与文档库
  });
}
