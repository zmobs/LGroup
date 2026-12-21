import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/bot_write_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dataDirectory;
  late BotWritePolicy policy;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'dobuilder_write_policy_',
    );
    policy = BotWritePolicy();
    await policy.init(dataDirectory);
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('默认每次确认，任何写操作都不免确认', () {
    expect(policy.mode, BotWriteApprovalMode.alwaysConfirm);
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
      ),
      isFalse,
    );
  });

  test('服务端 approval 不能跳过 alwaysConfirm 动作的本机确认', () {
    expect(
      policy.canSkipLocalConfirm(actionId: 'app.invoke', approval: 'approved'),
      isFalse,
    );
    expect(
      policy.canSkipLocalConfirm(actionId: 'app.open', approval: 'approved'),
      isFalse,
    );
    expect(
      policy.canSkipLocalConfirm(
        actionId: 'automation.run',
        approval: 'approved',
      ),
      isFalse,
    );
    expect(
      policy.canSkipLocalConfirm(
        actionId: 'project.push',
        approval: 'approved',
      ),
      isFalse,
    );
    expect(
      policy.canSkipLocalConfirm(actionId: 'reminder.create', approval: ''),
      isFalse,
    );
    expect(
      policy.canSkipLocalConfirm(
        actionId: 'reminder.create',
        approval: 'approved',
      ),
      isTrue,
    );
  });

  test('信任成员免确认模式：仅放行文静可免确认的动作', () async {
    await policy.setMode(BotWriteApprovalMode.alwaysAllow);
    await policy.setTrustedRequester('term_win', true);
    await policy.setApprovableAction('reminder.create', true);

    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
      ),
      isTrue,
    );
    // 高风险动作即使勾了也不能免确认。
    expect(policy.isApprovable('automation.run'), isFalse);
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'automation.run',
      ),
      isFalse,
    );
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_other',
        actionId: 'reminder.create',
      ),
      isFalse,
    );
  });

  test('所有成员哨兵值对所有请求者生效', () async {
    await policy.setMode(BotWriteApprovalMode.alwaysAllow);
    await policy.setTrustedRequester(BotWritePolicy.allRequestersId, true);
    await policy.setApprovableAction('reminder.create', true);

    expect(policy.trustAllRequesters, isTrue);
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_any',
        actionId: 'reminder.create',
      ),
      isTrue,
    );
  });

  test('确认一次后按有效期免确认，过期后恢复', () async {
    await policy.setMode(BotWriteApprovalMode.firstConfirmThenGrant);
    await policy.setTrustedRequester('term_win', true);
    await policy.setApprovableAction('reminder.create', true);
    await policy.setGrantMinutes(15);

    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
      ),
      isFalse,
    );
    await policy.recordApproval(
      requesterId: 'term_win',
      actionId: 'reminder.create',
    );
    final expiry = policy.grants['term_win|reminder.create'];
    expect(expiry, isNotNull);
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
        now: expiry!.subtract(const Duration(seconds: 1)),
      ),
      isTrue,
    );
    expect(
      policy.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
        now: expiry.add(const Duration(seconds: 1)),
      ),
      isFalse,
    );

    await policy.clearGrants();
    expect(policy.grants, isEmpty);
  });

  test('策略落盘，重新加载后保留', () async {
    await policy.setMode(BotWriteApprovalMode.alwaysAllow);
    await policy.setTrustedRequester('term_win', true);
    await policy.setApprovableAction('reminder.create', true);
    await policy.setGrantMinutes(60);

    final reloaded = BotWritePolicy();
    await reloaded.init(dataDirectory);

    expect(reloaded.mode, BotWriteApprovalMode.alwaysAllow);
    expect(reloaded.isTrusted('term_win'), isTrue);
    expect(reloaded.approvableActionIds, contains('reminder.create'));
    expect(reloaded.grantMinutes, 60);
  });

  test('复杂任务授权：按任务 + 动作隔离，过期与换任务都要重新确认', () async {
    expect(
      policy.hasComplexGrant(topicId: 'tp_1', actionId: 'app.invoke'),
      isFalse,
    );

    await policy.recordComplexGrant(topicId: 'tp_1', actionId: 'app.invoke');
    expect(
      policy.hasComplexGrant(topicId: 'tp_1', actionId: 'app.invoke'),
      isTrue,
    );
    // 换一个复杂任务、换一个动作都不在窗口内。
    expect(
      policy.hasComplexGrant(topicId: 'tp_2', actionId: 'app.invoke'),
      isFalse,
    );
    expect(
      policy.hasComplexGrant(topicId: 'tp_1', actionId: 'app.open'),
      isFalse,
    );
    // 10 分钟窗口，过期即失效。
    expect(
      policy.hasComplexGrant(
        topicId: 'tp_1',
        actionId: 'app.invoke',
        now: DateTime.now().add(
          const Duration(minutes: BotWritePolicy.complexGrantMinutes + 1),
        ),
      ),
      isFalse,
    );

    // 撤销全部临时授权时一并清掉。
    await policy.clearGrants();
    expect(
      policy.hasComplexGrant(topicId: 'tp_1', actionId: 'app.invoke'),
      isFalse,
    );
  });

  test('复杂任务授权落盘，重启后仍在窗口内', () async {
    await policy.recordComplexGrant(topicId: 'tp_1', actionId: 'app.invoke');

    final reloaded = BotWritePolicy();
    await reloaded.init(dataDirectory);
    expect(
      reloaded.hasComplexGrant(topicId: 'tp_1', actionId: 'app.invoke'),
      isTrue,
    );
  });

  test('恢复默认清掉信任与临时授权', () async {
    await policy.setMode(BotWriteApprovalMode.firstConfirmThenGrant);
    await policy.setTrustedRequester('term_win', true);
    await policy.setApprovableAction('reminder.create', true);
    await policy.recordApproval(
      requesterId: 'term_win',
      actionId: 'reminder.create',
    );

    await policy.resetToDefaults();

    expect(policy.mode, BotWriteApprovalMode.alwaysConfirm);
    expect(policy.trustedRequesterIds, isEmpty);
    expect(policy.grants, isEmpty);
    expect(policy.grantMinutes, BotWritePolicy.defaultGrantMinutes);
  });

  test('损坏的配置文件按每次确认处理，不影响启动', () async {
    final file = File(
      '${dataDirectory.path}${Platform.pathSeparator}chat'
      '${Platform.pathSeparator}bot_write_policy.json',
    );
    await file.parent.create(recursive: true);
    await file.writeAsString('{不是合法 JSON');

    final reloaded = BotWritePolicy();
    await reloaded.init(dataDirectory);

    expect(reloaded.mode, BotWriteApprovalMode.alwaysConfirm);
    expect(
      reloaded.shouldAutoApprove(
        requesterId: 'term_win',
        actionId: 'reminder.create',
      ),
      isFalse,
    );
  });
}
