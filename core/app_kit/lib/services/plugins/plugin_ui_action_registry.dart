import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:lgroup_builtin_core/builtin_core.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:file_picker/file_picker.dart';

import '../../core/app_info.dart';
import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';
import '../../core/formatters.dart';
import '../../data/network_ip_repository.dart';
import '../../models/motto_style.dart';
import '../../models/web_bookmark.dart';
import '../network_info_service.dart';
import '../calendar/calendar_action_handlers.dart';
import '../components/browser_action_handlers.dart';
import '../components/browser_automation_handlers.dart';
import '../components/browser_cef_action_handlers.dart';
import '../components/media_action_handlers.dart';
import 'app_trace_actions.dart';
import 'audio_playback_actions.dart';
import 'audio_sequence_actions.dart';
import 'bookmark_service.dart';
import 'cleaner_actions.dart';
import 'files_data_actions.dart';
import 'gsm_actions.dart';
import 'hosts_actions.dart';
import 'input_audio_actions.dart';
import 'js_console_actions.dart';
import 'library_actions.dart';
import 'motto_card_status.dart';
import 'motto_service.dart';
import 'native_plugin_actions.dart';
import 'opencode_quota_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import 'server_manager_actions.dart';
import 'sqlite_actions.dart';
import 'startup_actions.dart';
import 'system_info_service.dart';
import 'vault_actions.dart';

export 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart'
    show PluginActionHandler, PluginInvocationContext;

/// 宿主动作注册表：按 id 找实现，并给某个插件绑定一个 dispatcher。
///
/// 只接受已注册动作；未注册直接返回失败，不让异常冒到界面。
void _writePluginEngineLog(
  String level,
  String tag,
  String message,
  Object? error,
  StackTrace? stackTrace,
) {
  switch (level) {
    case 'DEBUG':
      AppLogger.instance.debug(tag, message);
    case 'INFO':
      AppLogger.instance.info(tag, message);
    case 'WARN':
      AppLogger.instance.warn(
        tag,
        message,
        error: error,
        stackTrace: stackTrace,
      );
    case 'ERROR':
      AppLogger.instance.error(
        tag,
        message,
        error: error,
        stackTrace: stackTrace,
      );
  }
}

final class PluginUiActionRegistry implements PluginHostActionRegistry {
  PluginUiActionRegistry({
    Iterable<PluginActionHandler> handlers = const [],
    PluginHostEligibility? eligibility,
  }) : // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals
       _eligibility = eligibility {
    for (final handler in handlers) {
      register(handler);
    }
    PluginHostActionRegistry.defaultRegistry = this;
    PluginEngineInfo.appVersion = AppInfo.version;
    PluginEngineLog.sink = _writePluginEngineLog;
  }

  static final PluginUiActionRegistry instance =
      PluginUiActionRegistry.builtin();

  factory PluginUiActionRegistry.builtin() {
    return PluginUiActionRegistry(
      handlers: <PluginActionHandler>[
        MottoLoadHandler(),
        MottoSaveHandler(),
        MottoStatusHandler(),
        OpenCodeQuotaLoadHandler(),
        OpenCodeQuotaSaveHandler(),
        SystemInfoLoadHandler(),
        SystemInfoSaveHandler(),
        QrGenerateHandler(),
        QrSaveHandler(),
        NetworkPublicIpHandler(),
        NetworkLoadHandler(),
        NetworkClearHistoryHandler(),
        CalendarDatasetFetchHandler(),
        CalendarWorkdayActionHandler(),
        BookmarkLoadHandler(),
        BookmarkSaveHandler(),
        BookmarkDeleteHandler(),
        BookmarkOpenHandler(),
        BookmarkSelectHandler(),
        BookmarkResetHandler(),
        OpenCodeToolLoadHandler(),
        AppTracesLoadHandler(),
        AppTracesSaveSettingsHandler(),
        AppTracesScanHandler(),
        AppTracesCleanHandler(),
        AppTracesKillProcessesHandler(),
        AppTracesReinstallHandler(),
        StartupLoadHandler(),
        StartupSetEnabledHandler(),
        StartupDeleteHandler(),
        StartupAddHandler(),
        StartupCopyCommandHandler(),
        StartupExportHandler(),
        InputKeyboardStartHandler(),
        InputKeyboardStopHandler(),
        InputKeyboardDiagnosticsHandler(),
        AudioSynthStartHandler(),
        AudioSynthStopHandler(),
        AudioSynthNoteOnHandler(),
        AudioSynthNoteOffHandler(),
        AudioSynthSetInstrumentHandler(),
        AudioSynthSetVolumeHandler(),
        AudioSequencePlayHandler(),
        AudioSequenceStopHandler(),
        AudioSequenceStatusHandler(),
        NativeStartHandler(),
        NativeCallHandler(),
        NativeStopHandler(),
        NativeStatusHandler(),
        CleanerScanHandler(),
        CleanerCleanHandler(),
        HostsLoadHandler(),
        HostsSaveHandler(),
        HostsApplyHandler(),
        SqliteOpenHandler(),
        SqliteCloseHandler(),
        SqliteTablesHandler(),
        SqliteTableHandler(),
        SqlitePageHandler(),
        SqliteRowLoadHandler(),
        SqliteRowBlankHandler(),
        SqliteRowInsertHandler(),
        SqliteRowUpdateHandler(),
        SqliteRowDeleteHandler(),
        SqliteExecHandler(),
        JsConsoleLoadHandler(),
        JsConsoleSubmitHandler(),
        JsConsoleClearHandler(),
        JsConsoleResetHandler(),
        JsConsoleRecallHandler(),
        ...serverManagerActionHandlers(),
        ...gsmActionHandlers(),
        ...vaultActionHandlers(),
        ClipboardWriteHandler(),
        ...libraryActionHandlers(),
        ...filesDataActionHandlers(),
        ...audioPlaybackActionHandlers(),
        BrowserStatusHandler(),
        BrowserOpenHandler(),
        BrowserCloseHandler(),
        BrowserEvalHandler(),
        BrowserNavigateHandler(),
        BrowserHistoryHandler(),
        BrowserUrlHandler(),
        BrowserStateHandler(),
        BrowserUserAgentHandler(),
        BrowserCookiesHandler(),
        BrowserScreenshotHandler(),
        BrowserNetworkHandler(),
        BrowserCefStatusHandler(),
        BrowserCefInstallHandler(),
        BrowserSessionOpenHandler(),
        BrowserSessionCloseHandler(),
        BrowserSessionListHandler(),
        BrowserPageGotoHandler(),
        BrowserPageEvaluateHandler(),
        BrowserPageWaitForHandler(),
        BrowserPageClickHandler(),
        BrowserPageFillHandler(),
        BrowserPageContentHandler(),
        BrowserPageScreenshotHandler(),
        BrowserPageCookiesHandler(),
        BrowserPageNetworkHandler(),
        MediaFfmpegStatusHandler(),
        MediaFfmpegInstallHandler(),
        MediaProbeHandler(),
        MediaTranscodeStartHandler(),
        MediaTranscodeStatusHandler(),
        MediaTranscodeCancelHandler(),
        UiPickFileHandler(),
        UiSaveFileHandler(),
      ],
    );
  }

