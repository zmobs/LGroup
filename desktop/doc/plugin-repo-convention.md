# 插件仓库与发布规则：插件身份不绑定 GitHub 仓库

> 状态：2026-12-17 更新——纯声明式 / QuickJS 插件可用本地打包直传市场，GitHub 仓库不再是必需；
> 原生构建插件仍可使用 GitHub Actions 构建并用 Release 同步市场。
> 本文中的 Release 约定只在选择 GitHub 路径时需要。

---

## 0. 一句话规则

**插件身份是稳定的反向域名 id，不强制绑定 GitHub 仓库。** 纯声明式 / QuickJS 插件
在本地 `pluginctl pack` 打出 `universal` zip，再用 `pluginctl ship` 直传 Worker；
需要多平台原生构建的插件才选择 GitHub：一个插件 id 对应一个仓库（多个插件也可以
共用一个仓库）、一次 Release 对应一个版本，Release 资产作为 Worker 的构建产物输入。

---

## 1. 仓库与版本（GitHub 路径可选）

| 规则 | 说明 |
| --- | --- |
| 本地直传 | 默认路径，不需要仓库、tag、Actions；`pluginctl ship <目录> --version X` 即可 |
| 一仓多插件 | 仅 GitHub 路径：官方插件可放在同一仓库的不同目录；tag 用 `<插件id>-vX.Y.Z`，`market.ts` 的 `parseVersion` 同时接受老 `v1.2.3` 与新格式 |
| 仓库字段 | 平台登记 `{id, repo:"owner/name"}` 时 `repo` 可留空；只有 GitHub 同步需要 |
| tag | `vX.Y.Z`（老格式）或 `<插件id>-vX.Y.Z`（多插件共仓），版本号必须与 `manifest.version` 完全一致 |
| 不可变 | 一个版本只发布一次；直接上传只能更新草稿版本，已发布版本要改就发新版本 |
| 可见性 | GitHub 公开仓库不需要 token；私有仓库必须配 `MARKET_GITHUB_TOKEN`（只读 repo 权限） |

> 多个官方插件可以放在同一个仓库的不同目录；GitHub 路径下用 `<插件id>-vX.Y.Z`
> 区分 tag 即可。本地直传与仓库布局无关。

---

## 2. Release 资产清单（仅 GitHub 路径）

每个 `vX.Y.Z` Release 必须包含：

| 资产 | 必需 | 说明 |
| --- | --- | --- |
| `manifest.json` | 是 | 插件元数据；`id` 必须等于登记 id，`version` 必须等于 tag |
| `ui.json` | 是 | 声明式 UI；服务端单独存，客户端安装时写入本地包 |
| `manifest.json.sig` | 建议 | manifest 的 Ed25519 签名（base64）；客户端后续验签用 |
| `<id>-<version>-windows-x64.zip` | 按平台 | Windows x64 原生产物 |
| `<id>-<version>-macos-x64.zip` | 按平台 | macOS Intel 产物 |
| `<id>-<version>-macos-arm64.zip` | 按平台 | Apple Silicon 产物 |
| `<id>-<version>-universal.zip` | 可选 | 平台无关产物（纯声明式 / QuickJS 插件可用） |
| 每个 zip 的 `.sha256` | **必需** | 只放 64 位十六进制摘要，**不要带文件名** |

平台/架构命名固定为 `windows-x64`、`macos-x64`、`macos-arm64`，纯声明式 / QuickJS
插件用 `universal`（解析时优先当前平台的精确产物，没有则回退 `universal`）。
只支持部分平台时，只发对应 zip；其它平台 `resolve` 会返回 404，客户端显示「无兼容版本」。

### 2.1 zip 内容

zip 里放**原生产物与资源**（DLL / dylib / assets / 脚本等）。
`manifest.json`、`ui.json` 可以不放——客户端会用服务端返回的内容补齐；放了也会被覆盖。

### 2.2 `.sha256` 的坑

服务端只认「纯摘要」：

```bash
# 正确
sha256sum my.zip | awk '{print $1}' > my.zip.sha256

# 错误：带了文件名，会被拒绝
sha256sum my.zip > my.zip.sha256
```

