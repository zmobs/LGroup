import 'package:dobuilder_capability_core/capability_core.dart';
import 'package:dobuilder_module_core/dobuilder_module_core.dart';

/// Flutter 侧的模块能力宿主：与 CLI 用同一份 spec 与描述符构造器。
///
/// 页面仍可直接订阅 service；需要走统一门禁（参数校验、写确认、错误码）的
/// 入口通过这里调用 `invoke`。
class ModuleCapabilityService {
  ModuleCapabilityService(ModuleBackends backends)
    : host = CapabilityHost(
        registry: CapabilityRegistry()
          ..registerAll(buildModuleCapabilityDescriptors(backends)),
        environment: const CapabilityEnvironment(
          platform: 'any',
          role: 'primary',
          mode: 'embedded',
        ),
      );

  final CapabilityHost host;

  Future<CapabilityResult> invoke(
    String id,
    Map<String, dynamic> args, {
    bool confirmed = false,
  }) => host.invoke(
    id,
    args,
    exposure: CapabilityExposure.ui,
    confirmed: confirmed,
  );
}