  final Map<String, PluginActionHandler> _handlers =
      <String, PluginActionHandler>{};
  final PluginHostEligibility? _eligibility;

  PluginHostEligibility get hostEligibility =>
      _eligibility ?? PluginHostEligibility.current;

  /// `ui.close` 由页面宿主内建，不需要注册表实现。
  static const String closeActionId = 'ui.close';

  /// `ui.cancel` 由页面控制器内建：取消同名/同参数的在途动作。
  static const String cancelActionId = 'ui.cancel';

  /// `ui.set_form` 由页面控制器内建：把字段写进 `form`（按钮打开弹窗等）。
  static const String setFormActionId = 'ui.set_form';

  /// `ui.set_busy` 由页面控制器内建：切换页面手动忙碌态（`ui.busy`）。
  static const String setBusyActionId = 'ui.set_busy';

  /// 页面控制器内建：重跑 `onLoad` / `pluginUi.render`。
  static const String reloadActionId = pluginReloadActionId;

  /// `ui.navigate` / `ui.back` 由脚本 UI 页面会话内建（页面栈）。
  static const String navigateActionId = 'ui.navigate';
  static const String backActionId = 'ui.back';

  @override
  bool supports(String actionId) =>
      actionId == closeActionId ||
      actionId == cancelActionId ||
      actionId == setFormActionId ||
      actionId == setBusyActionId ||
      actionId == reloadActionId ||
      actionId == navigateActionId ||
      actionId == backActionId ||
      _handlers.containsKey(actionId);

  /// 已注册的宿主动作 id（不含 `ui.close` / `ui.cancel` / `ui.set_form` /
  /// `ui.set_busy`）。
  Iterable<String> get actionIds => _handlers.keys;

  void register(PluginActionHandler handler) {
    if (_handlers.containsKey(handler.id)) {
      throw StateError('插件动作重复注册：${handler.id}');
    }
    _handlers[handler.id] = handler;
  }

  @override
  PluginActionDispatcher dispatcherFor({
    required String pluginId,
    required Directory dataDirectory,
    PluginCleanupSpec? cleanup,
    Set<String> permissions = const <String>{},
    PluginPrincipal? principal,
    PluginExposure exposure = PluginExposure.ui,
    PluginSessionStore? sessions,
    PluginEventBus? events,
    PluginManifest? manifest,
  }) {
    // 生产入口由 PluginHostEntry 传入 principal；直接构造（测试 / 内置页面）
    // 时按保留命名空间回退，保证没有安装上下文的调用方不被误判为官方。
    final resolvedPrincipal =
        principal ??
        PluginPrincipal(
          pluginId: pluginId,
          trust: isReservedPluginId(pluginId)
              ? PluginTrust.market
              : PluginTrust.local,
          publisherId: pluginPublisherIdOf(pluginId),
          capabilities: permissions,
        );
    return _BoundPluginDispatcher(
      registry: this,
      context: PluginInvocationContext(
        pluginId: pluginId,
        dataDirectory: dataDirectory,
        cleanup: cleanup,
        permissions: permissions,
        principal: resolvedPrincipal,
        exposure: exposure,
        sessions: sessions ?? PluginSessionStore(),
        events: events ?? PluginEventBus.instance,
        manifest: manifest,
      ),
    );
  }

