import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/deskflow/deskflow_lan_service.dart';

void main() {
  group('屏幕名', () {
    test('只保留小写字母/数字/短横线，并带 lgroup- 前缀', () {
      expect(DeskflowLanService.screenNameFor('slot_mac'), 'lgroup-slot-mac');
      expect(DeskflowLanService.screenNameFor('A B/C'), 'lgroup-a-b-c');
      expect(DeskflowLanService.screenNameFor('---'), 'lgroup-unknown');
    });
  });

  group('网段判定', () {
    test('同 /24 才算同一局域网', () {
      expect(
        DeskflowLanService.sameSubnet24('192.168.1.10', '192.168.1.20'),
        isTrue,
      );
      expect(
        DeskflowLanService.sameSubnet24('192.168.2.10', '192.168.1.20'),
        isFalse,
      );
      expect(DeskflowLanService.sameSubnet24('host', '192.168.1.20'), isFalse);
    });

    test('只把 RFC1918 地址当私有网段', () {
      expect(DeskflowLanService.isPrivateIpv4('10.0.0.5'), isTrue);
      expect(DeskflowLanService.isPrivateIpv4('192.168.1.5'), isTrue);
      expect(DeskflowLanService.isPrivateIpv4('172.16.0.5'), isTrue);
      expect(DeskflowLanService.isPrivateIpv4('172.32.0.5'), isFalse);
      expect(DeskflowLanService.isPrivateIpv4('8.8.8.8'), isFalse);
    });
  });

  group('服务端配置', () {
    const peerA = DeskflowPeer(
      slotId: 'slot_a',
      label: 'Mac mini',
      ip: '192.168.1.20',
    );
    const peerB = DeskflowPeer(
      slotId: 'slot_b',
      label: '云服务器',
      ip: '192.168.1.21',
    );

    test('1.27 全局配置声明 computer，并指向独立的 links 文件', () {
      final config = DeskflowLanService.buildServerConfig(const <DeskflowPeer>[
        peerA,
        peerB,
      ], linksFilePath: r'C:\data\deskflow\server-links.conf');
      expect(config, contains('[core]'));
      expect(config, contains('computerName=lgroup-main'));
      expect(config, contains('[server]'));
      expect(config, contains('externalConfig=true'));
      // headless 无法预置指纹：默认关 TLS，否则 client 直接连不上。
      expect(config, contains('[security]'));
      expect(config, contains('tlsEnabled=false'));
      expect(
        config,
        contains('externalConfigFile=C:/data/deskflow/server-links.conf'),
      );
      expect(config, contains('[computer_lgroup-main]'));
      expect(config, contains('[computer_lgroup-slot-a]'));
      expect(config, contains('[computer_lgroup-slot-b]'));
      expect(config, contains('name=lgroup-slot-a'));
    });

    test('links 文件写入双向方位与回本机热键，不含 screens 段', () {
      final config = DeskflowLanService.buildServerLinksConfig(
        const <DeskflowPeer>[peerA, peerB],
      );
      expect(config, contains('section: links'));
      expect(config, isNot(contains('section: screens')));
      expect(config, contains('        right = lgroup-slot-a'));
      expect(config, contains('        up = lgroup-slot-b'));
      expect(config, contains('        left = lgroup-main'));
      expect(config, contains('        down = lgroup-main'));
      expect(
        config,
        contains('keystroke(control+alt+Left) = switchToScreen(lgroup-main)'),
      );
      expect(
        config,
        contains('keystroke(control+alt+Right) = switchInDirection(right)'),
      );
      expect(
        config,
        contains('keystroke(control+alt+Up) = switchInDirection(up)'),
      );
      expect(
        config,
        contains('keystroke(control+alt+Down) = switchInDirection(down)'),
      );
    });

    test('最多 4 台，空列表直接报错', () {
      expect(
        () => DeskflowLanService.buildServerConfig(
          const <DeskflowPeer>[],
          linksFilePath: 'links.conf',
        ),
        throwsArgumentError,
      );
      const peers = <DeskflowPeer>[
        DeskflowPeer(slotId: 'a', label: 'a', ip: '10.0.0.1'),
        DeskflowPeer(slotId: 'b', label: 'b', ip: '10.0.0.2'),
        DeskflowPeer(slotId: 'c', label: 'c', ip: '10.0.0.3'),
        DeskflowPeer(slotId: 'd', label: 'd', ip: '10.0.0.4'),
        DeskflowPeer(slotId: 'e', label: 'e', ip: '10.0.0.5'),
      ];
      expect(
        () => DeskflowLanService.buildServerConfig(
          peers,
          linksFilePath: 'links.conf',
        ),
        throwsArgumentError,
      );
    });
  });

  group('分身配置', () {
    test('固定屏幕名并把主控地址写进 [client]', () {
      final config = DeskflowLanService.buildClientConfig(
        slotId: 'slot_a',
        remoteHost: '192.168.1.10',
      );
      expect(config, contains('computerName=lgroup-slot-a'));
      expect(config, contains('[client]'));
      expect(config, contains('remoteHost=192.168.1.10'));
      expect(config, contains('[security]'));
      expect(config, contains('tlsEnabled=false'));
    });
  });
}
