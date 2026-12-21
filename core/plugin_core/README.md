# dobuilder_plugin_core

DoBuilder 插件的**声明**模型（纯 Dart）：manifest、UI 文档、组件白名单、兼容性与校验。

- 不 import Flutter、不读主力端数据层；主力端与无头 agent 共用同一份。
- 只做「解析 + 校验 + 模型」，不做渲染、不做文件 IO。
- 契约见 `doc/plugin-ui-spec.md`。

```dart
final result = parsePluginManifest(json);
if (!result.ok) {
  for (final issue in result.issues) {
    print(issue);
  }
}
```
