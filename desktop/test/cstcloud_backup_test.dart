import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup_app_kit/models/backup_models.dart';
import 'package:lgroup_app_kit/services/backup/cstcloud_drive_client.dart';
import 'package:lgroup_app_kit/services/backup/cstcloud_provider_driver.dart';
import 'package:lgroup_app_kit/services/backup/s3_signer.dart';

class _FakeS3 {
  _FakeS3();

  final String bucket = 'backup-bucket';
  final Map<String, Uint8List> objects = <String, Uint8List>{};
  final List<String> authHeaders = <String>[];
  final List<String> methods = <String>[];

  http.Client client() {
    return MockClient((request) async {
      final auth = request.headers['authorization'] ?? '';
      authHeaders.add(auth);
      methods.add(request.method);
      expect(auth, startsWith('AWS4-HMAC-SHA256 Credential=AKTEST/'));
      expect(auth, contains('/us-east-1/s3/aws4_request'));
      expect(auth, contains('SignedHeaders='));
      expect(request.headers['x-amz-content-sha256'], isNotEmpty);
      expect(request.headers['x-amz-date'], matches(RegExp(r'^\d{8}T\d{6}Z$')));

      final path = request.url.path;
      final prefixPath = '/$bucket';
      if (!path.startsWith(prefixPath)) {
        return _xmlError(404, 'NoSuchBucket', 'bucket missing');
      }
      final rawKey = path.length > prefixPath.length
          ? path.substring(prefixPath.length + 1)
          : '';
      final key = Uri.decodeComponent(rawKey);

      if (request.method == 'GET' && key.isEmpty) {
        return _listResponse(request.url.queryParameters);
      }
      if (request.method == 'PUT') {
        final copySource = request.headers['x-amz-copy-source'];
        if (copySource != null) {
          final source = copySource.startsWith('/$bucket/')
              ? copySource.substring(bucket.length + 2)
              : copySource;
          final sourceKey = Uri.decodeComponent(source);
          final bytes = objects[sourceKey];
          if (bytes == null) {
            return _xmlError(404, 'NoSuchKey', 'source missing');
          }
          objects[key] = Uint8List.fromList(bytes);
          return http.Response('', 200);
        }
        objects[key] = Uint8List.fromList(request.bodyBytes);
        return http.Response('', 200);
      }
      if (request.method == 'GET') {
        final bytes = objects[key];
        if (bytes == null) {
          return _xmlError(404, 'NoSuchKey', 'key missing');
        }
        return http.Response.bytes(bytes, 200);
      }
      if (request.method == 'DELETE') {
        objects.remove(key);
        return http.Response('', 204);
      }
      return _xmlError(400, 'InvalidRequest', 'unexpected ${request.method}');
    });
  }

  http.Response _listResponse(Map<String, String> query) {
    final prefix = query['prefix'] ?? '';
    final delimiter = query['delimiter'];
    final contents = <String>[];
    final commonPrefixes = <String>{};
    for (final entry in objects.entries) {
      if (!entry.key.startsWith(prefix)) {
        continue;
      }
      final remainder = entry.key.substring(prefix.length);
      if (delimiter != null && remainder.contains(delimiter)) {
        final index = remainder.indexOf(delimiter);
        commonPrefixes.add('$prefix${remainder.substring(0, index + 1)}');
        continue;
      }
      contents.add(
        '<Contents><Key>${entry.key}</Key>'
        '<Size>${entry.value.length}</Size>'
        '<LastModified>2027-01-01T00:00:00.000Z</LastModified></Contents>',
      );
    }
    final body =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
        '<IsTruncated>false</IsTruncated>'
        '${contents.join()}'
        '${commonPrefixes.map((item) => '<CommonPrefixes><Prefix>$item</Prefix></CommonPrefixes>').join()}'
        '</ListBucketResult>';
    return http.Response(
      body,
      200,
      headers: {'content-type': 'application/xml'},
    );
  }

  http.Response _xmlError(int status, String code, String message) {
    return http.Response(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Error><Code>$code</Code><Message>$message</Message></Error>',
      status,
      headers: {'content-type': 'application/xml'},
    );
  }
}

