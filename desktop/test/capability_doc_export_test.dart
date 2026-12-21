import 'dart:convert';

import 'package:dobuilder_app_kit/services/agent/capability_doc_export.dart';
import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:flutter_test/flutter_test.dart';

CapabilitySpec _infoSpec() => CapabilitySpec(
  id: 'os.info',
  namespace: CapabilityNamespace.os,
  trust: CapabilityTrust.system,
  title: '主机信息',
  summary: '读取主机名与平台。只读。',
  description: '读取主机名与平台。',
  parameters: const <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{},
  },
  examples: const <CapabilityExample>[
    CapabilityExample(title: '读取', cli: 'dobuilder-agent cap invoke os.info'),
  ],
  errors: const <String>[CapabilityErrorCodes.failed],
  platforms: const <String>{'windows', 'macos', 'linux'},
  exposures: const <CapabilityExposure>{
    CapabilityExposure.cli,
    CapabilityExposure.script,
    CapabilityExposure.remote,
  },
  scriptPath: const <String>['os', 'info'],
);

CapabilitySpec _screenSpec() => CapabilitySpec(
  id: 'native.screen.capture',
  namespace: CapabilityNamespace.native,
  trust: CapabilityTrust.system,
  title: '截屏',
  summary: '抓取整个桌面；需要屏幕录制权限与桌面会话。',
  description: '抓取整个桌面。',
  parameters: const <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{},
  },
  examples: const <CapabilityExample>[
    CapabilityExample(
      title: '截屏',
      cli: 'dobuilder-agent cap invoke native.screen.capture --confirmed',
    ),
  ],
  errors: const <String>[
    CapabilityErrorCodes.permissionMissing,
    CapabilityErrorCodes.noDesktopSession,
    CapabilityErrorCodes.failed,
  ],
  platforms: const <String>{'macos'},
  permissions: const <String>{'screen-recording'},
  requiresDesktopSession: true,
  exposures: const <CapabilityExposure>{
    CapabilityExposure.cli,
    CapabilityExposure.ui,
  },
  approval: ApprovalPolicy.local,
);

List<Map<String, dynamic>> _catalog() => <Map<String, dynamic>>[
  <String, dynamic>{
    'spec': _infoSpec().toJson(),
    'availability': <String, dynamic>{'available': true, 'reason': 'ok'},
  },
  <String, dynamic>{
    'spec': _screenSpec().toJson(),
    'availability': <String, dynamic>{
      'available': false,
      'reason': 'permission_missing',
      'hint': '去系统设置授予屏幕录制',
    },
  },
];

void main() {
  test('目录 Markdown 复用描述符渲染：含分组、不可用原因与原生说明', () {
    final markdown = renderCapabilityDocs(
      catalog: _catalog(),
      format: CapabilityDocFormat.markdown,
      platform: 'macos',
    );
    expect(markdown, contains('### os.info'));
    expect(markdown, contains('### native.screen.capture'));
    expect(markdown, contains('脚本入口：`app.os.info`'));
    expect(markdown, contains('## 不可用能力'));
    expect(markdown, contains('permission_missing'));
    expect(markdown, contains('去系统设置授予屏幕录制'));
    expect(markdown, contains('## 原生能力与权限'));
  });

  test('LLM / MCP / JSON 三种格式都能解析，工具名唯一', () {
    final catalog = _catalog();
    final llm = jsonDecode(
      renderCapabilityDocs(
        catalog: catalog,
        format: CapabilityDocFormat.llm,
        platform: 'macos',
      ),
    ) as Map<String, dynamic>;
    final tools = (llm['tools'] as List<dynamic>).cast<Map<String, dynamic>>();
    expect(tools.map((tool) => tool['name']), <String>['os_info']);
    expect(
      (llm['unavailable'] as List<dynamic>).map(
        (item) => (item as Map<String, dynamic>)['id'],
      ),
      contains('native.screen.capture'),
    );

    final mcp = jsonDecode(
      renderCapabilityDocs(
        catalog: catalog,
        format: CapabilityDocFormat.mcp,
        platform: 'macos',
      ),
    ) as Map<String, dynamic>;
    expect((mcp['tools'] as List<dynamic>), hasLength(1));

    final raw = jsonDecode(
      renderCapabilityDocs(
        catalog: catalog,
        format: CapabilityDocFormat.json,
        platform: 'macos',
      ),
    ) as Map<String, dynamic>;
    expect((raw['capabilities'] as List<dynamic>), hasLength(2));
  });

  test('保存文件名与扩展名与 cap docs 默认值一致', () {
    expect(
      capabilityDocFileName(CapabilityDocFormat.markdown),
      'capabilities.md',
    );
    expect(
      capabilityDocFileName(CapabilityDocFormat.llm),
      'capabilities.tools.json',
    );
    expect(
      capabilityDocFileName(CapabilityDocFormat.mcp),
      'capabilities.mcp.json',
    );
    expect(
      capabilityDocFileName(CapabilityDocFormat.json),
      'capabilities.json',
    );
    expect(
      capabilityDocFileName(CapabilityDocFormat.prompt),
      'capabilities.prompt.md',
    );
    expect(capabilityDocExtension(CapabilityDocFormat.markdown), 'md');
    expect(capabilityDocExtension(CapabilityDocFormat.prompt), 'md');
    expect(capabilityDocExtension(CapabilityDocFormat.llm), 'json');
  });

  test('空目录也能渲染，不抛异常', () {
    final markdown = renderCapabilityDocs(
      catalog: const <Map<String, dynamic>>[],
      format: CapabilityDocFormat.markdown,
      platform: 'windows',
    );
    expect(markdown, contains('# DoBuilder 能力文档'));
    expect(markdown, contains('当前终端没有有状态能力'));
  });

  test('未知字段 / 重复 id 的目录条目被跳过而不是崩', () {
    final catalog = <Map<String, dynamic>>[
      <String, dynamic>{
        'availability': <String, dynamic>{'available': true},
      },
      ..._catalog(),
      <String, dynamic>{
        'spec': _infoSpec().toJson(),
        'availability': <String, dynamic>{'available': true},
      },
    ];
    final markdown = renderCapabilityDocs(
      catalog: catalog,
      format: CapabilityDocFormat.markdown,
      platform: 'macos',
    );
    final occurrences = RegExp(
      r'^### os\.info',
      multiLine: true,
    ).allMatches(markdown).length;
    expect(occurrences, 1);
  });
}
