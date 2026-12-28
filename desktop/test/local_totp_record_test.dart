import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/chat/local_totp_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('dobuilder_totp_');
  });

  tearDown(() async {
    await deleteTempDirectory(directory);
  });

  test('解析 bootstrap 响应里的 secret、otpauth 与恢复码', () async {
    final file = File(p.join(directory.path, 'owner-bootstrap.json'));
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'ok': true,
        'user': <String, Object?>{'email': 'owner@example.com'},
        'totp': <String, Object?>{
          'secret': 'JBSWY3DPEHPK3PXP',
          'otpauth':
              'otpauth://totp/LGroup:owner@example.com?secret=JBSWY3DPEHPK3PXP',
        },
        'recoveryCodes': <String>['AAAAA-BBBBB', 'CCCCC-DDDDD'],
      }),
    );

    final record = await LocalTotpRecord.read(file: file);

    expect(record, isNotNull);
    expect(record!.email, 'owner@example.com');
    expect(record.setup.secret, 'JBSWY3DPEHPK3PXP');
    expect(record.setup.otpauth, startsWith('otpauth://totp/'));
    expect(record.setup.recoveryCodes, <String>['AAAAA-BBBBB', 'CCCCC-DDDDD']);
    expect(record.path, file.path);
  });

  test('文件不存在时返回 null，不抛异常', () async {
    final record = await LocalTotpRecord.read(
      file: File(p.join(directory.path, 'missing.json')),
    );
    expect(record, isNull);
  });

  test('没有 totp.secret 或 JSON 损坏时返回 null', () async {
    final noSecret = File(p.join(directory.path, 'no-totp.json'));
    await noSecret.writeAsString(
      jsonEncode(<String, Object?>{
        'user': <String, Object?>{'email': 'owner@example.com'},
        'recoveryCodes': <String>['AAAAA-BBBBB'],
      }),
    );
    expect(await LocalTotpRecord.read(file: noSecret), isNull);

    final broken = File(p.join(directory.path, 'broken.json'));
    await broken.writeAsString('{not json');
    expect(await LocalTotpRecord.read(file: broken), isNull);
  });

  test('默认路径落在 ~/.config/dobuilder 下', () {
    final file = LocalTotpRecord.defaultFile(
      environment: <String, String>{'USERPROFILE': p.join('C:', 'Users', 'me')},
    );
    expect(
      file.path,
      endsWith(p.join('.config', 'dobuilder', 'owner-bootstrap.json')),
    );
  });
}