void main() {
  test('S3 SigV4 签名与 AWS 官方示例一致', () {
    const signer = S3Signer(
      accessKey: 'AKIAIOSFODNN7EXAMPLE',
      secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
      region: 'us-east-1',
    );
    final headers = signer.sign(
      method: 'GET',
      canonicalUri: '/test.txt',
      canonicalQuery: '',
      headers: const {
        'host': 'examplebucket.s3.amazonaws.com',
        'range': 'bytes=0-9',
      },
      requestPayloadHash: S3Signer.emptyPayloadSha256,
      now: DateTime.utc(2013, 5, 24),
    );
    expect(
      headers['Authorization'],
      'AWS4-HMAC-SHA256 '
      'Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, '
      'SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, '
      'Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
    );
  });

  test('CSTCloud 驱动按 S3 凭证判断配置与连接状态', () {
    final fake = _FakeS3();
    final driver = CstCloudProviderDriver(httpClient: fake.client());
    const empty = BackupDestinationConfig(
      id: 'cstcloud',
      kind: BackupDestinationKind('cstcloud'),
      config: {'bucket': 'backup-bucket', 'accessKeyId': 'AKTEST'},
    );
    expect(driver.descriptor.kind, 'cstcloud');
    expect(driver.descriptor.requiresConnect, isFalse);
    expect(
      driver.descriptor.fields.map((field) => field.key),
      containsAll([
        'endpoint',
        'bucket',
        'accessKeyId',
        'accessKeySecret',
        'region',
      ]),
    );
    expect(driver.isConfigured(empty), isFalse);
    expect(driver.isConnected(empty), isFalse);

    const configured = BackupDestinationConfig(
      id: 'cstcloud',
      kind: BackupDestinationKind('cstcloud'),
      config: {'bucket': 'backup-bucket', 'accessKeyId': 'AKTEST'},
      secrets: {'accessKeySecret': 'SECRET'},
    );
    expect(driver.isConfigured(configured), isTrue);
    expect(driver.isConnected(configured), isTrue);
    expect(driver.defaultName(configured), '数据胶囊 · backup-bucket');
  });

  test('CSTCloud S3 客户端上传、列出、下载、移动与删除', () async {
    final fake = _FakeS3();
    const destination = BackupDestinationConfig(
      id: 'cstcloud',
      kind: BackupDestinationKind('cstcloud'),
      config: {
        'bucket': 'backup-bucket',
        'accessKeyId': 'AKTEST',
        'region': 'us-east-1',
      },
      secrets: {'accessKeySecret': 'SECRET'},
    );
    final client = CstCloudDriveClient(
      destination: destination,
      client: fake.client(),
    );

    await client.ensureFolders();
    expect(fake.objects.containsKey('LGroup/'), isTrue);
    expect(fake.objects.containsKey('LGroup/diary/'), isTrue);
    expect(fake.objects.containsKey('LGroup/diary/attachments/'), isTrue);
    expect(fake.objects.containsKey('LGroup/db/'), isTrue);
    expect(fake.objects.containsKey('LGroup/trash/'), isTrue);

    final bytes = Uint8List.fromList([1, 2, 3]);
    await client.uploadBytes(
      bytes: bytes,
      remotePath: '/LGroup/diary/2027-01-01.md.dbb',
    );
    expect(fake.objects['LGroup/diary/2027-01-01.md.dbb'], bytes);

    final listed = await client.listFiles('/LGroup/diary');
    expect(listed.map((file) => file.name), contains('2027-01-01.md.dbb'));
    final file = listed.firstWhere((item) => !item.isDirectory);
    expect(await client.downloadBackup(file), [1, 2, 3]);

    final root = await client.listFiles('/');
    expect(
      root.any((item) => item.isDirectory && item.name == 'LGroup'),
      isTrue,
    );

    await client.movePath(
      from: '/LGroup/diary/2027-01-01.md.dbb',
      to: '/LGroup/trash/2027-01-01.md.dbb',
    );
    expect(fake.objects.containsKey('LGroup/diary/2027-01-01.md.dbb'), isFalse);
    expect(fake.objects['LGroup/trash/2027-01-01.md.dbb'], bytes);

    await client.deletePaths(['/LGroup/trash/2027-01-01.md.dbb']);
    expect(fake.objects.containsKey('LGroup/trash/2027-01-01.md.dbb'), isFalse);
    expect(fake.authHeaders, isNotEmpty);
  });
}
