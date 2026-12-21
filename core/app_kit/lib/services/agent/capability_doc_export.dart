import 'dart:io';

import 'package:dobuilder_capability_core/capability_core.dart';

/// 把控制面 `capabilities.catalog` 的 JSON 还原成可渲染的能力宿主。
///
/// 与 daemon `cap docs` 用同一份 `capability_core` 渲染器：UI 只负责选择格式与
/// 保存，不再自己拼 Markdown。`availability` 直接采用 daemon 计算好的结果，
/// 保证「设备上能不能用」与 CLI 看到的完全一致。
CapabilityHost buildCatalogHost(
  List<Map<String, dynamic>> catalog, {
  String? platform,
}) {
  final registry = CapabilityRegistry(validate: false);
  final availabilityById = <String, CapabilityAvailability>{};
  for (final item in catalog) {
    final rawSpec = item['spec'];
    if (rawSpec is! Map) {
      continue;
    }
    final spec = CapabilitySpec.fromJson(<String, dynamic>{
      for (final entry in rawSpec.entries) '${entry.key}': entry.value,
    });
    if (spec.id.isEmpty || registry.find(spec.id) != null) {
      continue;
    }
    final rawAvailability = item['availability'];
    availabilityById[spec.id] = rawAvailability is Map
        ? CapabilityAvailability.fromJson(<String, dynamic>{
            for (final entry in rawAvailability.entries)
              '${entry.key}': entry.value,
          })
        : const CapabilityAvailability.available();
    registry.register(
      CapabilityDescriptor(
        spec: spec,
        // 导出只读目录，任何执行都会被明确拒绝。
        run: (context, args) async => const CapabilityResult.failure(
          CapabilityErrorCodes.failed,
          message: '该宿主只用于导出能力文档，不执行能力',
        ),
      ),
    );
  }
  final effectivePlatform = platform ?? Platform.operatingSystem;
  return CapabilityHost(
    registry: registry,
    environment: CapabilityEnvironment(
      platform: effectivePlatform,
      desktopSession: true,
      daemonPresent: true,
      mode: 'daemon',
    ),
    availabilityResolver: (spec, environment) =>
        availabilityById[spec.id] ??
        resolveDefaultAvailability(spec, environment),
  );
}

/// 按指定格式渲染能力文档；[format] 与 `cap docs --format` 同义。
String renderCapabilityDocs({
  required List<Map<String, dynamic>> catalog,
  required CapabilityDocFormat format,
  String? platform,
  DateTime? generatedAt,
}) {
  final renderer = CapabilityDocRenderer(
    host: buildCatalogHost(catalog, platform: platform),
    generatedAt: generatedAt,
  );
  return renderer.render(format);
}

/// 文档默认文件名，与 `cap docs` 的默认落盘名保持一致。
String capabilityDocFileName(CapabilityDocFormat format) => switch (format) {
  CapabilityDocFormat.markdown => 'capabilities.md',
  CapabilityDocFormat.llm => 'capabilities.tools.json',
  CapabilityDocFormat.mcp => 'capabilities.mcp.json',
  CapabilityDocFormat.json => 'capabilities.json',
  CapabilityDocFormat.prompt => 'capabilities.prompt.md',
  CapabilityDocFormat.html => 'capabilities.html',
};

/// 保存对话框用的扩展名。
String capabilityDocExtension(CapabilityDocFormat format) => switch (format) {
  CapabilityDocFormat.markdown || CapabilityDocFormat.prompt => 'md',
  CapabilityDocFormat.html => 'html',
  CapabilityDocFormat.llm ||
  CapabilityDocFormat.mcp ||
  CapabilityDocFormat.json => 'json',
};

/// 导出格式的界面文案。
String capabilityDocFormatLabel(CapabilityDocFormat format) => switch (format) {
  CapabilityDocFormat.markdown => 'Markdown',
  CapabilityDocFormat.llm => 'LLM tools',
  CapabilityDocFormat.mcp => 'MCP',
  CapabilityDocFormat.json => 'JSON',
  CapabilityDocFormat.prompt => '使用规则',
  CapabilityDocFormat.html => 'HTML',
};
