import '../../core/app_logger.dart';
import 'app_manager_service.dart';

/// 进程启动的可注入入口；单测用它替身，不真的起外部程序。
typedef ProcessInvoker = AppProcessRunner;

/// 安装状态探测的可注入入口；单测用它替身，不真的扫磁盘。
typedef InstallProbe = Future<AppInstallStatus> Function(ManagedApp app);

/// 可执行文件定位的可注入入口；默认走 [AppManagerService.resolveExecutable]。
typedef ExecutableResolver = AppExecutableResolver;

/// 外部应用的受控调用服务（Flutter 侧薄包装）。
///
/// 参数校验、argv 渲染、进程执行与会话续接全部在纯 Dart 的 [AppInvoker] 里；
/// 这里只负责把 Flutter 的应用管理与运行选项接进去，保证无头 agent 与界面
/// 调用的是同一份执行规则，不再各写一套。
///
/// 与 [AppManagerService] 的安装管理分开：这里只调用已注册 [AppInvokeSpec]
/// 的动作，绝不安装、不下载、不执行模型现场生成的命令。
class AppInvocationService {
  AppInvocationService(
    AppManagerService apps, {
    ProcessInvoker? invoker,
    InstallProbe? probe,
    ExecutableResolver? resolver,
    Iterable<ManagedApp> Function()? catalogProvider,
  }) : _apps = apps,
       _probe = probe ?? apps.detect,
       _catalogProvider = catalogProvider ?? (() => const <ManagedApp>[]),
       _invoker = AppInvoker(
         resolver:
             resolver ??
             (app, {configuredPath}) => apps.resolveExecutable(
               app,
               configuredPath: configuredPath,
               forInvoke: true,
             ),
         runner: invoker,
         loadRuntimeOptions: apps.loadRuntimeOptions,
         saveRuntimeOptions: apps.saveRuntimeOptions,
         log: _log,
       );

  final AppManagerService _apps;
  final InstallProbe _probe;
  final Iterable<ManagedApp> Function() _catalogProvider;
  final AppInvoker _invoker;

  static const String _tag = 'AppsInvoke';

  static void _log(
    String level,
    String message, {
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (level == 'warn') {
      AppLogger.instance.warn(
        _tag,
        message,
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
    AppLogger.instance.info(_tag, message);
  }

  /// 该应用声明的调用规格。
  List<AppInvokeSpec> specsFor(ManagedApp app) => app.invokes;

  /// 按应用 id 查找当前已订阅应用的运行时视图。
  ManagedApp? findApp(String appId) =>
      AppCatalog.findApp(_catalogProvider(), appId);

  /// 全局按 spec id 查找（机器人与自动化任务按 id 反查时用）。
  AppInvokeSpec? findSpec(String specId) =>
      AppCatalog.findSpec(_catalogProvider(), specId);

  /// 受控调用一条动作；规则见 [AppInvoker.invoke]。
  Future<AppInvokeResult> invoke(
    ManagedApp app,
    AppInvokeSpec spec,
    Map<String, dynamic> args, {
    String? configuredPath,
    String? workingDirectory,
    String resumeSessionId = '',
    bool sessionScoped = false,
    AppInvokePhaseSink? onPhase,
    AppInvokeCancelProbe? isCanceled,
  }) {
    return _invoker.invoke(
      app,
      spec,
      args,
      configuredPath: configuredPath,
      workingDirectory: workingDirectory,
      resumeSessionId: resumeSessionId,
      sessionScoped: sessionScoped,
      onPhase: onPhase,
      isCanceled: isCanceled,
    );
  }

  /// 当前安装状态，复用同一份探测入口。
  Future<AppInstallStatus> status(ManagedApp app) => _probe(app);

  /// 定位可执行文件，复用与应用调用完全相同的一份规则。
  Future<String?> resolveExecutable(ManagedApp app, {String? configuredPath}) =>
      _apps.resolveExecutable(
        app,
        configuredPath: configuredPath,
        forInvoke: true,
      );

  /// 校验参数，返回给调用方看的错误；null 表示通过。
  String? validate(AppInvokeSpec spec, Map<String, dynamic> args) =>
      _invoker.validate(spec, args);
}