  Future<PluginActionResult> _dispatch(
    PluginInvocationContext context,
    String action,
    Map<String, Object?> params,
  ) async {
    final eligibility = hostEligibility;
    if (!eligibility.allowed) {
      AppLogger.instance.warn(
        'PluginAction',
        '插件 ${context.pluginId} 调用 $action 被拒绝：${eligibility.describe}',
      );
      return PluginActionResult.failure(
        eligibility.message,
        code: 'host_unsupported',
      );
    }
    final handler = _handlers[action];
    if (handler == null) {
      return PluginActionResult.failure(
        '插件调用了未注册的动作「$action」',
        code: 'action_unknown',
      );
    }
    final decision = evaluatePluginActionAccess(
      access: _accessFor(action),
      principal: context.principal,
      exposure: context.exposure,
      requiredPermissions: permissionsFor(action),
      declaredPermissions: context.permissions,
      actionId: action,
    );
    if (!decision.allowed) {
      AppLogger.instance.warn(
        'PluginAction',
        '插件 ${context.pluginId} 从 ${context.exposure.name} 入口调用 $action '
            '被拒绝：${decision.code}',
      );
      return PluginActionResult.failure(decision.message, code: decision.code);
    }
    try {
      return await handler.invoke(context, params);
    } catch (error) {
      return PluginActionResult.failure(
        '动作「$action」执行失败：$error',
        code: 'action_failed',
      );
    }
  }

  /// 动作声明的 manifest 权限；Host API spec 优先，未登记时回退到 handler。
  @override
  Set<String> permissionsFor(String action) {
    final spec = pluginHostActionById(action);
    if (spec != null) {
      return spec.permissions;
    }
    return switch (_handlers[action]) {
      PluginActionPermissionAware(requiredPermissions: final required) =>
        required,
      _ => const <String>{},
    };
  }

  /// 动作的调用方策略：handler 显式覆盖优先，其次 Host API spec。
  PluginActionAccess _accessFor(String action) {
    final handler = _handlers[action];
    if (handler is PluginActionPolicyAware) {
      return handler.access;
    }
    return pluginHostActionById(action)?.access ?? const PluginActionAccess();
  }

  /// 宿主动作可选声明的超时；没有声明时返回 null（页面用默认超时）。
  Duration? timeoutFor(String action) {
    final handler = _handlers[action];
    if (handler is PluginActionTimeoutAware) {
      return (handler as PluginActionTimeoutAware).timeout;
    }
    return null;
  }
}

final class _BoundPluginDispatcher
    implements
        DisposablePluginActionDispatcher,
        PluginActionTimeoutProvider,
        PluginStateChannelProvider {
  const _BoundPluginDispatcher({required this.registry, required this.context});

  final PluginUiActionRegistry registry;
  final PluginInvocationContext context;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) {
    return registry._dispatch(context.withReporter(reporter), action, params);
  }

  @override
  Duration? timeoutFor(String action) => registry.timeoutFor(action);

  @override
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  }) {
    if (pluginId != context.pluginId) {
      return null;
    }
    final value = context.findSession(sessionId)?.value;
    if (value is PluginStateChannelSource) {
      return value.channel(field);
    }
    return null;
  }

  @override
  void dispose() {
    final store = context.sessions;
    if (store != null && !store.isDisposed) {
      unawaited(store.closeAll(context.pluginId));
    }
  }
}

/// 写入文本到系统剪贴板（通用宿主动作，需要 `clipboard` 权限）。
final class ClipboardWriteHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  const ClipboardWriteHandler();

  @override
  String get id => 'clipboard.write';

  @override
  Set<String> get requiredPermissions => const <String>{'clipboard'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final text = '${params['text'] ?? ''}';
    await Clipboard.setData(ClipboardData(text: text));
    return const PluginActionResult(
      state: <String, Object?>{'copied': true},
      toast: '已复制',
    );
  }
}

/// 座右铭的读取动作。放在这里而不是单独文件，避免 S3 多一层目录。
final class MottoLoadHandler implements PluginActionHandler {
  @override
  String get id => 'motto.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = MottoService.instance;
    await service.load();
    return PluginActionResult(
      form: <String, Object?>{
        'mottos': service.mottos,
        'intervalSeconds': service.intervalSeconds,
        'fontFamily': service.style.fontFamily ?? '',
        'fontSize': service.style.fontSize,
      },
    );
  }
}

/// 座右铭卡片的轮播状态动作：返回 `state.motto.*` 给包内 `card.json`。
///
/// 旧版市场包走宿主的兜底调度器，插件自带卡片时由本动作提供同一份数据。
final class MottoStatusHandler implements PluginActionHandler {
  MottoStatusHandler({MottoService? service, DateTime Function()? now})
    : _service = service ?? MottoService.instance,
      _status = MottoCardStatus(now: now);

