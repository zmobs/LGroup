import 'package:dobuilder_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  group('InstallerRegistry 平台 × 格式', () {
    test('Windows 支持 exe / msi 并解析到对应 Handler', () {
      final exe = InstallerRegistry.resolve(
        AppPlatforms.win64,
        r'C:\apps\Tool.exe',
      );
      final msi = InstallerRegistry.resolve(
        AppPlatforms.win64,
        r'C:\apps\Tool.MSI',
      );
      expect(exe?.id, 'windows.exe');
      expect(msi?.id, 'windows.msi');
      expect(exe?.defaultArgs, isEmpty);
      expect(msi?.defaultArgs, <String>['/qn', '/norestart']);
    });

    test('macOS 支持 dmg / pkg 并解析到对应 Handler', () {
      expect(
        InstallerRegistry.resolve(AppPlatforms.mac64, '/tmp/Tool.dmg')?.id,
        'macos.dmg',
      );
      expect(
        InstallerRegistry.resolve(AppPlatforms.mac64, '/tmp/Tool.pkg')?.id,
        'macos.pkg',
      );
    });

    test('平台与格式不匹配或格式不支持时返回 null', () {
      expect(
        InstallerRegistry.resolve(AppPlatforms.mac64, '/tmp/Tool.exe'),
        isNull,
      );
      expect(
        InstallerRegistry.resolve(AppPlatforms.win64, r'C:\apps\Tool.zip'),
        isNull,
      );
      expect(InstallerRegistry.resolve(AppPlatforms.win64, ''), isNull);
    });

    test('extensionsFor 返回该平台全部格式，供文件选择器使用', () {
      expect(InstallerRegistry.extensionsFor(AppPlatforms.win64), <String>[
        'exe',
        'msi',
      ]);
      expect(InstallerRegistry.extensionsFor(AppPlatforms.mac64), <String>[
        'dmg',
        'pkg',
      ]);
    });

    test('byId 能找到已注册 Handler', () {
      expect(
        InstallerRegistry.byId('windows.msi')?.platformKey,
        AppPlatforms.win64,
      );
      expect(InstallerRegistry.byId('missing'), isNull);
    });
  });
}
