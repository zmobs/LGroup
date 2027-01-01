import 'package:lgroup_app_core/app_core.dart';
import 'package:test/test.dart';

void main() {
  final schema = <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'instruction': <String, dynamic>{
        'type': 'string',
        'minLength': 1,
        'maxLength': 8,
      },
      'mode': <String, dynamic>{
        'type': 'string',
        'enum': <String>['fast', 'safe'],
        'x-lgroup': <String, dynamic>{'risk': 'low'},
      },
      'count': <String, dynamic>{'type': 'integer', 'minimum': 1, 'maximum': 3},
      'tags': <String, dynamic>{
        'type': 'array',
        'items': <String, dynamic>{
          'enum': <String>['a', 'b'],
        },
      },
      'dryRun': <String, dynamic>{'type': 'boolean'},
    },
    'required': <String>['instruction'],
  };

  test('必填缺失返回错误', () {
    expect(
      validateInvokeArguments(schema, <String, dynamic>{'mode': 'fast'}),
      '缺少必填参数：instruction',
    );
  });

  test('非法 enum 返回错误', () {
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'mode': 'turbo',
      }),
      'mode 只能取：fast、safe',
    );
  });

  test('类型错误返回错误', () {
    expect(
      validateInvokeArguments(schema, <String, dynamic>{'instruction': 123}),
      'instruction 必须是字符串',
    );
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'count': '2',
      }),
      'count 必须是整数',
    );
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'dryRun': 'yes',
      }),
      'dryRun 必须是布尔值',
    );
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'tags': 'a',
      }),
      'tags 必须是数组',
    );
  });

  test('合法参数通过，未知 x-lgroup 扩展键被忽略', () {
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'mode': 'safe',
        'count': 2,
        'tags': <String>['a', 'b'],
        'dryRun': true,
      }),
      isNull,
    );
  });

  test('未知参数键被拒绝', () {
    expect(
      validateInvokeArguments(schema, <String, dynamic>{
        'instruction': 'ok',
        'unknown': 1,
      }),
      '不支持的参数：unknown',
    );
  });
}