  final MottoService _service;
  final MottoCardStatus _status;

  @override
  String get id => 'motto.status';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    return PluginActionResult(state: await _status.capture(_service));
  }
}

/// 座右铭的保存动作；复用现有 [MottoService] 的校验与持久化。
final class MottoSaveHandler implements PluginActionHandler {
  @override
  String get id => 'motto.save';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawMottos = params['mottos'];
    final mottos = rawMottos is List
        ? rawMottos.whereType<String>().toList(growable: false)
        : const <String>[];
    final rawInterval = params['intervalSeconds'];
    final interval = rawInterval is num
        ? rawInterval.toInt()
        : MottoService.defaultIntervalSeconds;
    final rawFamily = params['fontFamily'];
    final family = rawFamily is String && rawFamily.trim().isNotEmpty
        ? rawFamily.trim()
        : null;
    final rawSize = params['fontSize'];
    final size = rawSize is num
        ? MottoStyle.normalizeFontSize(rawSize)
        : MottoStyle.defaultFontSize;

    await MottoService.instance.save(
      mottos,
      style: MottoStyle(fontFamily: family, fontSize: size),
      intervalSeconds: interval,
    );
    return const PluginActionResult(toast: '已保存', close: true);
  }
}

/// OpenCode 额度的配置读取。
final class OpenCodeQuotaLoadHandler implements PluginActionHandler {
  @override
  String get id => 'opencode_quota.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = OpencodeQuotaService.instance;
    await service.loadConfig();
    return PluginActionResult(
      form: <String, Object?>{
        'apiKey': service.apiKey,
        'hasApiKey': service.hasApiKey,
      },
    );
  }
}

/// OpenCode 额度的配置保存；保存非空 Key 后会顺带查询一次额度。
final class OpenCodeQuotaSaveHandler implements PluginActionHandler {
  @override
  String get id => 'opencode_quota.save';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['apiKey'];
    final key = raw is String ? raw.trim() : '';
    final service = OpencodeQuotaService.instance;
    await service.saveApiKey(key);
    final failure = service.error;
    if (key.isNotEmpty && failure != null) {
      return PluginActionResult(
        ok: false,
        code: 'query_failed',
        message: 'Key 已保存，但查询失败：$failure',
        form: <String, Object?>{'hasApiKey': service.hasApiKey},
      );
    }
    final close = params['close'] == true;
    return PluginActionResult(
      toast: '已保存',
      close: close,
      form: <String, Object?>{'hasApiKey': service.hasApiKey},
    );
  }
}

/// 系统信息刷新间隔的读取。
final class SystemInfoLoadHandler implements PluginActionHandler {
  @override
  String get id => 'system_info.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = SystemInfoService.instance;
    await service.load();
    return PluginActionResult(
      form: <String, Object?>{'intervalSeconds': service.intervalSeconds},
    );
  }
}

/// 系统信息刷新间隔的保存；范围由服务归一化到 1~60 秒。
final class SystemInfoSaveHandler implements PluginActionHandler {
  @override
  String get id => 'system_info.save';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['intervalSeconds'];
    final seconds = raw is num
        ? raw.round()
        : SystemInfoService.defaultIntervalSeconds;
    await SystemInfoService.instance.saveInterval(seconds);
    return const PluginActionResult(toast: '已保存', close: true);
  }
}

/// 二维码生成：返回 data URL，声明式页面的 image 组件直接绑定展示。
final class QrGenerateHandler implements PluginActionHandler {
  static const int maxTextRunes = 256;

  @override
  String get id => 'qr.generate';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['text'];
    final text = raw is String ? raw.trim() : '';
    if (text.isEmpty) {
      return const PluginActionResult.failure(
        '请输入要生成二维码的文本',
        code: 'empty_text',
      );
    }
    if (text.runes.length > maxTextRunes) {
      return const PluginActionResult.failure(
        '文本最多 $maxTextRunes 个字符',
        code: 'text_too_long',
      );
    }
    try {
      final bytes = _render(text);
      return PluginActionResult(
        state: <String, Object?>{
          'qrImage': 'data:image/png;base64,${base64Encode(bytes)}',
          'qrText': text,
        },
      );
    } catch (error) {
      return PluginActionResult.failure('生成二维码失败：$error', code: 'qr_failed');
    }
  }

  static List<int> _render(String text) {
    return generateQrPng(text, size: 768, ecc: QrEcc.medium).bytes;
  }
}

/// 二维码保存：弹出本机保存对话框后把当前文本重新渲染成 PNG 落盘。
final class QrSaveHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'qr.save';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final raw = params['text'];
    final text = raw is String ? raw.trim() : '';
    if (text.isEmpty) {
      return const PluginActionResult.failure('请先生成二维码', code: 'empty_text');
    }
    if (text.runes.length > QrGenerateHandler.maxTextRunes) {
      return const PluginActionResult.failure(
        '文本最多 ${QrGenerateHandler.maxTextRunes} 个字符',
        code: 'text_too_long',
      );
    }
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: '保存二维码图片',
        fileName: 'qrcode_${DateTime.now().millisecondsSinceEpoch}.png',
        type: FileType.custom,
        allowedExtensions: const ['png'],
      );
      if (path == null || path.isEmpty) {
        return const PluginActionResult();
      }
      final bytes = QrGenerateHandler._render(text);
      await writeBytesAtomically(File(path), bytes);
      return PluginActionResult(toast: '二维码已保存到 $path');
    } catch (error) {
      return PluginActionResult.failure(
        '保存二维码失败：$error',
        code: 'qr_save_failed',
      );
    }
  }
}

