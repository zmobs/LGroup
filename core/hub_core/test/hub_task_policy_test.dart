import 'dart:convert';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  const writes = <String>{
    'reminder.create',
    'runtime.run',
    'runtime.shell',
    'app.install',
    'app.invoke',
  };

  HubTaskReview review({
    String verdict = 'approve',
    String risk = '',
    String grade = '',
    String reason = '',
  }) =>
      HubTaskReview(verdict: verdict, risk: risk, grade: grade, reason: reason);

  group('审批模式口径', () {
    test('normalize 只认 auto/trust，其余回落 confirm', () {
      expect(parseHubTaskApprovalMode('auto'), HubTaskApprovalMode.auto);
      expect(parseHubTaskApprovalMode('trust'), HubTaskApprovalMode.trust);
      expect(parseHubTaskApprovalMode('confirm'), HubTaskApprovalMode.confirm);
      expect(parseHubTaskApprovalMode('weird'), HubTaskApprovalMode.confirm);
      expect(parseHubTaskApprovalMode(null), HubTaskApprovalMode.confirm);
      expect(hubTaskApprovalModeName(HubTaskApprovalMode.trust), 'trust');
    });

    test('HubTaskReview.fromFrame 清洗非法值并截断原因', () {
      final parsed = HubTaskReview.fromFrame(<String, dynamic>{
        'verdict': 'bogus',
        'risk': 'high',
        'grade': 'L2',
        'reason': ' ${'x' * 400} ',
      });
      expect(parsed.verdict, '');
      expect(parsed.risk, 'high');
      expect(parsed.grade, 'L2');
      expect(parsed.reason, hasLength(300));
    });
  });

  group('解析/步骤路径 decideParse', () {
    test('confirm 模式一律转人工 user，trust 直接放行', () {
      final confirm = HubTaskPolicy.decideParse(
        mode: HubTaskApprovalMode.confirm,
        writeCapabilities: writes,
        actionId: 'diary.list',
        args: const <String, dynamic>{},
        script: '',
        review: review(),
      );
      expect(confirm.needsApproval, isTrue);
      expect(confirm.approval, 'user');
      expect(confirm.readOnly, isTrue);

      final trust = HubTaskPolicy.decideParse(
        mode: HubTaskApprovalMode.trust,
        writeCapabilities: writes,
        actionId: 'reminder.create',
        args: const <String, dynamic>{},
        script: '',
        review: review(verdict: 'reject'),
      );
      expect(trust.needsApproval, isFalse);
      expect(trust.approval, 'trusted');
    });

    test('auto：只读 approve 放行 llm；缺 verdict/confirm/reject 转人工', () {
      HubTaskApprovalDecision decide({
        String actionId = 'diary.list',
        Map<String, dynamic> args = const <String, dynamic>{},
        HubTaskReview r = const HubTaskReview(verdict: 'approve'),
        bool allowWriteAuto = false,
        bool allowMediumAuto = false,
      }) => HubTaskPolicy.decideParse(
        mode: HubTaskApprovalMode.auto,
        writeCapabilities: writes,
        actionId: actionId,
        args: args,
        script: '',
        review: r,
        allowWriteAuto: allowWriteAuto,
        allowMediumAuto: allowMediumAuto,
      );

      final readOk = decide();
      expect(readOk.needsApproval, isFalse);
      expect(readOk.approval, 'llm');

      for (final verdict in <String>['', 'confirm', 'reject']) {
        final d = decide(r: HubTaskReview(verdict: verdict));
        expect(d.needsApproval, isTrue, reason: 'verdict=$verdict');
        expect(d.approval, 'user');
      }
    });

    test('auto 写操作：必须 allowWriteAuto；runtime.run 等级、shell 高风险叠加', () {
      HubTaskApprovalDecision write({
        String actionId = 'reminder.create',
        Map<String, dynamic> args = const <String, dynamic>{},
        HubTaskReview r = const HubTaskReview(verdict: 'approve'),
        bool allowWriteAuto = true,
        bool allowMediumAuto = false,
      }) => HubTaskPolicy.decideParse(
        mode: HubTaskApprovalMode.auto,
        writeCapabilities: writes,
        actionId: actionId,
        args: args,
        script: '',
        review: r,
        allowWriteAuto: allowWriteAuto,
        allowMediumAuto: allowMediumAuto,
      );

      expect(write().needsApproval, isFalse);
      expect(
        write(allowWriteAuto: false).needsApproval,
        isTrue,
        reason: '写操作未允许自动批准',
      );

      // runtime.run：默认 read 视为只读；write 模式按等级。
      expect(
        write(
          actionId: 'runtime.run',
          allowWriteAuto: false,
          r: review(grade: 'L1'),
        ).needsApproval,
        isFalse,
      );
      expect(
        write(
          actionId: 'runtime.run',
          args: <String, dynamic>{'mode': 'write'},
          r: review(grade: 'L2'),
          allowMediumAuto: false,
        ).needsApproval,
        isTrue,
      );
      expect(
        write(
          actionId: 'runtime.run',
          args: <String, dynamic>{'mode': 'write'},
          r: review(grade: 'L2'),
          allowMediumAuto: true,
        ).needsApproval,
        isFalse,
      );
      expect(
        write(
          actionId: 'runtime.run',
          args: <String, dynamic>{'mode': 'write'},
          r: review(grade: 'L3'),
          allowMediumAuto: true,
        ).needsApproval,
        isTrue,
      );
      expect(
        write(
          actionId: 'runtime.run',
          args: <String, dynamic>{'mode': 'write'},
          r: review(grade: ''),
          allowMediumAuto: true,
        ).needsApproval,
        isTrue,
      );

      // runtime.shell 高风险必须人工。
      expect(
        write(
          actionId: 'runtime.shell',
          r: review(risk: 'high'),
        ).needsApproval,
        isTrue,
      );
      expect(
        write(
          actionId: 'runtime.shell',
          r: review(risk: 'medium'),
        ).needsApproval,
        isFalse,
      );
    });
  });

  group('派发路径 decideDispatch', () {
    HubTaskApprovalDecision dispatch({
      HubTaskApprovalMode mode = HubTaskApprovalMode.confirm,
      String actionId = 'diary.list',
      Map<String, dynamic> args = const <String, dynamic>{},
      Object? userConfirmed,
      HubTaskReview r = const HubTaskReview(verdict: 'approve'),
      bool allowWriteAuto = false,
      bool allowMediumAuto = false,
    }) => HubTaskPolicy.decideDispatch(
      mode: mode,
      writeCapabilities: writes,
      actionId: actionId,
      args: args,
      script: '',
      review: r,
      allowWriteAuto: allowWriteAuto,
      allowMediumAuto: allowMediumAuto,
      userConfirmed: userConfirmed,
    );

    test('confirm：只读直接 trusted，写操作转 user', () {
      final read = dispatch();
      expect(read.needsApproval, isFalse);
      expect(read.approval, 'trusted');
      expect(read.readOnly, isTrue);

      final write = dispatch(actionId: 'reminder.create');
      expect(write.needsApproval, isTrue);
      expect(write.approval, 'user');
      expect(write.readOnly, isFalse);
    });

    test('userConfirmed 只对应用管理白名单与 deskflow 控制放行', () {
      final appInstall = dispatch(actionId: 'app.install', userConfirmed: true);
      expect(appInstall.needsApproval, isFalse);
      expect(appInstall.approval, 'user');

      final wrongAction = dispatch(
        actionId: 'reminder.create',
        userConfirmed: true,
      );
      expect(wrongAction.needsApproval, isTrue);

      final deskflow = dispatch(
        actionId: 'app.invoke',
        args: <String, dynamic>{'app': 'deskflow', 'action': 'deskflow.client'},
        userConfirmed: true,
      );
      expect(deskflow.needsApproval, isFalse);
      expect(deskflow.approval, 'user');

      final appInvoke = dispatch(
        actionId: 'app.invoke',
        args: <String, dynamic>{'app': 'other', 'action': 'deskflow.client'},
        userConfirmed: true,
      );
      expect(appInvoke.needsApproval, isTrue);

      final notConfirmed = dispatch(
        actionId: 'app.install',
        userConfirmed: false,
      );
      expect(notConfirmed.needsApproval, isTrue);
    });

    test('auto：只读 trusted，写操作复核放行 llm 或转 user', () {
      final read = dispatch(mode: HubTaskApprovalMode.auto);
      expect(read.needsApproval, isFalse);
      expect(read.approval, 'trusted');

      final writeOk = dispatch(
        mode: HubTaskApprovalMode.auto,
        actionId: 'reminder.create',
        allowWriteAuto: true,
      );
      expect(writeOk.needsApproval, isFalse);
      expect(writeOk.approval, 'llm');

      final writeDenied = dispatch(
        mode: HubTaskApprovalMode.auto,
        actionId: 'reminder.create',
        allowWriteAuto: false,
      );
      expect(writeDenied.needsApproval, isTrue);
      expect(writeDenied.approval, 'user');

      final runtimeRead = dispatch(
        mode: HubTaskApprovalMode.auto,
        actionId: 'runtime.run',
        r: review(grade: 'L0'),
      );
      expect(runtimeRead.needsApproval, isFalse);
      expect(runtimeRead.approval, 'trusted');
    });
  });

  group('TTL、上限与审批卡文案', () {
    test('任务 TTL：运行时 / 应用管理 / 普通写 / 只读', () {
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'runtime.run', isWrite: true),
        Duration(hours: 1).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'runtime.check', isWrite: false),
        Duration(hours: 1).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'app.install', isWrite: true),
        Duration(minutes: 30).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'app.invoke', isWrite: true),
        Duration(minutes: 30).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'app.invoke', isWrite: false),
        Duration(minutes: 30).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'reminder.create', isWrite: true),
        Duration(minutes: 5).inMilliseconds,
      );
      expect(
        HubTaskPolicy.taskTtlMs(actionId: 'diary.list', isWrite: false),
        Duration(hours: 24).inMilliseconds,
      );
      expect(HubTaskPolicy.approvalTtl, const Duration(minutes: 10));
      expect(HubTaskPolicy.confirmTtl, const Duration(minutes: 10));
    });

    test('参数/脚本大小上限与拒绝文案', () {
      expect(HubTaskPolicy.argsSizeError(<String, dynamic>{'a': 1}), isNull);
      final tooBig = <String, dynamic>{
        'a': 'x' * (HubTaskPolicy.maxArgsJsonLength + 1),
      };
      expect(HubTaskPolicy.argsSizeError(tooBig), '任务参数过大');
      expect(HubTaskPolicy.scriptSizeError('x' * 10), isNull);
      expect(
        HubTaskPolicy.scriptSizeError(
          'x' * (HubTaskPolicy.maxScriptLength + 1),
        ),
        '运行时脚本超过 64 KB',
      );
    });

    test('复核拒绝文案与审批原因摘要', () {
      expect(
        HubTaskPolicy.reviewRejectedMessage(
          botName: '书房分身',
          review: review(verdict: 'reject', reason: '越权写系统目录'),
        ),
        '书房分身：主终端 LLM 拒绝了这次派发（越权写系统目录）',
      );
      expect(
        HubTaskPolicy.reviewRejectedMessage(
          botName: '',
          review: review(),
          fallback: '拒绝了这一步',
        ),
        '拒绝了这一步',
      );
      expect(
        HubTaskPolicy.approvalReason(
          review: review(risk: 'medium', reason: '需要确认'),
          readOnly: false,
          allowWriteAuto: false,
        ),
        '需要确认；风险 medium；名额未允许自动批准写操作',
      );
      expect(
        HubTaskPolicy.approvalReason(
          review: review(),
          readOnly: true,
          allowWriteAuto: false,
        ),
        isEmpty,
      );
    });

    test('只读判定与 grade 规则独立可用', () {
      expect(
        HubTaskPolicy.isEffectivelyReadOnly(
          writeCapabilities: writes,
          actionId: 'runtime.run',
          args: const <String, dynamic>{'mode': 'READ'},
        ),
        isTrue,
      );
      expect(
        HubTaskPolicy.isEffectivelyReadOnly(
          writeCapabilities: writes,
          actionId: 'runtime.run',
          args: const <String, dynamic>{'mode': 'write'},
        ),
        isFalse,
      );
      expect(
        HubTaskPolicy.isEffectivelyReadOnly(
          writeCapabilities: writes,
          actionId: 'reminder.create',
          args: const <String, dynamic>{},
        ),
        isFalse,
      );
      expect(HubTaskPolicy.gradeAllowsAuto('L0', false), isTrue);
      expect(HubTaskPolicy.gradeAllowsAuto('L1', false), isTrue);
      expect(HubTaskPolicy.gradeAllowsAuto('L2', false), isFalse);
      expect(HubTaskPolicy.gradeAllowsAuto('L2', true), isTrue);
      expect(HubTaskPolicy.gradeAllowsAuto('L3', true), isFalse);
    });

    test('参数 JSON 采样可编码', () {
      expect(utf8.encode(jsonEncode(<String, dynamic>{'k': 'v'})), isNotEmpty);
    });

    test('app.invoke 最小参数校验', () {
      expect(
        HubTaskPolicy.invokeArgsError(const <String, dynamic>{
          'app': 'opencode',
          'action': 'run',
        }),
        isNull,
      );
      expect(
        HubTaskPolicy.invokeArgsError(const <String, dynamic>{'action': 'run'}),
        contains('app'),
      );
      expect(
        HubTaskPolicy.invokeArgsError(const <String, dynamic>{
          'app': 'opencode',
        }),
        contains('action'),
      );
      expect(
        HubTaskPolicy.invokeArgsError(const <String, dynamic>{
          'app': 'opencode',
          'action': 'run',
          'args': 'bad',
        }),
        contains('args'),
      );
    });
  });

  group('附件元数据清洗', () {
    test('白名单字段、非法项丢弃、最多 10 条、url 限制', () {
      final cleaned = sanitizeMessageAttachments(<Object?>[
        <String, dynamic>{
          'id': 'f1',
          'name': 'a.md',
          'size': 12,
          'contentType': 'text/markdown',
          'url': 'hub://attachment/f1',
          'sha256': 'should-be-dropped',
          'localPath': '/secret',
        },
        <String, dynamic>{
          'id': 'f2',
          'name': 'b.png',
          'size': 3,
          'url': 'https://cdn.example.com/b.png',
        },
        <String, dynamic>{'id': 'bad_url', 'url': 'file:///etc/passwd'},
        <String, dynamic>{'name': 'no-id', 'url': 'http://x/y'},
        'not-a-map',
      ]);
      expect(cleaned, hasLength(2));
      expect(cleaned.first.keys.toSet(), <String>{
        'id',
        'name',
        'size',
        'contentType',
        'url',
      });
      expect(cleaned.first['id'], 'f1');
      expect(cleaned.first['size'], 12);
      expect(cleaned.last['id'], 'f2');
      expect(cleaned.last['contentType'], '');

      final many = sanitizeMessageAttachments(<Object?>[
        for (var i = 0; i < 15; i++)
          <String, dynamic>{'id': 'f$i', 'url': 'hub://attachment/f$i'},
      ]);
      expect(many, hasLength(10));
      expect(many.last['id'], 'f9');
      expect(sanitizeMessageAttachments('not-a-list'), isEmpty);
    });
  });
}
