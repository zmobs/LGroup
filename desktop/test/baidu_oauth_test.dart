import 'dart:convert';

import 'package:dobuilder_app_kit/models/backup_models.dart';
import 'package:dobuilder_app_kit/services/backup/baidu_oauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('uses OOB authorization and exchanges the pasted code', () async {
    late Uri authorizationUri;
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/oauth/2.0/token');
      expect(request.bodyFields['grant_type'], 'authorization_code');
      expect(request.bodyFields['code'], 'authorization-code');
      expect(request.bodyFields['redirect_uri'], 'oob');
      expect(request.bodyFields['client_id'], 'app-key');
      expect(request.bodyFields['client_secret'], 'app-secret');
      expect(request.url.queryParameters, isEmpty);
      return http.Response(
        jsonEncode({
          'access_token': 'access-token',
          'refresh_token': 'refresh-token',
          'expires_in': 3600,
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final oauth = BaiduOAuth(
      client: client,
      browserLauncher: (uri) async {
        authorizationUri = uri;
        return true;
      },
    );

    final tokens = await oauth.authorize(
      const BackupConfig(
        appKey: ' app-key\n',
        appSecret: ' app-secret\u200B',
        appName: 'TestApp',
      ),
      requestCode: (uri) async {
        expect(uri, authorizationUri);
        final state = authorizationUri.queryParameters['state']!;
        return 'https://openapi.baidu.com/oauth/2.0/login_success'
            '?code=authorization-code&state=$state';
      },
    );

    expect(authorizationUri.queryParameters['response_type'], 'code');
    expect(authorizationUri.queryParameters['client_id'], 'app-key');
    expect(authorizationUri.queryParameters['redirect_uri'], 'oob');
    expect(authorizationUri.queryParameters['scope'], 'basic,netdisk');
    expect(authorizationUri.queryParameters['state'], isNotEmpty);
    expect(tokens, isNotNull);
    expect(tokens!.accessToken, 'access-token');
    expect(tokens.refreshToken, 'refresh-token');
  });

  test(
    'returns null without requesting a token when authorization is canceled',
    () async {
      var tokenRequested = false;
      final oauth = BaiduOAuth(
        client: MockClient((request) async {
          tokenRequested = true;
          return http.Response('{}', 200);
        }),
        browserLauncher: (uri) async => true,
      );

      final tokens = await oauth.authorize(
        const BackupConfig(
          appKey: 'app-key',
          appSecret: 'app-secret',
          appName: 'TestApp',
        ),
        requestCode: (uri) async => null,
      );

      expect(tokens, isNull);
      expect(tokenRequested, isFalse);
    },
  );

  test('refreshes an expiring token', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.bodyFields['grant_type'], 'refresh_token');
      expect(request.bodyFields['refresh_token'], 'old-refresh');
      expect(request.bodyFields['client_id'], 'app-key');
      expect(request.bodyFields['client_secret'], 'app-secret');
      expect(request.url.queryParameters, isEmpty);
      return http.Response(
        jsonEncode({'access_token': 'new-access', 'expires_in': 3600}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final tokens = await BaiduOAuth(client: client).refresh(
      const BackupConfig(
        appKey: 'app-key',
        appSecret: 'app-secret',
        appName: 'TestApp',
        refreshToken: 'old-refresh',
      ),
    );

    expect(tokens.accessToken, 'new-access');
    expect(tokens.refreshToken, 'old-refresh');
  });

  test('rejects an authorization response with a mismatched state', () async {
    var tokenRequested = false;
    final oauth = BaiduOAuth(
      client: MockClient((request) async {
        tokenRequested = true;
        return http.Response('{}', 200);
      }),
      browserLauncher: (uri) async => true,
    );

    await expectLater(
      oauth.authorize(
        const BackupConfig(
          appKey: 'app-key',
          appSecret: 'app-secret',
          appName: 'TestApp',
        ),
        requestCode: (uri) async {
          return 'https://openapi.baidu.com/oauth/2.0/login_success'
              '?code=authorization-code&state=attacker';
        },
      ),
      throwsA(isA<BackupException>()),
    );
    expect(tokenRequested, isFalse);
  });
}