/// 本机 IP 动作的插件页实现；与分身/机器人侧的 `network.public_ip` 同义。
final class NetworkPublicIpHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'network.public_ip';

  @override
  Set<String> get requiredPermissions => const <String>{'network'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = NetworkInfoService();
    final addresses = <Map<String, String>>[];
    try {
      for (final item in await service.loadLocalAddresses()) {
        addresses.add(<String, String>{
          'interface': item.interfaceName,
          'address': item.address,
          'type': item.typeLabel,
        });
      }
    } catch (error) {
      AppLogger.instance.warn('Plugin', '读取本机网卡地址失败：$error');
    }
    try {
      final info = await service.fetchPublicIp();
      return PluginActionResult(
        state: <String, Object?>{
          'publicIp': info.ip,
          if (info.location != null && info.location!.isNotEmpty)
            'location': info.location,
          if (info.isp != null && info.isp!.isNotEmpty) 'isp': info.isp,
          'source': info.source,
          'localAddresses': addresses,
        },
      );
    } on NetworkInfoException catch (error) {
      return PluginActionResult(
        ok: false,
        code: 'unreachable',
        message: error.message,
        state: <String, Object?>{'localAddresses': addresses},
      );
    }
  }
}

/// 本机 IP 声明式页面的加载动作：公网出口、局域网地址与历史记录一次取回。
final class NetworkLoadHandler
    implements PluginActionHandler, PluginActionPermissionAware {
  @override
  String get id => 'network.load';

  @override
  Set<String> get requiredPermissions => const <String>{'network'};

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = NetworkInfoService();
    final repository = NetworkIpRepository(
      dataDirectory: context.dataDirectory,
    );
    try {
      var publicIp = '';
      var publicSummary = '';
      var publicSource = '';
      var publicError = '';
      try {
        final info = await service.fetchPublicIp();
        publicIp = info.ip;
        publicSummary = info.summary;
        publicSource = info.source;
        await repository.record(
          ip: info.ip,
          location: info.location,
          isp: info.isp,
          source: info.source,
        );
      } catch (error) {
        publicError = '$error';
      }

      var localError = '';
      var addresses = const <LocalNetworkAddress>[];
      try {
        addresses = await service.loadLocalAddresses();
      } catch (error) {
        localError = '读取网卡信息失败：$error';
      }

      final records = await repository.list();
      return PluginActionResult(
        state: <String, Object?>{
          'publicIp': publicIp,
          'publicSummary': publicSummary,
          'publicSource': publicSource.isEmpty ? '' : '数据来源：$publicSource',
          'publicError': publicError,
          'hasPublic': publicIp.isNotEmpty,
          'localError': localError,
          'local': <Map<String, Object?>>[
            for (final address in addresses)
              <String, Object?>{
                'name': address.interfaceName,
                'address': address.address,
                'type': address.typeLabel,
                'loopback': address.isLoopback ? '回环' : '',
              },
          ],
          'localCount': addresses.length,
          'history': <Map<String, Object?>>[
            for (final record in records)
              <String, Object?>{
                'ip': record.ip,
                'summary': record.summary,
                'time': formatDateTime(record.recordedAt),
              },
          ],
          'historyCount': records.length,
        },
        toast: publicError.isEmpty ? '已刷新' : null,
      );
    } finally {
      service.dispose();
      await repository.close();
    }
  }
}

/// 清空本机保存的公网 IP 查看记录。
final class NetworkClearHistoryHandler implements PluginActionHandler {
  @override
  String get id => 'network.clear_history';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final repository = NetworkIpRepository(
      dataDirectory: context.dataDirectory,
    );
    try {
      await repository.clear();
    } finally {
      await repository.close();
    }
    return const PluginActionResult(
      state: <String, Object?>{'history': <Object?>[], 'historyCount': 0},
      toast: 'IP 记录已清空',
    );
  }
}

Future<BookmarkService> _loadBookmarkService(Directory dataDirectory) async {
  final service = BookmarkService.instance;
  await service.configure(dataDirectory);
  await service.load();
  return service;
}

