import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:test/test.dart';

void main() {
  const schema = <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'date': <String, Object?>{
        'type': 'string',
        'pattern': r'^\d{4}-\d{2}-\d{2}$',
      },
      'lines': <String, Object?>{
        'type': 'integer',
        'minimum': 1,
        'maximum': 500,
      },
      'mode': <String, Object?>{
        'type': 'string',
        'enum': <String>['a', 'b'],
      },
      'tags': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{'type': 'string'},
      },
      'force': <String, Object?>{'type': 'boolean'},
    },
    'required': <String>['date'],
    'additionalProperties': false,
  };

  test('合法参数通过', () {
    expect(
      validateCtlArgs(schema, <String, Object?>{
        'date': '2026-12-27',
        'lines': 20,
        'mode': 'a',
        'tags': <String>['x', 'y'],
        'force': true,
      }),
      isNull,
    );
  });

  test('缺少必填', () {
    expect(validateCtlArgs(schema, <String, Object?>{}), contains('date'));
  });

  test('不允许多余字段', () {
    expect(
      validateCtlArgs(schema, <String, Object?>{
        'date': '2026-12-27',
        'extra': 1,
      }),
      contains('extra'),
    );
  });

  test('类型与范围校验', () {
    expect(
      validateCtlArgs(schema, <String, Object?>{
        'date': '2026-12-27',
        'lines': 0,
      }),
      contains('最小值'),
    );
    expect(
      validateCtlArgs(schema, <String, Object?>{
        'date': '2026-12-27',
        'lines': 'x',
      }),
      contains('类型'),
    );
    expect(
      validateCtlArgs(schema, <String, Object?>{'date': 'bad'}),
      contains('格式'),
    );
    expect(
      validateCtlArgs(schema, <String, Object?>{
        'date': '2026-12-27',
        'mode': 'c',
      }),
      contains('范围'),
    );
  });
}