Windows PowerShell：

```powershell
(Get-FileHash .\my.zip -Algorithm SHA256).Hash.ToLower() | Set-Content .\my.zip.sha256
```

---

## 3. manifest / ui.json 要求

### 3.1 服务端会检查的字段
- `manifest.id === 登记的 id`
- `manifest.version === tag 末尾的版本号`（`v1.2.3` 与 `<id>-v1.2.3` 都行）
- `hostApiVersion`（≥1，缺省 1）
- `uiSchemaVersion`（≥1，缺省 1）

### 3.2 客户端会用的字段

- `id` / `name` / `version` / `description`
- `compatibility`（roles / platforms；缺省不限）
- `uses`（动作 id；缺省时客户端从 `ui.json` 的 `action` 自动推导）
- `minAppVersion`

> 当前客户端 `plugin_core` 要求 `id` 是反向域名（如 `com.example.demo`），服务端允许更宽；
> 官方插件请统一反向域名，避免客户端拒绝。
>
> `manifest.cleanup`（包内清理规则）会由客户端市场安装链路保留并校验；`cleanup.json`
> 与其他运行期文件（`card*.json`、`settings.json`、`main.js`、资源等）必须打进平台 zip，
> 服务端只单独存 `manifest.json` 与 `ui.json`。规则契约见
> [plugin-cleanup-spec.md](./plugin-cleanup-spec.md)。

### 3.3 UI 文档

`ui.json` 必须是当前客户端支持的 schema（`schemaVersion: 1`，组件白名单见
`doc/plugin-ui-spec.md`）。服务端不校验组件，客户端 `resolve` 时会校验；不兼容会直接报错。

---

## 4. GitHub Actions 参考流程

仓库里有一份可直接复制的模板：[`plugin-template/`](../plugin-template/)。

它包含：

- `manifest.json` / `ui.json` 示例；
- `scripts/package.py`：跨平台打 zip + 纯 SHA256 旁路；
- `.github/workflows/release.yml`：Windows x64 / macOS x64 / macOS arm64 三平台构建、打包、创建 Release；
- 可选的 `validate` job：checkout 主仓并用 `plugin_core` 校验 manifest/ui。

复制模板后只需要替换 `manifest.json` 和 `native/` 里的构建命令。下面是流程骨架：

```yaml
name: release-plugin

on:
  push:
    tags: ['v*']

jobs:
  build:
    strategy:
      fail-fast: false
      matrix:
        include:
          - os: windows-latest
            target: windows-x64
          - os: macos-13
            target: macos-x64
          - os: macos-14
            target: macos-arm64
    runs-on: ${{ matrix.os }}
    steps:
      - uses: actions/checkout@v4

      # 1. 构建当前平台的原生产物（按插件自己的技术栈替换）
      - name: Build
        run: |
          echo "replace with your build command"

      # 2. 打包：<id>-<version>-<platform>-<arch>.zip
      - name: Package
        shell: bash
        run: |
          set -euo pipefail
          ID=$(python -c "import json;print(json.load(open('manifest.json'))['id'])")
          VERSION=$(python -c "import json;print(json.load(open('manifest.json'))['version'])")
          TARGET='${{ matrix.target }}'
          ZIP="${ID}-${VERSION}-${TARGET}.zip"
          # dist/ 里放要分发的文件；不要带 manifest/ui 也可以
          (cd dist && zip -r "../${ZIP}" .)
          if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "${ZIP}" | awk '{print $1}' > "${ZIP}.sha256"
          else
            shasum -a 256 "${ZIP}" | awk '{print $1}' > "${ZIP}.sha256"
          fi

      # 3. 发布 Release：manifest / ui / zip / .sha256
      - uses: softprops/action-gh-release@v2
        with:
          files: |
            manifest.json
            ui.json
            *.zip
            *.zip.sha256
            manifest.json.sig
```

> Windows runner 的 `zip` 命令可能不存在；可以改用 `Compress-Archive`，或统一在
> `bash`（Git for Windows）里执行。关键是**资产文件名与 `.sha256` 格式**。

---

## 5. 平台侧登记与发布

