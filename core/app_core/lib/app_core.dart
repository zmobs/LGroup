/// LGroup 应用目录：纯 Dart 的应用清单、安装检测与受控启动。
///
/// 主力端 Flutter、分身 UI 与无头 agent 都从这里读同一份应用定义；
/// 具体安装包归档、UI 与运行选项仍留在 Flutter 宿主。
library;

export 'src/app_agent_resolver.dart';
export 'src/app_argument_validator.dart';
export 'src/app_catalog.dart';
export 'src/app_catalog_client.dart';
export 'src/app_catalog_view.dart';
export 'src/app_center_controller.dart';
export 'src/app_center_exception.dart';
export 'src/app_definition.dart';
export 'src/app_environment.dart';
export 'src/app_invoke_reply.dart';
export 'src/app_invoke_spec.dart';
export 'src/app_interaction.dart';
export 'src/app_invoker.dart';
export 'src/app_manifest_service.dart';
export 'src/app_manifest_sync.dart';
export 'src/app_param_meta.dart';
export 'src/app_projection.dart';
export 'src/app_registry.dart';
export 'src/app_run_event.dart';
export 'src/app_runtime_contract.dart';
export 'src/app_version.dart';
export 'src/bot_app_catalog.dart';
export 'src/dependency_resolver.dart';
export 'src/install_plan.dart';
export 'src/installers/installer_handler.dart';
export 'src/installers/installer_registry.dart';
export 'src/launch_targets.dart';
export 'src/managed_app.dart';
export 'src/portable_app_executor.dart';
export 'src/portable_app_installer.dart';
export 'src/system_app_installer.dart';
export 'src/system_power.dart';
export 'src/system_power_permission.dart';
export 'src/tool_discovery.dart';
export 'src/user_manifest.dart';
export 'src/workbuddy_auth.dart';
