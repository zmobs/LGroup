import 'package:dobuilder_app_kit/widgets/chat_avatar_picker.dart';
import 'package:dobuilder_app_kit/widgets/chat_avatar_presets.dart';
import 'package:dobuilder_app_kit/widgets/chat_name_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('像素头像 id 与资源一一对应，且资源都能读取', () async {
    expect(kChatAvatarAssets, isNotEmpty);
    for (final entry in kChatAvatarAssets.entries) {
      expect(entry.key, startsWith('px_'), reason: '像素头像要带 px_ 前缀');
      expect(chatAvatarLabel(entry.key), isNotEmpty);
      final data = await rootBundle.load(entry.value);
      expect(data.lengthInBytes, greaterThan(0), reason: entry.value);
    }
    expect(kChatAvatarAssets.length, kChatAvatarAssetLabels.length);
  });

  test('只保留像素头像，未知 id 一律回退首字', () {
    expect(chatAvatarAsset('px_hero'), isNotNull);
    expect(chatAvatarAsset('rocket'), isNull);
    expect(hasChatAvatar('px_hero'), isTrue);
    expect(hasChatAvatar('rocket'), isFalse);
    expect(hasChatAvatar('unknown'), isFalse);
  });

  testWidgets('NameAvatar 用像素资源渲染，未知 id 回退名字首字', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Row(
          children: <Widget>[
            NameAvatar(name: '小猫', avatar: 'px_explorer'),
            NameAvatar(name: '阿明', avatar: 'unknown'),
          ],
        ),
      ),
    );

    expect(find.byType(Image), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      'assets/avatars/pixel/explorer.png',
    );
    expect(find.text('阿'), findsOneWidget);
  });

  testWidgets('头像选择器只列出像素头像并回调 id', (tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatAvatarPicker(
            name: '我',
            current: '',
            onSelected: (value) => picked = value,
          ),
        ),
      ),
    );

    expect(find.text('像素头像'), findsOneWidget);
    expect(find.text('图标头像'), findsNothing);
    expect(find.byTooltip('探险家'), findsOneWidget);
    await tester.tap(find.byTooltip('探险家'));
    expect(picked, 'px_explorer');
  });
}
