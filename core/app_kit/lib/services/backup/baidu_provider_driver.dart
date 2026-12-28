import 'package:http/http.dart' as http;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'baidu_drive_client.dart';
import 'baidu_oauth.dart';

/// 百度网盘供应商：OAuth 授权 + 网盘接口传输。
class BaiduProviderDriver extends BackupProviderDriver {
  BaiduProviderDriver({
    required http.Client httpClient,
    required BaiduOAuth oauth,
    BackupProvider Function(BackupConfig config)? legacyProviderFactory,
  }) : _httpClient = httpClient,
       _oauth = oauth,
       _legacyProviderFactory = legacyProviderFactory;

  // 保留命名参数构造函数以便阅读；字段赋值在下方。

  static const BackupProviderDescriptor _descriptor = BackupProviderDescriptor(
    kind: 'baidu',
    displayName: '百度网盘',
    description: '通过百度网盘开放平台 OAuth 授权上传。',
    iconKey: 'cloud',
    supportsQuota: true,
    requiresConnect: true,
    fields: [
      BackupProviderField(key: 'appKey', label: 'AppKey'),
      BackupProviderField(key: 'appSecret', label: 'SecretKey', secret: true),
      BackupProviderField(key: 'appName', label: '应用名'),
    ],
  );

  final http.Client _httpClient;
  final BaiduOAuth _oauth;
  final BackupProvider Function(BackupConfig config)? _legacyProviderFactory;

  @override
  BackupProviderDescriptor get descriptor => _descriptor;

  @override
  bool isConfigured(BackupDestinationConfig destination) {
    return destination.id == BackupConfig.baiduDestinationId &&
        destination.field('appKey').trim().isNotEmpty &&
        destination.field('appSecret').trim().isNotEmpty &&
        destination.field('appName').trim().isNotEmpty;
  }

  @override
  bool isConnected(BackupDestinationConfig destination) {
    if (!isConfigured(destination)) {
      return false;
    }
    final accessToken = destination.secrets['accessToken'];
    final refreshToken = destination.secrets['refreshToken'];
    return accessToken is String &&
        accessToken.isNotEmpty &&
        refreshToken is String &&
        refreshToken.isNotEmpty;
  }

  @override
  BackupProvider create(BackupProviderContext context) {
    final factory = _legacyProviderFactory;
    if (factory != null) {
      return factory(context.config);
    }
    return BaiduDriveClient(
      config: context.config,
      oauth: _oauth,
      onConfigChanged: context.onConfigChanged,
      client: _httpClient,
    );
  }

  @override
  Future<void> connect(BackupProviderContext context) async {
    final requestCode = context.requestCode;
    if (requestCode == null) {
      throw const BackupException('缺少授权回调');
    }
    final config = context.config;
    if (!isConfigured(context.destination)) {
      throw const BackupException('请完整填写 AppKey、SecretKey 和应用名');
    }
    final tokens = await _oauth.authorize(config, requestCode: requestCode);
    if (tokens == null) {
      return;
    }
    final current =
        config.destinationById(context.destination.id) ?? context.destination;
    var updated = config.withDestination(
      current.copyWith(
        enabled: true,
        secrets: {
          ...current.secrets,
          'accessToken': tokens.accessToken,
          'refreshToken': tokens.refreshToken,
        },
        config: {
          ...current.config,
          'expiresAt': tokens.expiresAt.millisecondsSinceEpoch,
        },
        lastError: null,
      ),
    );
    await context.onConfigChanged(updated);

    try {
      final client = create(
        BackupProviderContext(
          destination: updated.destinationById(current.id) ?? current,
          config: updated,
          onConfigChanged: context.onConfigChanged,
        ),
      );
      if (client is BaiduDriveClient) {
        final userName = await client.fetchUserName();
        if (userName != null && userName.isNotEmpty) {
          final latest = updated.destinationById(current.id) ?? current;
          updated = updated.withDestination(
            latest.copyWith(config: {...latest.config, 'userName': userName}),
          );
          await context.onConfigChanged(updated);
        }
      }
    } catch (_) {
      // 用户名只用于展示，不影响授权与备份。
    }
  }

  @override
  BackupConfig disconnect(
    BackupConfig config,
    BackupDestinationConfig destination,
  ) {
    final current = config.destinationById(destination.id) ?? destination;
    final configMap = Map<String, Object?>.of(current.config)
      ..remove('userName')
      ..remove('expiresAt');
    final secrets = Map<String, Object?>.of(current.secrets)
      ..remove('accessToken')
      ..remove('refreshToken');
    return config.withDestination(
      current.copyWith(
        enabled: false,
        config: configMap,
        secrets: secrets,
        lastError: null,
      ),
    );
  }
}
