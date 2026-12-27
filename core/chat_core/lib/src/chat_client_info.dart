import 'dart:ffi' show Abi;
import 'dart:io';

/// 客户端自描述信息：随 HTTP 请求头与 WebSocket 认证帧上报给服务端。
///
/// 服务端据此做最低版本拦截、灰度分桶与版本统计；宿主启动时调用一次
/// [configure] 或 [configureForCurrentHost] 即可，默认空值不上报版本字段。
class ChatClientInfo {
  const ChatClientInfo({
    this.name = '',
    this.version = '',
    this.platform = '',
    this.arch = '',
    this.channel = 'stable',
  });

  final String name;
  final String version;
  final String platform;
  final String arch;
  final String channel;

  static ChatClientInfo current = const ChatClientInfo();

  static void configure({
    required String name,
    required String version,
    String? platform,
    String? arch,
    String channel = 'stable',
  }) {
    current = ChatClientInfo(
      name: name.trim(),
      version: version.trim(),
      platform: (platform ?? platformName()).trim().toLowerCase(),
      arch: (arch ?? archName()).trim().toLowerCase(),
      channel: channel.trim().toLowerCase(),
    );
  }

  static void configureForCurrentHost({
    required String name,
    required String version,
    String channel = 'stable',
  }) {
    configure(
      name: name,
      version: version,
      platform: platformName(),
      arch: archName(),
      channel: channel,
    );
  }

  Map<String, String> get headers => <String, String>{
    if (name.isNotEmpty) 'x-client-name': name,
    if (version.isNotEmpty) 'x-client-version': version,
    if (platform.isNotEmpty) 'x-client-platform': platform,
    if (channel.isNotEmpty) 'x-client-channel': channel,
  };

  static String platformName() {
    if (Platform.isWindows) {
      return 'windows';
    }
    if (Platform.isMacOS) {
      return 'macos';
    }
    if (Platform.isLinux) {
      return 'linux';
    }
    if (Platform.isAndroid) {
      return 'android';
    }
    if (Platform.isIOS) {
      return 'ios';
    }
    return 'unknown';
  }

  static String archName() {
    final abi = Abi.current().toString().toLowerCase();
    return abi.contains('arm64') ? 'arm64' : 'x64';
  }
}
