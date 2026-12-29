import 'app_definition.dart';
import 'app_invoke_spec.dart';
import 'app_runtime_contract.dart';
import 'managed_app.dart';

/// 把应用中心定义与代码执行契约合成为运行时视图 [ManagedApp]。
///
/// 展示信息、检测路径、包引用安装渠道都来自定义；受控调用动作与官方脚本
/// 安装渠道来自 [AppRuntimeContract]。这样安装检测/受控调用服务不用关心
/// 数据来源，目录本身也不再手写第二份。
ManagedApp managedAppView(AppDefinition definition) {
  final pack = definition.primaryCapabilityPack;
  final contract = runtimeContractFor(pack.isEmpty ? definition.id : pack);
  final platforms = <String, AppPlatformSpec>{};
  for (final entry in definition.detect.entries) {
    final legacy = AppPlatforms.keyForWire(entry.key);
    if (legacy == null) {
      continue;
    }
    platforms[legacy] = AppPlatformSpec(
      detectPaths: entry.value.paths,
      cliPaths: entry.value.cliPaths,
      defaultSilentArgs: '',
    );
  }
  final detectValues = definition.detect.values.toList(growable: false);
  final pathCommand = detectValues
      .map((item) => item.pathCommand)
      .firstWhere((value) => value.isNotEmpty, orElse: () => '');
  final processName = detectValues
      .map((item) => item.processName)
      .firstWhere((value) => value.isNotEmpty, orElse: () => '');
  final channels = <AppInstallChannel>[];
  final merged = <String, _ChannelBuilder>{};
  for (final source in definition.resolvedInstallSources) {
    if (source.kind != AppInstallSourceKind.packageManager) {
      continue;
    }
    final manager = source.manager;
    if (!kPackageManagers.contains(manager) || source.packageId.isEmpty) {
      continue;
    }
    final key = '$manager|${source.packageId}';
    final builder = merged.putIfAbsent(
      key,
      () => _ChannelBuilder(
        id: manager,
        label: source.label,
        description: source.description,
      ),
    );
    final platforms = source.platforms.isEmpty
        ? const <String>['windows', 'macos', 'linux']
        : source.platforms;
    for (final platform in platforms) {
      final legacy = AppPlatforms.keyForWire(platform);
      if (legacy == null) {
        continue;
      }
      builder.commands[legacy] = _commandFor(
        manager,
        source.packageId,
        platform,
      );
    }
  }
  for (final builder in merged.values) {
    if (builder.commands.isEmpty) {
      continue;
    }
    channels.add(
      AppInstallChannel(
        id: builder.id,
        label: builder.label.isEmpty ? '${builder.id} 安装' : builder.label,
        description: builder.description,
        commands: builder.commands,
      ),
    );
  }
  for (final channel
      in contract?.installChannels ?? const <AppInstallChannel>[])
    if (!definition.resolvedInstallSources.any(
      (source) =>
          source.kind == AppInstallSourceKind.packageManager &&
          source.manager == channel.id,
    )) {
      channels.add(channel);
    }
  final bundledAgentPaths = <String>[
    for (final agent in definition.effectiveAgents)
      if (agent.install == AppAgentInstall.bundled) ...agent.bundledPaths,
  ];
  return ManagedApp(
    id: definition.id,
    name: definition.name,
    description: definition.description,
    kind: definition.kind,
    platforms: platforms,
    pathCommand: pathCommand,
    processName: processName,
    invokes: contract?.invokes ?? const <AppInvokeSpec>[],
    installChannels: channels,
    bundledAgentPaths: bundledAgentPaths,
    launchable: definition.launchable,
    managedInstall: definition.managedInstall,
  );
}

AppRuntimeContract? runtimeContractFor(String appId) {
  final id = appId.trim();
  if (id.isEmpty) {
    return null;
  }
  for (final contract in kAppRuntimeContracts) {
    if (contract.id == id) {
      return contract;
    }
  }
  return null;
}

class _ChannelBuilder {
  _ChannelBuilder({
    required this.id,
    required this.label,
    required this.description,
  });

  final String id;
  final String label;
  final String description;
  final Map<String, List<String>> commands = <String, List<String>>{};
}

List<String> _commandFor(String channel, String packageId, String platform) =>
    AppPackageCommands.install(channel, packageId, platform);

/// 系统包安装渠道的命令拼装。
///
/// 只接受定义里声明的 winget / brew / npm 渠道，命令完全由代码拼装，
/// 不接受外部传入任意 argv。主终端展示确认命令与分身执行共用这一份，
/// 避免两端各写一套导致「看到的命令」和「实际执行的命令」不一致。
abstract final class AppPackageCommands {
  const AppPackageCommands._();

  /// 支持的渠道 id。
  static const Set<String> channels = kPackageManagers;

  static List<String> install(
    String channel,
    String packageId,
    String platform,
  ) {
    final id = packageId.trim();
    if (id.isEmpty) {
      return const <String>[];
    }
    switch (channel) {
      case 'winget':
        return <String>[
          'winget',
          'install',
          '--id',
          id,
          '-e',
          '--source',
          'winget',
          '--accept-source-agreements',
          '--accept-package-agreements',
          '--silent',
        ];
      case 'brew':
        return <String>['brew', 'install', id];
      case 'npm':
        return <String>[
          normalizeAppPlatform(platform) == 'windows' ? 'npm.cmd' : 'npm',
          'install',
          '-g',
          id,
        ];
      default:
        return const <String>[];
    }
  }

  static List<String> upgrade(
    String channel,
    String packageId,
    String platform,
  ) {
    final id = packageId.trim();
    if (id.isEmpty) {
      return const <String>[];
    }
    switch (channel) {
      case 'winget':
        return <String>[
          'winget',
          'upgrade',
          '--id',
          id,
          '-e',
          '--source',
          'winget',
          '--accept-source-agreements',
          '--accept-package-agreements',
          '--silent',
        ];
      case 'brew':
        return <String>['brew', 'upgrade', id];
      case 'npm':
        return <String>[
          normalizeAppPlatform(platform) == 'windows' ? 'npm.cmd' : 'npm',
          'install',
          '-g',
          '$id@latest',
        ];
      default:
        return const <String>[];
    }
  }

  static List<String> uninstall(
    String channel,
    String packageId,
    String platform,
  ) {
    final id = packageId.trim();
    if (id.isEmpty) {
      return const <String>[];
    }
    switch (channel) {
      case 'winget':
        return <String>[
          'winget',
          'uninstall',
          '--id',
          id,
          '-e',
          '--source',
          'winget',
          '--accept-source-agreements',
          '--silent',
        ];
      case 'brew':
        return <String>['brew', 'uninstall', id];
      case 'npm':
        return <String>[
          normalizeAppPlatform(platform) == 'windows' ? 'npm.cmd' : 'npm',
          'uninstall',
          '-g',
          id,
        ];
      default:
        return const <String>[];
    }
  }

  /// 确认弹窗展示用的完整命令文本。
  static String text(List<String> argv) => argv.join(' ');
}
