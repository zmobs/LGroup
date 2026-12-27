import 'dart:convert';
import 'dart:io';

import 'package:lgroup_ctl_core/lgroup_ctl_core.dart';
import 'package:test/test.dart';

void main() {
  test('端点文件往返与字段校验', () async {
    final dir = await Directory.systemTemp.createTemp('lgroup_ctl_proto_');
    addTearDown(() => dir.delete(recursive: true));
    final file = ctlEndpointFileForDataDirectory(dir);
    await file.parent.create(recursive: true);
    final endpoint = CtlEndpoint(
      protocol: ctlProtocolVersion,
      port: 51234,
      pid: 42,
      startedAt: DateTime.parse('2026-12-27T10:00:00.000'),
      token: generateCtlToken(),
      appVersion: '0.1.0+abc',
    );
    await file.writeAsString(jsonEncode(endpoint.toJson()));
    final loaded = await CtlEndpoint.read(file);
    expect(loaded.port, 51234);
    expect(loaded.pid, 42);
    expect(loaded.token, endpoint.token);
    expect(loaded.appVersion, '0.1.0+abc');
  });

  test('缺少端点文件返回 app_not_running', () async {
    final dir = await Directory.systemTemp.createTemp('lgroup_ctl_proto_');
    addTearDown(() => dir.delete(recursive: true));
    final file = ctlEndpointFileForDataDirectory(dir);
    await expectLater(
      CtlEndpoint.read(file),
      throwsA(
        isA<CtlException>().having(
          (error) => error.code,
          'code',
          CtlErrorCodes.appNotRunning,
        ),
      ),
    );
  });

  test('协议版本不一致返回 protocol_mismatch', () async {
    final dir = await Directory.systemTemp.createTemp('lgroup_ctl_proto_');
    addTearDown(() => dir.delete(recursive: true));
    final file = ctlEndpointFileForDataDirectory(dir);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'protocol': ctlProtocolVersion + 1,
        'port': 1234,
        'pid': 1,
        'startedAt': DateTime.now().toIso8601String(),
        'token': 'lgctl_x',
      }),
    );
    await expectLater(
      CtlEndpoint.read(file),
      throwsA(
        isA<CtlException>().having(
          (error) => error.code,
          'code',
          CtlErrorCodes.protocolMismatch,
        ),
      ),
    );
  });

  test('回环 Host 判定', () {
    expect(ctlIsLoopbackHost('127.0.0.1:8080'), isTrue);
    expect(ctlIsLoopbackHost('localhost'), isTrue);
    expect(ctlIsLoopbackHost('[::1]:9000'), isTrue);
    expect(ctlIsLoopbackHost('evil.example.com'), isFalse);
    expect(ctlIsLoopbackHost('127.0.0.1.evil.com'), isFalse);
    expect(ctlIsLoopbackHost(null), isFalse);
  });

  test('退出码映射', () {
    expect(
      ctlExitCodeForError(CtlErrorCodes.confirmationRequired),
      ctlExitConfirmation,
    );
    expect(ctlExitCodeForError(CtlErrorCodes.vaultLocked), ctlExitPrecondition);
    expect(ctlExitCodeForError(CtlErrorCodes.authInvalid), ctlExitAuth);
    expect(ctlExitCodeForError(CtlErrorCodes.appNotRunning), ctlExitNotRunning);
    expect(ctlExitCodeForError(CtlErrorCodes.invalidArgs), ctlExitUsage);
    expect(ctlExitCodeForError(CtlErrorCodes.notFound), ctlExitFailure);
    expect(ctlExitCodeForError(CtlErrorCodes.grantRequired), ctlExitAuth);
    expect(ctlExitCodeForError(CtlErrorCodes.grantScopeDenied), ctlExitAuth);
  });

  test('命令描述符往返', () {
    const descriptor = CtlCommandDescriptor(
      name: 'diary.save',
      domain: 'diary',
      action: 'save',
      summary: '保存日记',
      params: <String, Object?>{'type': 'object'},
      risk: CtlRisk.write,
      requiresUnlock: true,
    );
    final restored = CtlCommandDescriptor.fromJson(descriptor.toJson());
    expect(restored.name, descriptor.name);
    expect(restored.risk, CtlRisk.write);
    expect(restored.requiresUnlock, isTrue);
  });

  test('令牌带前缀且不重复', () {
    final a = generateCtlToken();
    final b = generateCtlToken();
    expect(a.startsWith(ctlTokenPrefix), isTrue);
    expect(a, isNot(b));
  });
}
