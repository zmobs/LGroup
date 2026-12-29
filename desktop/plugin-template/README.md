# 示例插件（模板）

这是一个插件模板。插件身份是 `manifest.json` 的 id；纯声明式 / QuickJS 插件默认
本地打包直传市场，GitHub 仓库与 Actions 只用于原生构建插件。仓库规则见 LGroup
主仓的 `doc/plugin-repo-convention.md`。

## 目录

```
manifest.json                 插件元数据
ui.json                       声明式 UI
main.js                       可选：QuickJS 动作编排
schema/                       JSON Schema（manifest / ui / host-actions，生成）
plugin.d.ts                   main.js 的 plugin 全局与 Host API 类型
docs/quickstart.md            插件开发快速上手（自包含）
docs/host-actions.md          宿主动作目录（生成，勿手改）
.vscode/settings.json         编辑器 JSON Schema 关联
jsconfig.json                 main.js 类型检查
native/                       原生代码占位（宿主当前不支持加载原生库）
scripts/package.py            打 zip + 纯 SHA256 旁路（GitHub 路径用）
.github/workflows/release.yml tag 触发构建与 Release（GitHub 路径用）
```

先读 [`docs/quickstart.md`](./docs/quickstart.md)：里面包含 manifest 示例、
`ui.json` 写法、`main.js` 契约、调试方式与宿主动作清单入口。

`schema/`、`plugin.d.ts`、`docs/host-actions.md` 由
`dart run tool/generate_plugin_sdk.dart`（LGroup 主仓）生成，不要手改。

## 本地发布（默认，不需要 GitHub）

1. 把本目录复制到任意本地目录，改 `manifest.json`：
   - `id` 改成反向域名（如 `com.example.demo`）；
   - `name` / `description` / `version`；
   - `compatibility.platforms` 只填 `windows` / `macos` / `linux`（桌面主终端），
     留空表示在宿主允许的平台上不额外限制；`roles` 只接受 `primary`，
     不要声明 `satellite` 或移动平台（新发布会被拒绝）；
   - `uses` 只保留插件真正调用的宿主动作。
2. 校验并本地打包：

   ```bash
   pluginctl validate .
   pluginctl pack . --version 1.0.0
   ```

3. 配好市场管理员口令后直接发布：

   ```bash
   pluginctl ship <插件目录> --version 1.0.0
   ```

`ship` 会生成 `universal` zip、登记插件、上传 manifest/ui 与 zip 并上架；不需要 git、
tag、GitHub token 或 Actions。

## GitHub 构建路径（原生插件可选）

1. 把目录推到 GitHub 仓库并配好平台构建；改 `manifest.json` 的 id/name/description/version。
2. 把构建产物放进 `dist/`（Windows DLL、macOS dylib、资源等）。
3. 提交并打 tag：

   ```bash
   git tag v1.0.0
   git push origin v1.0.0
   ```

4. Actions 构建平台产物、生成 `<id>-<version>-<platform>-<arch>.zip` 与 `.sha256`，
   并创建 Release。
5. 用 `pluginctl ship <目录> --version 1.0.0 --github`，或平台侧登记 → `sync` → `publish`。

## 关键点

- 插件 id 稳定；单插件仓库的 tag 是 `vX.Y.Z`，monorepo 用 `<插件id>-v<版本>`（仅 GitHub 路径）。monorepo 里每个插件目录要自带 `scripts/package.py`。
- `manifest.version` 必须和 tag 去掉 `v` 后一致。
- `manifest.changelog` 可选：当前版本的更新日志（纯文本，可按行分条），展示在插件市场卡片与安装/更新确认框。
- `.sha256` 只放 64 位摘要，不能带文件名。
- 原生 DLL/dylib 需要平台签名（Authenticode / codesign）；模板不替你签名。
- 纯声明式插件本地直传不需要平台矩阵；GitHub 路径也要至少产出一个 zip 才可解析。
- 纯声明式插件（只有 `manifest.json` / `ui.json` / 资源）在 GitHub 路径下也**不需要平台矩阵**：
  一个 `ubuntu-latest` job 里循环 `windows-x64` / `macos-x64` / `macos-arm64` 调
  `scripts/package.py` 即可，不受 macOS runner 排队或退役影响；只有带原生二进制时才
  需要对应平台的构建 job。也可以直接产出 `universal` zip。
