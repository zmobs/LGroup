import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  test('按候选清单扫描 PATH，命中即上报且不输出路径', () async {
    final report = await discoverTools(
      candidates: const <ToolCandidate>[
        ToolCandidate(
          id: 'rsync',
          executableNames: <String>['rsync'],
          appId: 'rsync',
        ),
        ToolCandidate(id: 'tar', executableNames: <String>['tar']),
        ToolCandidate(id: 'missing', executableNames: <String>['missing']),
      ],
      lookup: (name) => name == 'rsync'
          ? '/usr/bin/rsync'
          : (name == 'tar' ? '/usr/bin/tar' : null),
      readVersion: (executable, args) async => executable.endsWith('rsync')
          ? 'rsync  version 3.2.7  protocol version 31\nCapabilities:'
          : 'tar (GNU tar) 1.35\nCopyright',
      managedAppIds: const <String>{'rsync'},
      now: DateTime.fromMillisecondsSinceEpoch(1798776329000),
    );

    expect(report.scannedAt, 1798776329000);
    expect(report.tools.map((tool) => tool.name).toList(), <String>[
      'rsync',
      'tar',
    ]);
    final rsync = report.tools.first;
    expect(rsync.version, 'rsync version 3.2.7 protocol version 31');
    expect(rsync.appId, 'rsync');
    expect(report.tools.last.appId, isEmpty);
    expect(report.toJson().toString(), isNot(contains('/usr/bin')));
  });

  test('版本探测失败/超时不抛错，版本留空', () async {
    final report = await discoverTools(
      candidates: const <ToolCandidate>[
        ToolCandidate(id: 'rsync', executableNames: <String>['rsync']),
      ],
      lookup: (_) => '/usr/bin/rsync',
      readVersion: (_, __) async => throw StateError('timeout'),
    );
    expect(report.tools.single.version, isEmpty);
  });

  test('未命中受管应用时 appId 留空', () async {
    final report = await discoverTools(
      candidates: const <ToolCandidate>[
        ToolCandidate(
          id: 'rsync',
          executableNames: <String>['rsync'],
          appId: 'rsync',
        ),
      ],
      lookup: (_) => '/usr/bin/rsync',
      readVersion: (_, __) async => 'rsync 3.2.7',
      managedAppIds: const <String>{'git'},
    );
    expect(report.tools.single.appId, isEmpty);
  });

  test('版本清洗取首个非空行、去控制字符并截断', () {
    expect(
      sanitizeToolVersion('\n\n  7-Zip 24.09  (x64)\r\nCopyright'),
      '7-Zip 24.09 (x64)',
    );
    expect(sanitizeToolVersion('  a\u0000b  '), 'a b');
    expect(sanitizeToolVersion('x' * 100).length, 48);
    expect(sanitizeToolVersion('   \n  '), isEmpty);
  });

  test('报告 JSON 往返并丢弃非法项/字段', () {
    final report = ToolDiscoveryReport(
      scannedAt: 42,
      tools: const <DiscoveredTool>[
        DiscoveredTool(name: 'rsync', version: '3.2.7', appId: 'rsync'),
      ],
    );
    final parsed = ToolDiscoveryReport.tryParse(<String, dynamic>{
      ...report.toJson(),
      'tools': <dynamic>[
        <String, dynamic>{
          'name': 'rsync',
          'version': '3.2.7',
          'appId': 'rsync',
          'path': '/usr/bin/rsync',
        },
        <String, dynamic>{'name': 'rsync', 'version': 'dup'},
        <String, dynamic>{'name': 'Bad Name', 'version': '1.0'},
        <String, dynamic>{'name': 'jq', 'version': '1.7'},
      ],
    });
    expect(parsed, isNotNull);
    expect(parsed!.scannedAt, 42);
    expect(parsed.tools.map((tool) => tool.name).toList(), <String>[
      'jq',
      'rsync',
    ]);
    expect(parsed.tools.last.appId, 'rsync');
    expect(parsed.toJson().toString(), isNot(contains('path')));
    expect(
      ToolDiscoveryReport.tryParse(<String, dynamic>{'scannedAt': 1}),
      isNull,
    );
  });

  test('候选清单包含 rsync 并指向受管应用', () {
    final rsync = kToolDiscoveryCandidates.where((item) => item.id == 'rsync');
    expect(rsync.length, 1);
    expect(rsync.single.appId, 'rsync');
    expect(
      kToolDiscoveryCandidates.length,
      lessThanOrEqualTo(kMaxDiscoveredTools),
    );
  });
}
