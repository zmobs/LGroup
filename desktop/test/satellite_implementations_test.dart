import 'package:lgroup_app_kit/core/satellite_implementations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('官方实现只覆盖桌面三平台，且平台与架构按产物矩阵解析', () {
    final official = satelliteImplementationById('official');
    expect(official, isNotNull);
    expect(official!.platforms, <String>{'windows', 'macos', 'linux'});
    expect(official.supports('macos'), isTrue);
    expect(official.supports('macos', arch: 'arm64'), isTrue);
    expect(official.supports('windows', arch: 'arm64'), isFalse);
    expect(official.archesFor('windows'), <String>['x64']);
    expect(official.archesFor('linux'), <String>['x64', 'arm64']);
    // 移动与鸿蒙是主终端形态，分身实现不声明支持。
    expect(official.supports('android'), isFalse);
    expect(official.supports('harmonyos'), isFalse);
  });

  test('未知或空实现 id 按官方实现兜底展示，不静默改写实例', () {
    expect(satelliteImplementationById(''), isNotNull);
    expect(satelliteImplementationLabel(''), '官方分身');
    expect(satelliteImplementationLabel('official'), '官方分身');
    expect(satelliteImplementationLabel('third-party-x'), contains('未知实现'));
    expect(satelliteImplementationById('third-party-x'), isNull);
  });

  test('实例 extra：写实现与架构，清掉旧版预期产物键，保留其它登记信息', () {
    final extra = satelliteSlotExtra(
      <String, String>{
        'rustdesk.id': '123456',
        'artifact.sha': 'abcdef1234567890',
        'artifact.arch': 'arm64',
        'artifact.platform': 'macos',
      },
      implId: 'official',
      arch: 'x64',
    );
    expect(extra['impl'], 'official');
    expect(extra['arch'], 'x64');
    expect(extra['rustdesk.id'], '123456');
    expect(extra.containsKey('artifact.sha'), isFalse);
    expect(extra.containsKey('artifact.arch'), isFalse);
    expect(extra.containsKey('artifact.platform'), isFalse);

    // 架构为空表示「自动」：不落 arch 键，避免把自动误当成固定架构。
    final auto = satelliteSlotExtra(extra, implId: '');
    expect(auto['impl'], 'official');
    expect(auto.containsKey('arch'), isFalse);
  });
}
