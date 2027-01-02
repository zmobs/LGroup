import 'package:http/http.dart' as http;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'cstcloud_drive_client.dart';

/// CSTCloud 数据胶囊供应商：使用数据胶囊官方 S3 兼容接入点（s3.cstcloud.cn）。
class CstCloudProviderDriver extends BackupProviderDriver {
  CstCloudProviderDriver({required this.httpClient, this.baseUri});

  static const BackupProviderDescriptor _descriptor = BackupProviderDescriptor(
    kind: 'cstcloud',
    displayName: 'CSTCloud 数据胶囊',
    description: '通过数据胶囊官方 S3 接入点（s3.cstcloud.cn）备份到指定数据空间（桶）。',
    iconKey: 'cloud',
    requiresConnect: false,
    fields: [
      BackupProviderField(
        key: 'endpoint',
        label: 'S3 接入点',
        hint: '默认 s3.cstcloud.cn，可留空',
        required: false,
      ),
      BackupProviderField(
        key: 'bucket',
        label: '桶名',
        hint: '数据胶囊 → 客户端管理 → S3 客户端显示的桶名',
      ),
      BackupProviderField(key: 'accessKeyId', label: 'AccessKey ID'),
      BackupProviderField(
        key: 'accessKeySecret',
        label: 'AccessKey Secret',
        secret: true,
      ),
      BackupProviderField(
        key: 'region',
        label: 'Region',
        hint: '一般留空（默认 us-east-1）',
        required: false,
      ),
    ],
  );

  final http.Client httpClient;
  final Uri? baseUri;

  @override
  BackupProviderDescriptor get descriptor => _descriptor;

  @override
  bool isConfigured(BackupDestinationConfig destination) {
    final secret = destination.secrets['accessKeySecret'];
    return destination.field('bucket').trim().isNotEmpty &&
        destination.field('accessKeyId').trim().isNotEmpty &&
        secret is String &&
        secret.trim().isNotEmpty;
  }

  @override
  bool isConnected(BackupDestinationConfig destination) =>
      isConfigured(destination);

  @override
  BackupProvider create(BackupProviderContext context) {
    return CstCloudDriveClient(
      destination: context.destination,
      client: httpClient,
      baseUri: baseUri,
    );
  }

  @override
  String defaultName(BackupDestinationConfig destination) {
    final bucket = destination.field('bucket').trim();
    return bucket.isEmpty ? descriptor.displayName : '数据胶囊 · $bucket';
  }
}