Future<PluginActionResult> _bookmarkState(
  BookmarkService service, {
  String? toast,
}) async {
  final grouped = <String, List<WebBookmark>>{};
  final ungrouped = <WebBookmark>[];
  for (final bookmark in service.bookmarks) {
    if (bookmark.group.isEmpty) {
      ungrouped.add(bookmark);
    } else {
      grouped.putIfAbsent(bookmark.group, () => <WebBookmark>[]).add(bookmark);
    }
  }

  final rows = <Map<String, Object?>>[];
  var rowIndex = 0;
  Future<void> appendGroup(String label, List<WebBookmark> items) async {
    rows.add(<String, Object?>{
      'rowKey': 'group-$rowIndex',
      'isHeader': true,
      'hasIcon': false,
      'label': items.isEmpty ? label : '$label · ${items.length}',
      'id': '',
      'title': '',
      'url': '',
      'group': label,
    });
    rowIndex++;
    for (final bookmark in items) {
      final icon = await service.iconDataUrl(bookmark);
      rows.add(<String, Object?>{
        'rowKey': 'bookmark-${bookmark.id}',
        'isHeader': false,
        'hasIcon': icon != null,
        'icon': icon,
        'label': '',
        'id': bookmark.id,
        'title': bookmark.title,
        'url': bookmark.url,
        'group': bookmark.group,
      });
      rowIndex++;
    }
  }

  for (final entry in grouped.entries) {
    await appendGroup(entry.key, entry.value);
  }
  if (ungrouped.isNotEmpty) {
    await appendGroup('未分组', ungrouped);
  }

  return PluginActionResult(
    state: <String, Object?>{
      'bookmarks': <Map<String, Object?>>[
        for (final bookmark in service.bookmarks)
          <String, Object?>{
            'id': bookmark.id,
            'title': bookmark.title,
            'url': bookmark.url,
            'group': bookmark.group,
          },
      ],
      'rows': rows,
      'count': service.bookmarks.length,
      'groupCount': grouped.length + (ungrouped.isEmpty ? 0 : 1),
      'groupNames': service.groupNames,
      'empty': service.bookmarks.isEmpty,
    },
    toast: toast,
  );
}

const Map<String, Object?> _emptyBookmarkForm = <String, Object?>{
  'editOpen': false,
  'editId': '',
  'title': '',
  'url': '',
  'group': '',
};

/// 网址收藏声明式页面的加载动作。
final class BookmarkLoadHandler implements PluginActionHandler {
  @override
  String get id => 'web_bookmarks.load';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final service = await _loadBookmarkService(context.dataDirectory);
    final result = await _bookmarkState(service);
    return PluginActionResult(state: result.state, form: _emptyBookmarkForm);
  }
}

/// 新增或修改一条网址收藏；`id` 为空表示新增。
final class BookmarkSaveHandler
    implements PluginActionHandler, PluginActionTimeoutAware {
  @override
  String get id => 'web_bookmarks.save';

  /// 保存时可能顺手抓一次页面标题与图标；放宽到 30 秒，内部再按 12 秒截断。
  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawId = params['id'];
    final id = rawId is String ? rawId.trim() : '';
    final rawUrl = params['url'];
    final url = rawUrl is String ? rawUrl.trim() : '';
    final uri = normalizeWebUrl(url);
    if (uri == null) {
      return const PluginActionResult(
        ok: false,
        code: 'invalid_url',
        message: '请输入合法的 http/https 网址',
      );
    }
    final rawTitle = params['title'];
    final title = rawTitle is String ? rawTitle.trim() : '';
    final group = WebBookmark.sanitizeGroup(params['group']);
    final service = await _loadBookmarkService(context.dataDirectory);
    try {
      final current = <String, WebBookmark>{
        for (final bookmark in service.bookmarks) bookmark.id: bookmark,
      }[id];
      if (id.isNotEmpty && current == null) {
        return const PluginActionResult(
          ok: false,
          code: 'not_found',
          message: '要修改的网址收藏不存在',
        );
      }
      if (id.isEmpty &&
          service.bookmarks.length >= BookmarkService.maxBookmarks) {
        return PluginActionResult(
          ok: false,
          code: 'too_many',
          message: '最多保存 ${BookmarkService.maxBookmarks} 条网址收藏',
        );
      }
      final WebBookmark bookmark;
      if (id.isEmpty) {
        bookmark = WebBookmark(
          id: WebBookmark.newId(),
          title: title.isEmpty ? (uri.host.isEmpty ? url : uri.host) : title,
          url: url,
          group: group,
        );
      } else {
        final existing = current!;
        bookmark = existing.copyWith(
          title: title.isEmpty ? existing.host : title,
          url: url,
          group: group,
        );
      }
      final next = <WebBookmark>[];
      var replaced = false;
      for (final item in service.bookmarks) {
        if (item.id == bookmark.id) {
          next.add(bookmark);
          replaced = true;
        } else {
          next.add(item);
        }
      }
      if (!replaced) {
        next.add(bookmark);
      }
      await service.save(next);
      // 名称留空时用页面标题补全；图标也在这条链路里抓。超时就先不等，
      // 后台抓完的结果会在下一次刷新时出现。
      if (title.isEmpty) {
        try {
          await service.enrich(bookmark).timeout(const Duration(seconds: 12));
        } catch (_) {
          // 抓取失败不影响保存结果。
        }
      }
      final result = await _bookmarkState(
        service,
        toast: id.isEmpty ? '已添加' : '已保存',
      );
      return PluginActionResult(state: result.state, form: _emptyBookmarkForm);
    } catch (error) {
      return PluginActionResult(
        ok: false,
        code: 'save_failed',
        message: '保存失败：$error',
      );
    }
  }
}