> 日常发布用 `pluginctl ship <插件目录> --version X.Y.Z`：纯声明式 / QuickJS 插件
> 默认本地打包直传（不需要 GitHub）；需要 GitHub Release 时用 `ship --github`。
> 见 [plugin-publish-cli.md](./plugin-publish-cli.md)。

本地直传只需管理员口令：

```bash
# 1. 登记（只需一次；repo 可省略）
curl -X POST "$WORKER/api/market/plugins" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'content-type: application/json' \
  -d '{"id":"com.example.demo","name":"演示插件","description":"..."}'

# 2. 上传草稿版本 manifest / ui
curl -X PUT "$WORKER/api/market/plugins/com.example.demo/versions/1.0.0" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'content-type: application/json' \
  -d '{"manifest":{...},"ui":{...}}'

# 3. 流式上传 zip（纯声明式 / QuickJS 用 target=universal）
curl -X PUT "$WORKER/api/market/plugins/com.example.demo/versions/1.0.0/artifacts/universal" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "x-plugin-sha256: $SHA256" \
  -H 'content-type: application/zip' \
  --data-binary @com.example.demo-1.0.0-universal.zip

# 4. 上架（同插件旧版本自动归档）
curl -X POST "$WORKER/api/market/plugins/com.example.demo/versions/1.0.0/publish" \
  -H "Authorization: Bearer $ADMIN_TOKEN"
```

GitHub Release 路径仍可按 tag 同步：

```bash
curl -X POST "$WORKER/api/market/plugins/com.example.demo/sync" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'content-type: application/json' \
  -d '{"tag":"v1.0.0"}'
```

撤销：

```bash
curl -X POST "$WORKER/api/market/plugins/com.example.demo/versions/1.0.0/revoke" \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H 'content-type: application/json' \
  -d '{"reason":"崩溃，请升级"}'
```

---

## 6. CI 里应先跑客户端同一套校验

服务端只做浅校验（id/version/ABI），组件和绑定是否合法由客户端决定。
插件仓库的 CI 建议在打包前跑 `plugin_core` 校验。

主仓提供了一个 CLI：

```bash
# 在 do-builder 主仓里执行
dart run packages/plugin_core/bin/validate_plugin.dart <插件目录>
```

它会：

- 校验 `manifest.json`（`parsePluginManifest`）；
- 按 `manifest.ui` 读取并校验 UI 文档（`parsePluginUiDocument`，`allowedActions` 用 `manifest.uses`）；
- 打印 `error` / `warning`，任何 error 退出码为 1。

`plugin-template/.github/workflows/release.yml` 里有一个可选的 `validate` job：
在插件仓库 Variables 里配 `DOBUILDER_REPO=owner/do-builder`（私有仓库再加
`DOBUILDER_REPO_TOKEN`）后，它会 checkout 主仓并运行上面的 CLI。

---

## 7. 与客户端的关系

- 客户端**不访问 GitHub**，只访问 Worker 的 `/api/market/*`；
- 客户端下载 zip 后按 `artifact.sha256` 复核，写入服务端返回的 manifest/ui，再走本地安装；
- 原生二进制仍由宿主按平台加载（S6）；纯声明式插件只需要 ui.json + 资源。

---

## 8. 常见失败原因

| 现象 | 原因 |
| --- | --- |
| `sync` 报「Release 必须包含 manifest.json 与 ui.json」 | 资产名不是小写 `ui.json` / 没有放 |
| `manifest.version 与 tag 版本不一致` | tag 是 `v1.0.0`，manifest 还写着 `1.0.1` |
| `缺少 xxx.zip.sha256` | CI 没生成旁路，或名字不是 `<zip>.sha256` |
| `64 位十六进制` | `.sha256` 里带了文件名或换行之外的文本 |
| `产物名 ... 的 platform-arch 不合法` | zip 名不是 `<id>-<version>-windows-x64.zip` 这种格式 |
| 客户端「无兼容版本」 | 只发了 macOS，没发当前平台；或 `hostApiVersion/uiSchemaVersion` 高于客户端 |
| 客户端「manifest 不兼容」 | id 不是反向域名、缺 `uses`/`ui`、版本不是 semver |
