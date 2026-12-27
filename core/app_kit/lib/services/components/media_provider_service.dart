import '../plugins/plugin_action.dart';
import '../plugins/plugin_capability_providers.dart';
import '../plugins/plugin_catalog_service.dart';

/// 进程级媒体能力提供者注册表：发现插件提供者并复用有状态脚本运行时。
final PluginCapabilityProviderRegistry kMediaProviderRegistry =
    PluginCapabilityProviderRegistry(
      entries: () => PluginCatalogService.instance.entries,
    );

/// 调用 `media.*` 时可供用户选择的一个提供者。
final class MediaProviderOption {
  const MediaProviderOption({
    required this.id,
    required this.name,
    required this.pluginId,
    required this.builtin,
  });

  final String id;
  final String name;

  /// 提供者插件 id；宿主内置 ffmpeg 组件提供者为空。
  final String pluginId;

  /// 是否为宿主内置 ffmpeg 组件提供者。
  final bool builtin;
}

/// 多个媒体提供者时的选择界面。
abstract interface class MediaProviderChooser {
  /// 返回选中的 [MediaProviderOption.id]；取消返回 null。
  Future<String?> choose({
    required String actionId,
    required String callerPluginId,
    required List<MediaProviderOption> providers,
  });
}

/// 媒体提供者选择界面的全局注册点，由桌面入口在启动时注入。
final class MediaProviderChoice {
  const MediaProviderChoice._();

  static MediaProviderChooser? chooser;
}

/// 一次媒体提供者选择的结果。
final class MediaProviderPick {
  const MediaProviderPick._({
    this.provider,
    this.builtin = false,
    this.cancelled = false,
    this.failure,
  });

  const MediaProviderPick.builtin() : this._(builtin: true);

  const MediaProviderPick.plugin(PluginCapabilityProvider provider)
    : this._(provider: provider);

  const MediaProviderPick.cancelled() : this._(cancelled: true);

  const MediaProviderPick.failure(PluginActionResult failure)
    : this._(failure: failure);

  /// 选中的插件提供者；选择内置提供者或取消/失败时为空。
  final PluginCapabilityProvider? provider;

  /// 是否使用宿主内置 ffmpeg 组件提供者。
  final bool builtin;

  /// 用户是否取消了选择。
  final bool cancelled;

  /// 选择阶段直接返回的失败结果。
  final PluginActionResult? failure;
}

/// 解析一次媒体动作该由哪个提供者执行。
///
/// 没有插件提供者时直接用内置 ffmpeg 组件；有插件提供者时把插件与内置组件
/// 一起交给用户选择（多于一个选项）。
Future<MediaProviderPick> pickMediaProvider({
  required String actionId,
  required PluginInvocationContext context,
  MediaProviderChooser? chooser,
  List<PluginCapabilityProvider> Function(
    String actionId,
    String callerPluginId,
  )?
  providerSource,
}) async {
  final providers =
      providerSource?.call(actionId, context.pluginId) ??
      kMediaProviderRegistry.providersFor(
        actionId,
        excludePluginId: context.pluginId,
      );
  if (providers.isEmpty) {
    return const MediaProviderPick.builtin();
  }
  final options = <MediaProviderOption>[
    for (final provider in providers)
      MediaProviderOption(
        id: 'plugin:${provider.pluginId}',
        name: provider.name,
        pluginId: provider.pluginId,
        builtin: false,
      ),
    const MediaProviderOption(
      id: 'builtin',
      name: '内置 ffmpeg 组件',
      pluginId: '',
      builtin: true,
    ),
  ];
  String? selectedId;
  if (options.length == 1) {
    selectedId = options.single.id;
  } else {
    final activeChooser = chooser ?? MediaProviderChoice.chooser;
    if (activeChooser == null) {
      return const MediaProviderPick.failure(
        PluginActionResult.failure(
          '有多个媒体提供者，但选择界面尚未就绪',
          code: 'provider_choice_unavailable',
        ),
      );
    }
    selectedId = await activeChooser.choose(
      actionId: actionId,
      callerPluginId: context.pluginId,
      providers: options,
    );
    if (selectedId == null) {
      return const MediaProviderPick.cancelled();
    }
  }
  var selectedBuiltin = false;
  String? selectedPluginId;
  for (final option in options) {
    if (option.id != selectedId) {
      continue;
    }
    selectedBuiltin = option.builtin;
    selectedPluginId = option.pluginId;
    break;
  }
  if (selectedBuiltin) {
    return const MediaProviderPick.builtin();
  }
  if (selectedPluginId != null) {
    for (final provider in providers) {
      if (provider.pluginId == selectedPluginId) {
        return MediaProviderPick.plugin(provider);
      }
    }
  }
  return const MediaProviderPick.failure(
    PluginActionResult.failure('选择的媒体提供者已不可用', code: 'provider_unavailable'),
  );
}

/// 调用插件媒体提供者；测试可注入 [invoker] 跳过真实 QuickJS。
Future<PluginActionResult> invokeMediaProvider({
  required PluginCapabilityProvider provider,
  required String actionId,
  required Map<String, Object?> params,
  required PluginInvocationContext context,
  Future<PluginActionResult> Function(
    PluginCapabilityProvider provider,
    String actionId,
    Map<String, Object?> params,
  )?
  invoker,
}) async {
  try {
    final result = invoker != null
        ? await invoker(provider, actionId, params)
        : await kMediaProviderRegistry.invoke(
            provider,
            actionId,
            params,
            dataDirectory: context.dataDirectory,
            reporter: context.reporter,
            events: context.events,
          );
    if (!result.ok) {
      return result;
    }
    final state = <String, Object?>{
      ...result.state,
      'provider': provider.pluginId,
    };
    return PluginActionResult(
      ok: true,
      state: state,
      form: result.form,
      toast: result.toast,
      close: result.close,
      rerender: result.rerender,
      code: result.code,
      message: result.message,
    );
  } catch (error) {
    return PluginActionResult.failure(
      '提供者「${provider.name}」执行 $actionId 失败：$error',
      code: 'provider_failed',
    );
  }
}

/// 转码 job → 启动它的插件提供者 id；status/cancel 按 job 回到同一提供者。
abstract final class MediaTranscodeProviderBindings {
  static final Map<String, String> _byJobId = <String, String>{};

  static void bind(String jobId, String providerPluginId) {
    if (jobId.trim().isEmpty || providerPluginId.trim().isEmpty) {
      return;
    }
    _byJobId[jobId] = providerPluginId;
  }

  static String? providerPluginIdOf(String jobId) => _byJobId[jobId];

  static void clear() => _byJobId.clear();
}