/// 删除一条网址收藏。
final class BookmarkDeleteHandler implements PluginActionHandler {
  @override
  String get id => 'web_bookmarks.delete';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawId = params['id'];
    final id = rawId is String ? rawId.trim() : '';
    final service = await _loadBookmarkService(context.dataDirectory);
    WebBookmark? target;
    for (final bookmark in service.bookmarks) {
      if (bookmark.id == id) {
        target = bookmark;
        break;
      }
    }
    if (target == null) {
      return const PluginActionResult(
        ok: false,
        code: 'not_found',
        message: '这条网址收藏已经不存在',
      );
    }
    try {
      await service.save(<WebBookmark>[
        for (final bookmark in service.bookmarks)
          if (bookmark.id != id) bookmark,
      ]);
      final result = await _bookmarkState(
        service,
        toast: '已删除：${target.title}',
      );
      return PluginActionResult(state: result.state, form: _emptyBookmarkForm);
    } catch (error) {
      return PluginActionResult(
        ok: false,
        code: 'delete_failed',
        message: '删除失败：$error',
      );
    }
  }
}

/// 用系统默认浏览器打开一条网址收藏。
final class BookmarkOpenHandler implements PluginActionHandler {
  @override
  String get id => 'web_bookmarks.open';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawId = params['id'];
    final id = rawId is String ? rawId.trim() : '';
    final service = await _loadBookmarkService(context.dataDirectory);
    WebBookmark? target;
    for (final bookmark in service.bookmarks) {
      if (bookmark.id == id) {
        target = bookmark;
        break;
      }
    }
    if (target == null) {
      return const PluginActionResult(
        ok: false,
        code: 'not_found',
        message: '这条网址收藏已经不存在',
      );
    }
    final opened = await service.open(target);
    if (!opened) {
      return PluginActionResult(
        ok: false,
        code: 'open_failed',
        message: '无法打开网址：${target.url}',
      );
    }
    return PluginActionResult(toast: '已用浏览器打开：${target.title}');
  }
}

/// 把一条收藏载入编辑表单。
final class BookmarkSelectHandler implements PluginActionHandler {
  @override
  String get id => 'web_bookmarks.select';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawId = params['id'];
    final id = rawId is String ? rawId.trim() : '';
    final service = await _loadBookmarkService(context.dataDirectory);
    for (final bookmark in service.bookmarks) {
      if (bookmark.id != id) {
        continue;
      }
      return PluginActionResult(
        form: <String, Object?>{
          'editOpen': true,
          'editId': bookmark.id,
          'title': bookmark.title,
          'url': bookmark.url,
          'group': bookmark.group,
        },
      );
    }
    return const PluginActionResult(
      ok: false,
      code: 'not_found',
      message: '这条网址收藏已经不存在',
    );
  }
}

/// 清空新增/编辑表单。
final class BookmarkResetHandler implements PluginActionHandler {
  @override
  String get id => 'web_bookmarks.reset';

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    return const PluginActionResult(form: _emptyBookmarkForm);
  }
}

/// 一次文件选择/保存请求；从动作参数归一化而来，便于测试注入替身。
final class PluginFilePickRequest {
  const PluginFilePickRequest({
    required this.title,
    required this.extensions,
    required this.multiple,
    required this.directory,
    this.initialDirectory,
    this.suggestedName,
  });

  final String title;
  final List<String> extensions;
  final bool multiple;
  final bool directory;
  final String? initialDirectory;
  final String? suggestedName;
}

/// 弹出系统文件/目录选择器，返回用户选中的路径；取消返回空列表。
typedef PluginFilePickCallback = Future<List<String>> Function(
  PluginFilePickRequest request,
);

/// 弹出系统保存对话框，返回用户选中的目标路径；取消返回 null。
typedef PluginFileSaveCallback = Future<String?> Function(
  PluginFilePickRequest request,
);

String _fileDialogTitle(Map<String, Object?> params, String fallback) {
  final raw = params['title'];
  final text = raw is String ? raw.trim() : '';
  if (text.isEmpty) {
    return fallback;
  }
  return text.runes.length > 80
      ? String.fromCharCodes(text.runes.take(80))
      : text;
}

List<String> _fileDialogExtensions(Map<String, Object?> params) {
  final raw = params['extensions'];
  if (raw is! List) {
    return const <String>[];
  }
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) {
      continue;
    }
    var extension = item.trim().toLowerCase();
    if (extension.startsWith('.')) {
      extension = extension.substring(1);
    }
    if (extension.isEmpty || extension.length > 16) {
      continue;
    }
    if (!RegExp(r'^[a-z0-9]+$').hasMatch(extension)) {
      continue;
    }
    if (result.contains(extension)) {
      continue;
    }
    result.add(extension);
    if (result.length >= 24) {
      break;
    }
  }
  return result;
}

String? _fileDialogInitialDirectory(Map<String, Object?> params) {
  final raw = params['initialDirectory'];
  final text = raw is String ? raw.trim() : '';
  return text.isEmpty ? null : text;
}

