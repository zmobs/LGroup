import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _propsOf(Map<String, Object?> schema, String type) {
  final defs = schema[r'$defs']! as Map<String, Object?>;
  final node = defs['node']! as Map<String, Object?>;
  for (final variant in node['oneOf']! as List<Object?>) {
    final properties =
        (variant! as Map<String, Object?>)['properties']!
            as Map<String, Object?>;
    final typeProp = properties['type']! as Map<String, Object?>;
    if (typeProp['const'] == type) {
      return properties;
    }
  }
  fail('UI schema 缺少组件 $type');
}

void main() {
  final schema = buildUiSchema();

  test('keyGrid 的 columns / rows 与运行时校验一致', () {
    final keyGrid = _propsOf(schema, 'keyGrid');
    final columns = keyGrid['columns']! as Map<String, Object?>;
    expect(columns['type'], 'integer');
    expect(columns['minimum'], 1);
    expect(columns['maximum'], 200);

    final rows = keyGrid['rows']! as Map<String, Object?>;
    expect(rows['type'], 'number');
    expect(rows['minimum'], 0);
    expect(rows['maximum'], 40);
  });

  test('dataGrid 的 rows / columns 使用各自正确形状', () {
    final dataGrid = _propsOf(schema, 'dataGrid');
    expect((dataGrid['rows']! as Map<String, Object?>)['type'], 'object');
    expect((dataGrid['columns']! as Map<String, Object?>)['type'], 'array');
    expect(
      (dataGrid['columnsBind']! as Map<String, Object?>)['type'],
      'object',
    );
  });

  test('list / dynamicForm 的绑定字段不是数组', () {
    final list = _propsOf(schema, 'list');
    expect((list['items']! as Map<String, Object?>)['type'], 'object');

    final dynamicForm = _propsOf(schema, 'dynamicForm');
    expect((dynamicForm['fields']! as Map<String, Object?>)['type'], 'object');
  });

  test('文本与按钮的 size / icon 使用各自 token 集', () {
    final text = _propsOf(schema, 'text');
    final textSize = text['size']! as Map<String, Object?>;
    expect(textSize['enum'], contains('large'));
    expect(textSize['enum'], isNot(contains('lg')));

    final button = _propsOf(schema, 'button');
    final buttonIcon = button['icon']! as Map<String, Object?>;
    expect(buttonIcon['enum'], contains('play'));
    expect(buttonIcon['enum'], isNot(contains('info')));

    final status = _propsOf(schema, 'status');
    final statusIcon = status['icon']! as Map<String, Object?>;
    expect(statusIcon['enum'], contains('info'));
  });

  test('image.height 是留白 token 或绑定，不是通用 dp 数字', () {
    final image = _propsOf(schema, 'image');
    final height = image['height']! as Map<String, Object?>;
    final options = height['anyOf']! as List<Object?>;
    final token = options.first! as Map<String, Object?>;
    expect(token['enum'], contains('lg'));
    final binding = options.last! as Map<String, Object?>;
    expect(binding['type'], 'object');
  });

  test('progress.value / numberField.step 使用数值而非字符串', () {
    final progress = _propsOf(schema, 'progress');
    final value = progress['value']! as Map<String, Object?>;
    final options = value['anyOf']! as List<Object?>;
    final number = options.first! as Map<String, Object?>;
    expect(number['type'], 'number');
    expect(number['maximum'], 1);

    final numberField = _propsOf(schema, 'numberField');
    expect((numberField['step']! as Map<String, Object?>)['type'], 'number');
  });

  test('text.fontSize / fontFamily 只接受绑定对象', () {
    final text = _propsOf(schema, 'text');
    expect((text['fontSize']! as Map<String, Object?>)['type'], 'object');
    expect((text['fontFamily']! as Map<String, Object?>)['type'], 'object');
  });
}
