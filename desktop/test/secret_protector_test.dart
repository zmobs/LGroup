import 'dart:async';
import 'dart:io';

import 'package:dobuilder_app_kit/core/secret_protector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('round-trips secrets through DPAPI', () {
    const secret = 'secret-value-中文';
    final encrypted = SecretProtector.protect(secret);

    expect(SecretProtector.isProtected(encrypted), isTrue);
    expect(encrypted, isNot(contains(secret)));
    expect(SecretProtector.unprotect(encrypted), secret);
  }, skip: !Platform.isWindows);

  test('leaves empty values and legacy plaintext untouched', () {
    expect(SecretProtector.protect(''), '');
    expect(SecretProtector.unprotect(''), '');
    expect(SecretProtector.unprotect('legacy'), 'legacy');
  });

  test('keeps already protected values untouched', () {
    const protected = 'dpapi:v1:YWJj';
    expect(SecretProtector.protect(protected), protected);
  });

  test('keeps macOS ciphertext untouched on other platforms', () {
    const protected = 'mek:v1:YWJj';
    expect(SecretProtector.isProtected(protected), isTrue);
    expect(SecretProtector.protect(protected), protected);
    expect(SecretProtector.unprotect(protected), protected);
  }, skip: Platform.isMacOS);

  test(
    'throws on corrupted protected data instead of returning an empty key',
    () {
      expect(
        () => SecretProtector.unprotect('dpapi:v1:not-valid-base64'),
        throwsA(isA<SecretProtectorException>()),
      );
    },
    skip: !Platform.isWindows,
  );

  group('decideMasterKeyState', () {
    const length = 32;

    test('uses a stored key of the right length', () {
      expect(
        decideMasterKeyState(
          stored: Uint8List(length),
          keyExists: true,
          masterKeyLength: length,
        ),
        MasterKeyState.available,
      );
    });

    test('creates a new key only when the entry is confirmed absent', () {
      expect(
        decideMasterKeyState(
          stored: null,
          keyExists: false,
          masterKeyLength: length,
        ),
        MasterKeyState.absent,
      );
    });

    test('keeps the entry when it exists but cannot be read', () {
      expect(
        decideMasterKeyState(
          stored: null,
          keyExists: true,
          masterKeyLength: length,
        ),
        MasterKeyState.lockedOrUnknown,
      );
    });

    test('keeps the entry when a corrupt read returns a wrong-length key', () {
      expect(
        decideMasterKeyState(
          stored: Uint8List(8),
          keyExists: true,
          masterKeyLength: length,
        ),
        MasterKeyState.lockedOrUnknown,
      );
    });
  });

  test('启动超时后迟到的钥匙串结果仍被采纳', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('dobuilder/secret');
    final key = Uint8List.fromList(List<int>.generate(32, (index) => index));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'readMasterKey') {
            // 模拟用户过几秒才在系统弹窗里点「始终允许」。
            await Future<void>.delayed(const Duration(milliseconds: 300));
            return key;
          }
          return true;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      SecretProtector.resetForTesting();
    });

    SecretProtector.resetForTesting();
    await expectLater(
      SecretProtector.initialize().timeout(const Duration(milliseconds: 50)),
      throwsA(isA<TimeoutException>()),
    );
    // 超时只是让启动继续，界面此时仍是降级提示。
    expect(SecretProtector.masterKeyAvailable.value, isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 500));
    // 迟到的密钥要收下并广播，界面据此撤掉「钥匙串不可用」提示。
    expect(SecretProtector.masterKeyAvailable.value, isTrue);
  }, skip: !Platform.isMacOS);

  testWidgets('initialization never overwrites an unreadable keychain entry', (
    tester,
  ) async {
    const channel = MethodChannel('dobuilder/secret');
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          // 模拟换签名/未授权：读不到数据，但条目确实还在。
          if (call.method == 'readMasterKey') return null;
          if (call.method == 'keychainItemExists') return true;
          return true;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      SecretProtector.resetForTesting();
    });

    // 条目在但读不出：绝不生成/写入新密钥。
    SecretProtector.resetForTesting();
    await SecretProtector.initialize();
    expect(calls, contains('readMasterKey'));
    expect(calls, contains('keychainItemExists'));
    expect(calls, isNot(contains('writeMasterKey')));

    // 查询存在性本身抛错：按存在处理，同样不覆盖。
    calls.clear();
    SecretProtector.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'readMasterKey') return null;
          if (call.method == 'keychainItemExists') {
            throw PlatformException(code: 'keychain-error');
          }
          return true;
        });
    await SecretProtector.initialize();
    expect(calls, isNot(contains('writeMasterKey')));

    // 确认条目不存在：才允许生成并写入新密钥。
    calls.clear();
    SecretProtector.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'readMasterKey') return null;
          if (call.method == 'keychainItemExists') return false;
          if (call.method == 'writeMasterKey') return true;
          return null;
        });
    await SecretProtector.initialize();
    expect(calls, contains('writeMasterKey'));
  }, skip: !Platform.isMacOS);
}