PluginActionResult _filePickResult(List<String> rawPaths) {
  final paths = <String>[];
  for (final path in rawPaths) {
    if (path.trim().isEmpty) {
      continue;
    }
    paths.add(path);
    if (paths.length >= 200) {
      break;
    }
  }
  if (paths.isEmpty) {
    return const PluginActionResult(
      state: <String, Object?>{
        'pickedCancelled': true,
        'pickedPath': '',
        'pickedPaths': <String>[],
        'pickedName': '',
        'pickedCount': 0,
      },
    );
  }
  final first = paths.first;
  final segments = first.split(RegExp(r'[\\/]'));
  final name = segments.isEmpty ? first : segments.last;
  return PluginActionResult(
    state: <String, Object?>{
      'pickedCancelled': false,
      'pickedPath': first,
      'pickedPaths': paths,
      'pickedName': name,
      'pickedCount': paths.length,
    },
  );
}

Future<List<String>> _pickFilesWithFilePicker(
  PluginFilePickRequest request,
) async {
  final picker = FilePicker.platform;
  if (request.directory) {
    final path = await picker.getDirectoryPath(
      dialogTitle: request.title,
      initialDirectory: request.initialDirectory,
    );
    return path == null || path.isEmpty ? const <String>[] : <String>[path];
  }
  final custom = request.extensions.isNotEmpty;
  final result = await picker.pickFiles(
    dialogTitle: request.title,
    initialDirectory: request.initialDirectory,
    type: custom ? FileType.custom : FileType.any,
    allowedExtensions: custom ? request.extensions : null,
    allowMultiple: request.multiple,
  );
  if (result == null) {
    return const <String>[];
  }
  final paths = <String>[];
  for (final file in result.files) {
    final path = file.path;
    if (path != null && path.isNotEmpty) {
      paths.add(path);
    }
  }
  return paths;
}

Future<String?> _saveFileWithFilePicker(PluginFilePickRequest request) async {
  final custom = request.extensions.isNotEmpty;
  return FilePicker.platform.saveFile(
    dialogTitle: request.title,
    initialDirectory: request.initialDirectory,
    fileName: request.suggestedName,
    type: custom ? FileType.custom : FileType.any,
    allowedExtensions: custom ? request.extensions : null,
  );
}

/// `ui.pick_file`：弹出系统文件/目录选择器，把用户选中的路径写进 `state`。
///
/// 参数：`title`、`extensions`（如 `["db", "sqlite"]`）、`multiple`、
/// `directory`、`initialDirectory`。返回 `state`：
/// `pickedCancelled` / `pickedPath` / `pickedPaths` / `pickedName` / `pickedCount`。
/// 需要插件在 `manifest.permissions` 声明 `files`，且 `uses` 里列出本动作。
final class UiPickFileHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  UiPickFileHandler({PluginFilePickCallback? picker})
    : _picker = picker ?? _pickFilesWithFilePicker;

  @override
  String get id => 'ui.pick_file';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  /// 系统文件对话框需要等用户操作，放宽超时。
  @override
  Duration get timeout => const Duration(minutes: 10);

  final PluginFilePickCallback _picker;

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final request = PluginFilePickRequest(
      title: _fileDialogTitle(
        params,
        params['directory'] == true ? '选择文件夹' : '选择文件',
      ),
      extensions: _fileDialogExtensions(params),
      multiple: params['multiple'] == true,
      directory: params['directory'] == true,
      initialDirectory: _fileDialogInitialDirectory(params),
    );
    try {
      return _filePickResult(await _picker(request));
    } catch (error) {
      AppLogger.instance.warn('PluginAction', '文件选择失败：$error');
      return PluginActionResult.failure('选择文件失败：$error', code: 'pick_failed');
    }
  }
}

/// `ui.save_file`：弹出系统保存对话框，只返回目标路径，不写文件。
///
/// 参数：`title`、`fileName`、`extensions`、`initialDirectory`。返回 `state`
/// 与 `ui.pick_file` 同构（`pickedPath` 即目标路径）。
final class UiSaveFileHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  UiSaveFileHandler({PluginFileSaveCallback? saver})
    : _saver = saver ?? _saveFileWithFilePicker;

  @override
  String get id => 'ui.save_file';

  @override
  Set<String> get requiredPermissions => const <String>{'files'};

  @override
  Duration get timeout => const Duration(minutes: 10);

  final PluginFileSaveCallback _saver;

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final rawName = params['fileName'];
    final name = rawName is String ? rawName.trim() : '';
    final request = PluginFilePickRequest(
      title: _fileDialogTitle(params, '保存文件'),
      extensions: _fileDialogExtensions(params),
      multiple: false,
      directory: false,
      initialDirectory: _fileDialogInitialDirectory(params),
      suggestedName: name.isEmpty ? null : name,
    );
    try {
      final path = await _saver(request);
      return _filePickResult(
        path == null || path.isEmpty ? const <String>[] : <String>[path],
      );
    } catch (error) {
      AppLogger.instance.warn('PluginAction', '保存对话框打开失败：$error');
      return PluginActionResult.failure(
        '打开保存对话框失败：$error',
        code: 'save_dialog_failed',
      );
    }
  }
}
