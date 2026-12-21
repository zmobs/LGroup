import 'package:dobuilder_app_kit/services/apps/app_skill_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('skill.json 解析出动作、默认值与限制', () {
    final skill = AppSkill.tryParse(<String, dynamic>{
      'appId': 'opencode',
      'name': 'OpenCode',
      'version': '1.0.0',
      'defaultAction': 'opencode.run',
      'risk': 'write',
      'summary': '命令行编码助手',
      'guide': 'guide.md',
      'limits': <String>['只能只读'],
      'actions': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'opencode.run',
          'label': '执行任务',
          'description': '受控调用',
          'write': true,
          'parameters': <String, dynamic>{'type': 'object'},
        },
      ],
    });

    expect(skill, isNotNull);
    expect(skill!.appId, 'opencode');
    expect(skill.defaultAction, 'opencode.run');
    expect(skill.actions.single.write, isTrue);
    expect(skill.limits, <String>['只能只读']);
  });

  test('短卡常驻且不超过 200 字，含安装状态', () {
    final skill = AppSkill(
      appId: 'workbuddy',
      name: 'WorkBuddy',
      version: '1.0.0',
      defaultAction: 'workbuddy.run',
      actions: <AppSkillAction>[
        const AppSkillAction(
          id: 'workbuddy.run',
          label: '执行',
          description: '执行任务',
          parameters: <String, dynamic>{},
          write: true,
        ),
      ],
      summary: 'AI 工作台',
      risk: 'write',
      guide: 'guide.md',
    );
    final service = AppSkillService();
    final card = service.shortCard(skill, installed: false);
    expect(card.length <= 200, isTrue);
    expect(card, contains('未安装'));
    expect(card, contains('workbuddy.run'));
  });

  test('解析非法技能返回 null，不抛异常', () {
    expect(AppSkill.tryParse(<String, dynamic>{'name': 'no id'}), isNull);
    expect(AppSkill.tryParse('not a map'), isNull);
  });
}
