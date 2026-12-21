# dobuilder_plugin_publish_core

DoBuilder 插件发布内核（纯 Dart）。它把「一个插件 = 一个 GitHub 仓库 = 一个
`vX.Y.Z` tag = 一次 Release」的约定固化下来，供 `pluginctl` CLI（以及以后的
Flutter 发布页）共用。

职责：

- 读取/写入 `<数据目录>/plugin_repos.json`（插件 id → 仓库 / 最新 tag / 市场版本）；
- GitHub REST：仓库、模板生成、Actions run、Release 与资产下载；
- 市场管理接口：`register` / `sync` / `publish` / `revoke`；
- Release 资产校验：`manifest.json`、`ui.json`、`<id>-<version>-<target>.zip`、
  纯 64 位 `.sha256`、大小上限，可选下载后复核 SHA256；
- `release` / `publish` / `ship` / `status` / `doctor` 编排。

它不是市场插件，也不 import Flutter：建仓、推送、发布需要高权限凭据，必须留在
本机宿主/终端里，不能交给可下载的插件包。

构建 CLI：

```powershell
powershell -NoProfile -File scripts/build_plugin_cli.ps1
```

门禁：

```bash
cd packages/plugin_publish_core
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
```
