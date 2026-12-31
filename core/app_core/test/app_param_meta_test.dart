import 'dart:convert';

import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

AppInvokeSpec _spec(String id) {
  for (final contract in kAppRuntimeContracts) {
    for (final spec in contract.invokes) {
      if (spec.id == id) {
        return spec;
      }
    }
  }
  throw StateError('missing spec $id');
}

void main() {
  group('AppParamSchema（Schema 驱动参数）', () {
    test('会话动作的 Schema 都能压进服务端 2000 字符预算', () {
      for (final id in <String>[
        'opencode.run',
        'qodercn.run',
        'workbuddy.run',
      ]) {
        final spec = _spec(id);
        final length = jsonEncode(spec.parameters).length;
        expect(
          length,
          lessThanOrEqualTo(2000),
          reason: '$id 的参数 Schema 长度 $length 超过服务端预算',
        );
      }
    });

    test('自动排除 instruction，按分组/顺序排列并识别控件', () {
      final opencode = _spec('opencode.run');
      final schema = AppParamSchema.fromParameters(opencode.parameters);
      expect(schema.fieldFor('instruction'), isNull);
      expect(schema.groups.map((group) => group.name).toList(), <String>[
        '模型',
        '权限',
        '高级',
      ]);
      expect(schema.fieldFor('model')!.widget, 'text');
      expect(schema.fieldFor('auto')!.widget, 'switch');
      expect(
        schema.advancedFields.map((field) => field.name).toList(),
        <String>['title'],
      );

      final qoder = AppParamSchema.fromParameters(
        _spec('qodercn.run').parameters,
      );
      expect(qoder.fieldFor('permissionMode')!.widget, 'select');
      expect(qoder.fieldFor('allowedTools')!.widget, 'multiSelect');
      expect(qoder.fieldFor('maxOutputTokens')!.widget, 'number');
    });

    test('默认值补齐、差异存取与 chips 展示', () {
      final qoder = AppParamSchema.fromParameters(
        _spec('qodercn.run').parameters,
      );
      expect(
        qoder.withDefaults(<String, dynamic>{})['permissionMode'],
        'dont_ask',
      );
      expect(qoder.withDefaults(<String, dynamic>{})['allowedTools'], <String>[
        'Read',
        'Grep',
        'WebSearch',
      ]);

      expect(qoder.diffFromDefaults(<String, dynamic>{}), isEmpty);
      final stored = qoder.diffFromDefaults(<String, dynamic>{
        'permissionMode': 'accept_edits',
        'allowedTools': <String>['Read'],
        'model': 'auto',
      });
      expect(stored, <String, dynamic>{
        'permissionMode': 'accept_edits',
        'allowedTools': <String>['Read'],
        'model': 'auto',
      });
      // 与默认值一致的显式选择不落库。
      expect(
        qoder.diffFromDefaults(<String, dynamic>{
          'permissionMode': 'dont_ask',
          'allowedTools': <String>['Read', 'Grep', 'WebSearch'],
        }),
        isEmpty,
      );

      final chips = qoder.nonDefaultValues(stored);
      expect(chips.map((item) => item.field.name).toSet(), <String>{
        'permissionMode',
        'allowedTools',
        'model',
      });
      final mode = chips.firstWhere(
        (item) => item.field.name == 'permissionMode',
      );
      expect(mode.text, '接受编辑');
    });

    test('风险清单：高风险开关与高危枚举值都需要确认', () {
      final opencode = AppParamSchema.fromParameters(
        _spec('opencode.run').parameters,
      );
      expect(
        opencode
            .riskNotices(<String, dynamic>{'auto': true})
            .map((notice) => notice.field.name),
        <String>['auto'],
      );
      expect(opencode.riskNotices(<String, dynamic>{'auto': false}), isEmpty);

      final qoder = AppParamSchema.fromParameters(
        _spec('qodercn.run').parameters,
      );
      expect(qoder.riskNotices(<String, dynamic>{}), isEmpty);
      expect(
        qoder
            .riskNotices(<String, dynamic>{
              'permissionMode': 'bypass_permissions',
            })
            .map((notice) => notice.field.name),
        <String>['permissionMode'],
      );
      expect(
        qoder.riskNotices(<String, dynamic>{'permissionMode': 'auto'}),
        isNotEmpty,
      );
      expect(
        qoder.riskNotices(<String, dynamic>{'permissionMode': 'dont_ask'}),
        isEmpty,
      );

      final workbuddy = AppParamSchema.fromParameters(
        _spec('workbuddy.run').parameters,
      );
      expect(
        workbuddy.riskNotices(<String, dynamic>{'skipPermissions': true}),
        isNotEmpty,
      );
    });

    test('客户端校验与执行端规则一致', () {
      final qoder = AppParamSchema.fromParameters(
        _spec('qodercn.run').parameters,
      );
      expect(qoder.validate(<String, dynamic>{}), isNull);
      expect(
        qoder.validate(<String, dynamic>{'permissionMode': 'bad'}),
        contains('只能取'),
      );
      expect(
        qoder.validate(<String, dynamic>{'reasoningEffort': 'high'}),
        '不支持的参数：reasoningEffort',
      );
      expect(
        qoder.validate(<String, dynamic>{'maxOutputTokens': 1}),
        contains('不能小于'),
      );
      expect(
        qoder.validate(<String, dynamic>{
          'allowedTools': <String>['Read', 'Bash'],
        }),
        contains('不支持的值'),
      );
      final opencode = AppParamSchema.fromParameters(
        _spec('opencode.run').parameters,
      );
      expect(
        opencode.validate(<String, dynamic>{'model': 'bad model'}),
        contains('格式不正确'),
      );
      expect(
        opencode.validate(<String, dynamic>{'auto': 'yes'}),
        contains('布尔值'),
      );
    });
  });

  group('flagArgvGroups 渲染', () {
    test('布尔为 true 追加声明片段，为 false 不追加', () {
      final workbuddy = _spec('workbuddy.run');
      expect(
        workbuddy.renderFlagArgv(<String, dynamic>{'skipPermissions': true}),
        <String>['-y'],
      );
      expect(workbuddy.renderFlagArgv(<String, dynamic>{}), isEmpty);
      final qoder = _spec('qodercn.run');
      expect(qoder.renderFlagArgv(<String, dynamic>{}), isEmpty);
    });
  });
}
