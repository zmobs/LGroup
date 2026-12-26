/// LGroup 侧的 server-manager 连接配置（运行期视图）。
///
/// 持久化已迁到个人数据（保险箱）的插件归属条目，见 `server_manager_actions.dart`；
/// 这里只作为 [ServerManagerClient] 的入参模型。
class ServerManagerConfig {
  const ServerManagerConfig({
    this.host = '',
    this.port = 22,
    this.user = '',
    this.identityFile = '',
    this.remoteBinary = '/usr/local/bin/server-manager',
    this.knownHostsFile = '',
  });

  final String host;
  final int port;
  final String user;
  final String identityFile;
  final String remoteBinary;
  final String knownHostsFile;

  bool get isConfigured =>
      host.trim().isNotEmpty &&
      user.trim().isNotEmpty &&
      remoteBinary.trim().isNotEmpty;

  ServerManagerConfig copyWith({
    String? host,
    int? port,
    String? user,
    String? identityFile,
    String? remoteBinary,
    String? knownHostsFile,
  }) {
    return ServerManagerConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      user: user ?? this.user,
      identityFile: identityFile ?? this.identityFile,
      remoteBinary: remoteBinary ?? this.remoteBinary,
      knownHostsFile: knownHostsFile ?? this.knownHostsFile,
    );
  }

  factory ServerManagerConfig.fromJson(Map<String, dynamic> json) {
    return ServerManagerConfig(
      host: '${json['host'] ?? ''}'.trim(),
      port: _intOr(json['port'], 22),
      user: '${json['user'] ?? ''}'.trim(),
      identityFile: '${json['identityFile'] ?? ''}'.trim(),
      remoteBinary: '${json['remoteBinary'] ?? ''}'.trim().isEmpty
          ? '/usr/local/bin/server-manager'
          : '${json['remoteBinary']}'.trim(),
      knownHostsFile: '${json['knownHostsFile'] ?? ''}'.trim(),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'host': host,
    'port': port,
    'user': user,
    'identityFile': identityFile,
    'remoteBinary': remoteBinary,
    'knownHostsFile': knownHostsFile,
  };

  static int _intOr(Object? value, int fallback) {
    if (value is int) {
      return value;
    }
    return int.tryParse('${value ?? ''}') ?? fallback;
  }
}
