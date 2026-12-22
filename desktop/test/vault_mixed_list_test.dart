import 'dart:typed_data';

import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/models/vault_basis.dart';
import 'package:lgroup_app_kit/models/vault_folder.dart';
import 'package:lgroup_app_kit/widgets/vault_mixed_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  PasswordEntry entry(String title, String username, DateTime updatedAt) {
    return PasswordEntry(
      title: title,
      username: username,
      password: 'secret',
      notes: '',
      createdAt: updatedAt,
      updatedAt: updatedAt,
    );
  }

  testWidgets('混合列表同时渲染两种依据并标出类型', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      VaultServiceRow(
        serviceName: 'GitHub',
        entries: [entry('GitHub', 'octocat', now)],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
          ),
        ),
      ),
    );

    expect(find.text('GitHub'), findsOneWidget);
    // 类型标签让用户在混合列表里分得清这一行是哪一种依据。
    expect(find.textContaining('密码凭据'), findsOneWidget);
  });

  testWidgets('分组默认收起，展开后列出组内账号', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      VaultServiceRow(
        serviceName: 'GitHub',
        entries: [
          entry('GitHub', 'octocat', now),
          entry('GitHub', 'hubot', now),
        ],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
          ),
        ),
      ),
    );

    // 默认收起：组内账号不占位置，只有分组标题和账号数量。
    expect(find.text('octocat'), findsNothing);
    expect(find.textContaining('2 个账号'), findsOneWidget);

    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    expect(find.text('octocat'), findsOneWidget);
    expect(find.text('hubot'), findsOneWidget);
  });

  testWidgets('组内账号左侧留出缩进', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      VaultServiceRow(
        serviceName: 'GitHub',
        entries: [entry('GitHub', 'octocat', now)],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();

    final groupTitleLeft = tester.getTopLeft(find.text('GitHub')).dx;
    final childIconLeft = tester
        .getTopLeft(find.byIcon(Icons.person_outline_rounded))
        .dx;
    // 账号行的图标对齐分组标题文字的起点：左边留出缩进，层级一眼可辨。
    expect(childIconLeft, closeTo(groupTitleLeft, 1));
  });

  testWidgets('空列表给出空态而不是空白', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: const [],
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
            emptyTitle: '还没有任何凭据',
          ),
        ),
      ),
    );

    expect(find.text('还没有任何凭据'), findsOneWidget);
  });

  testWidgets('分组标题行分区渲染，未分组不提供管理菜单', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      const VaultGroupHeaderRow(groupName: '工作', serviceCount: 1),
      VaultServiceRow(
        serviceName: 'GitHub',
        groupName: '工作',
        entries: [entry('GitHub', 'octocat', now)],
      ),
      const VaultGroupHeaderRow(
        groupName: '',
        serviceCount: 1,
        ungrouped: true,
      ),
      VaultServiceRow(
        serviceName: '本地服务',
        entries: [entry('本地服务', 'local', now)],
      ),
    ];
    var renamed = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
            onRenameGroup: (name) => renamed = name,
          ),
        ),
      ),
    );

    expect(find.text('工作'), findsOneWidget);
    expect(find.text('未分组'), findsOneWidget);
    // 只有命名分组带管理菜单，「未分组」只是分区标识。
    expect(find.byTooltip('分组管理'), findsOneWidget);

    await tester.tap(find.byTooltip('分组管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名分组'));
    await tester.pumpAndSettle();
    expect(renamed, '工作');
  });

  testWidgets('从分组服务卡片添加账号会带上分组名', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      VaultServiceRow(
        serviceName: 'GitHub',
        groupName: '工作',
        entries: [entry('GitHub', 'octocat', now)],
      ),
    ];
    var addedService = '';
    var addedGroup = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (serviceName, groupName) {
              addedService = serviceName;
              addedGroup = groupName;
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('添加账号'));
    await tester.pumpAndSettle();
    expect(addedService, 'GitHub');
    expect(addedGroup, '工作');
  });

  test('行按最近更新时间倒序排列', () {
    final older = DateTime(2026, 1, 1, 9, 30);
    final newer = DateTime(2026, 1, 2, 9, 30);
    final service = VaultServiceRow(
      serviceName: '旧服务',
      entries: [entry('旧服务', 'a', older)],
    );
    final folder = VaultFolderRow(folder: _folder('新文件夹', newer));

    final sorted = [service, folder]
      ..sort((a, b) => b.sortTime.compareTo(a.sortTime));

    expect(sorted.first.name, '新文件夹');
  });

  test('行模型暴露所属依据种类', () {
    final now = DateTime(2026, 1, 1);
    final service = VaultServiceRow(
      serviceName: 'GitHub',
      entries: [entry('GitHub', 'octocat', now)],
    );
    final folder = VaultFolderRow(folder: _folder('服务器', now));

    expect(service.kind, VaultBasisKind.password);
    expect(folder.kind, VaultBasisKind.folder);
    expect(service.name, 'GitHub');
    expect(folder.name, '服务器');
  });

  testWidgets('密码服务卡片一行两张，展开的卡片占满整行', (tester) async {
    final now = DateTime(2026, 1, 1, 9, 30);
    final rows = <VaultListRow>[
      VaultServiceRow(
        serviceName: 'GitHub',
        entries: [entry('GitHub', 'octocat', now)],
      ),
      VaultServiceRow(
        serviceName: 'Google',
        entries: [entry('Google', 'me@example.com', now)],
      ),
      VaultServiceRow(
        serviceName: 'Apple',
        entries: [entry('Apple', 'apple@example.com', now)],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: rows,
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
          ),
        ),
      ),
    );

    final github = find.byKey(const ValueKey('vault-service-card--GitHub'));
    final google = find.byKey(const ValueKey('vault-service-card--Google'));
    final apple = find.byKey(const ValueKey('vault-service-card--Apple'));
    final listWidth = tester.getSize(find.byType(VaultMixedList)).width;

    // GitHub 与 Google 并排一行，各占约半宽。
    final githubRect = tester.getRect(github);
    final googleRect = tester.getRect(google);
    expect(githubRect.top, closeTo(googleRect.top, 1));
    expect(googleRect.left, greaterThan(githubRect.right));
    expect(githubRect.width, closeTo((listWidth - 12) / 2, 2));
    // 第三张换行，左边缘与第一行对齐。
    expect(tester.getRect(apple).top, greaterThan(githubRect.bottom));
    expect(tester.getRect(apple).left, closeTo(githubRect.left, 1));

    // 展开 GitHub 后它独占整行，账号内容不被半宽挤压。
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(find.text('octocat'), findsOneWidget);
    expect(tester.getRect(github).width, closeTo(listWidth, 2));
  });

  testWidgets('空分组标题给出空分组提示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultMixedList(
            rows: const [VaultGroupHeaderRow(groupName: '工作', serviceCount: 0)],
            folderService: null,
            onOpenEntry: (_) {},
            onAddAccount: (_, _) {},
          ),
        ),
      ),
    );

    expect(find.text('工作'), findsOneWidget);
    expect(find.text('空分组'), findsOneWidget);
  });
}

VaultFolder _folder(String name, DateTime createdAt) {
  return VaultFolder(
    id: 'vf_test',
    salt: Uint8List.fromList(List<int>.filled(16, 0)),
    createdAt: createdAt,
    name: name,
    slug: name,
  );
}
