# dobuilder_plugin_publish_core

DoBuilder 插件发布内核（纯 Dart），供 `pluginctl` CLI（以及以后的 Flutter 发布页）共用。

默认路径是**本地打包直传**：一个插件目录 → universal zip → 市场登记/上传/上架，
不需要 GitHub、git 或 Actions。官方插件可以全部放在一个仓库里，各自目录独立打包。
GitHub Release 路径（`release` / `publish` 的 GitHub 分支 / `ship --github`）只为
需要原生编译的插件保留，可选，不是硬依赖。

职责：

- 读取/写入 `<数据目录>/plugin_repos.json`（插件 id → 仓库 / 最新 tag / 市场版本）；
- GitHub REST（可选）：仓库、模板生成、Actions run、Release 与资产下载；
- 市场管理接口：`register` / `putVersion` / `putArtifact` / `publish` / `revoke`；
  以及 GitHub 路径用的 `sync`；
- Release 资产校验：`manifest.json`、`ui.json`、`<id>-<version>-<target>.zip`、
  纯 64 位 `.sha256`、大小上限，可选下载后复核 SHA256；
- `ship` / `publish` / `release` / `status` / `doctor` 编排。

多插件共仓时，GitHub tag 用 `<插件id>-v<版本>`（如
`com.dobuilder.motto-v1.0.1`），避免同版本在同一个仓库里撞 tag；服务端
`market.ts` 的 `parseVersion` 同时兼容老的 `v1.2.3` 和新格式。

它不是市场插件，也不 import Flutter：建仓、推送、发布需要高权限凭据，必须留在
本机宿主/终端里，不能交给可下载的插件包。

构建 CLI：

```powershell
powershell -NoProfile -File scripts/build_plugin_cli.ps1
```

门禁：

```bash
cd core/plugin_publish_core
dart pub get
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
```
