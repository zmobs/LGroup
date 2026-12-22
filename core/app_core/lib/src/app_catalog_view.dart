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
  final contract = runtimeContractFor(
    definition.capabilityPack.isEmpty
        ? definition.id
        : definition.capabilityPack,
  );
  final platforms = <String, AppPlatformSpec>{};
  for (final entry in definition.detect.entries) {
    final legacy = AppPlatforms.keyForWire(entry.key);
    if (legacy == null) {
      continue;
    }
    platforms[legacy] = AppPlatformSpec(
      detectPaths: entry.value.paths,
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
  for (final ref in definition.installChannels) {
    final key = '${ref.channel}|${ref.packageId}';
    final builder = merged.putIfAbsent(
      key,
      () => _ChannelBuilder(
        id: ref.channel,
        label: ref.label,
        description: ref.description,
      ),
    );
    final platforms = ref.platforms.isEmpty
        ? const <String>['windows', 'macos', 'linux']
        : ref.platforms;
    for (final platform in platforms) {
      final legacy = AppPlatforms.keyForWire(platform);
      if (legacy == null) {
        continue;
      }
      builder.commands[legacy] = _commandFor(
        ref.channel,
        ref.packageId,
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
    if (!definition.installChannels.any((ref) => ref.channel == channel.id)) {
      channels.add(channel);
    }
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

List<String> _commandFor(String channel, String packageId, String platform) {
  switch (channel) {
    case 'winget':
      return <String>[
        'winget',
        'install',
        '--id',
        packageId,
        '-e',
        '--source',
        'winget',
        '--accept-source-agreements',
        '--accept-package-agreements',
        '--silent',
      ];
    case 'brew':
      return <String>['brew', 'install', packageId];
    case 'npm':
      return <String>[
        platform == 'windows' ? 'npm.cmd' : 'npm',
        'install',
        '-g',
        packageId,
      ];
    default:
      return const <String>[];
  }
}
