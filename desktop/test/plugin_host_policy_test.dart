import 'dart:io';

import 'package:lgroup_platform_core/platform_core.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_ui_action_registry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_market_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/temp_dir.dart';

/// 稳定的非宿主结果：用显式参数避开测试机真实平台的影响。
final PluginHostEligibility _unsupportedPrimaryMobile =
    PluginHostEligibility.evaluate(
      role: TerminalRole.primary,
      platformId: 'harmonyos',
    );
final PluginHostEligibility _unsupportedSatellite =
    PluginHostEligibility.evaluate(
      role: TerminalRole.satellite,
      platformId: 'windows',
    );

void main() {
  group('canHostPlugins 纯函数', () {
    test('桌面主终端 windows/macos/linux 允许', () {
      for (final id in <String>['windows', 'macos', 'linux']) {
        expect(
          canHostPlugins(role: TerminalRole.primary, platformId: id),
          isTrue,
          reason: id,
        );
      }
    });

    test('移动主终端（鸿蒙 / Android / iOS）拒绝', () {
      for (final id in <String>['harmonyos', 'harmony', 'android', 'ios']) {
        expect(
          canHostPlugins(role: TerminalRole.primary, platformId: id),
          isFalse,
          reason: id,
        );
      }
    });

    test('分身即使运行在桌面平台也拒绝', () {
      for (final id in <String>['windows', 'macos', 'linux']) {
        expect(
          canHostPlugins(role: TerminalRole.satellite, platformId: id),
          isFalse,
          reason: id,
        );
      }
    });

    test('未知平台与空平台拒绝', () {
      expect(
        canHostPlugins(role: TerminalRole.primary, platformId: 'plan9'),
        isFalse,
      );
      expect(
        canHostPlugins(role: TerminalRole.primary, platformId: ''),
        isFalse,
      );
      // 不传平台时按当前进程平台判定：在桌面主机上允许，未知环境拒绝。
      expect(
        canHostPlugins(role: TerminalRole.primary),
        canHostPlugins(
          role: TerminalRole.primary,
          platformId: currentTerminalPlatform()?.id,
        ),
      );
    });

    test('平台 id 大小写与空白不影响判定', () {
      expect(
        canHostPlugins(role: TerminalRole.primary, platformId: '  WINDOWS  '),
        isTrue,
      );
    });
  });

  group('PluginHostEligibility 拒绝原因', () {
    test('分身 → not_primary', () {
      expect(_unsupportedSatellite.allowed, isFalse);
      expect(_unsupportedSatellite.reason, PluginHostDenialReason.notPrimary);
      expect(_unsupportedSatellite.message, kPluginHostUnavailableMessage);
      expect(_unsupportedSatellite.describe, contains('not_primary'));
    });

    test('移动主终端 → not_desktop_platform', () {
      expect(_unsupportedPrimaryMobile.allowed, isFalse);
      expect(
        _unsupportedPrimaryMobile.reason,
        PluginHostDenialReason.notDesktopPlatform,
      );
      expect(_unsupportedPrimaryMobile.message, kPluginHostUnavailableMessage);
    });

    test('空平台 → unknown_platform，统一文案不变', () {
      final eligibility = PluginHostEligibility.evaluate(
        role: TerminalRole.primary,
        platformId: '',
      );
      expect(eligibility.reason, PluginHostDenialReason.unknownPlatform);
      expect(eligibility.message, kPluginHostUnavailableMessage);
      expect(eligibility.describe, contains('(empty)'));
    });

    test('桌面主终端允许时 message 为空', () {
      final eligibility = PluginHostEligibility.evaluate(
        role: TerminalRole.primary,
        platformId: 'windows',
      );
      expect(eligibility.allowed, isTrue);
      expect(eligibility.message, isEmpty);
      expect(eligibility.describe, startsWith('allowed'));
    });

    test('unsupported 常量供 UI / 服务共用统一文案', () {
      expect(
        PluginHostEligibility.unsupported.message,
        kPluginHostUnavailableMessage,
      );
    });
  });

  group('服务层拒绝非宿主写入', () {
    late Directory data;

    setUp(() {
      data = Directory.systemTemp.createTempSync('dobuilder_host_gate_');
      PluginHostActionRegistry.defaultRegistry =
          PluginUiActionRegistry.instance;
    });
    tearDown(() => deleteTempDirectory(data));

    test(
      'PluginInstallService 拒绝 install/switch/rollback/enable/uninstall',
      () async {
        final service = PluginInstallService(
          data,
          eligibility: _unsupportedSatellite,
        );
        expect(service.hostEligibility.allowed, isFalse);

        Future<void> expectDenied(Future<void> Function() call) async {
          await expectLater(
            call,
            throwsA(
              isA<PluginInstallException>().having(
                (error) => error.message,
                'message',
                kPluginHostUnavailableMessage,
              ),
            ),
          );
        }

        await expectDenied(() => service.installFromDirectory('/nonexistent'));
        await expectDenied(() => service.switchVersion('some.id', '1.0.0'));
        await expectDenied(() => service.rollback('some.id'));
        await expectDenied(() => service.setEnabled('some.id', false));
        await expectDenied(() => service.uninstall('some.id'));
        expect(
          File(
            '${data.path}${Platform.pathSeparator}plugins'
            '${Platform.pathSeparator}installed.json',
          ).existsSync(),
          isFalse,
          reason: '非宿主不得写出 installed.json',
        );
      },
    );

    test('PluginCatalogService 非宿主不读安装态且写入被拒', () async {
      final catalog = PluginCatalogService.instance;
      await catalog.load(
        dataDirectory: data,
        eligibility: _unsupportedPrimaryMobile,
      );
      expect(catalog.eligibility.allowed, isFalse);
      expect(catalog.entries, isEmpty);
      expect(catalog.installed, isEmpty);
      expect(catalog.failures, isEmpty);

      await expectLater(
        catalog.installFromDirectory('/nonexistent'),
        throwsA(
          isA<PluginInstallException>().having(
            (error) => error.message,
            'message',
            kPluginHostUnavailableMessage,
          ),
        ),
      );
      await expectLater(
        catalog.uninstall('some.id'),
        throwsA(isA<PluginInstallException>()),
      );
      await expectLater(
        catalog.setEnabled('some.id', false),
        throwsA(isA<PluginInstallException>()),
      );
    });

    test('PluginMarketService 拒绝 resolve 与 installResolved', () async {
      final market = PluginMarketService(
        dataDirectory: data,
        eligibility: _unsupportedSatellite,
      );
      addTearDown(market.close);
      expect(market.hostEligibility.allowed, isFalse);
      await expectLater(
        market.resolve('com.example.demo'),
        throwsA(
          isA<PluginMarketException>().having(
            (error) => error.message,
            'message',
            kPluginHostUnavailableMessage,
          ),
        ),
      );

      // 先用允许的宿主拿一份真实 resolved 对象，验证 installResolved 的门禁
      // 先于任何下载 / 写盘执行。
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/resolve')) {
          return http.Response(
            '{"pluginId":"com.example.demo","version":"1.0.0",'
            '"hostApiVersion":1,"uiSchemaVersion":1,'
            '"manifest":{"id":"com.example.demo","name":"演示插件",'
            '"version":"1.0.0","description":"市场测试插件",'
            '"hostApiVersion":1,"uiSchemaVersion":1,'
            '"compatibility":{"roles":[],"platforms":[]}},'
            '"ui":{"schemaVersion":1,"root":{"type":"column",'
            '"children":[{"type":"text","text":"来自市场"}]}},'
            '"artifact":{"platform":"windows","arch":"x64",'
            '"fileName":"demo.zip","sha256":"0000000000000000000000000000000000000000000000000000000000000000","size":1,'
            '"url":"https://market.test/api/market/download?plugin=demo"}}',
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });
      final allowed = PluginMarketService(
        dataDirectory: data,
        client: client,
        baseUrl: 'https://market.test',
      );
      addTearDown(allowed.close);
      final resolved = await allowed.resolve('com.example.demo');
      await expectLater(
        market.installResolved(resolved),
        throwsA(
          isA<PluginMarketException>().having(
            (error) => error.message,
            'message',
            kPluginHostUnavailableMessage,
          ),
        ),
      );
      expect(
        File(
          '${data.path}${Platform.pathSeparator}plugins'
          '${Platform.pathSeparator}installed.json',
        ).existsSync(),
        isFalse,
      );
    });
  });
}
