# ADR：原生插件平台（sidecar）

> 状态：已接受（2026-12-22）
> 关联：`native-plugin-feasibility.md`、`plugin-standardization-plan.md`、`plugin-host-boundary.md`
> 首个试点：`com.dobuilder.keyboard_music` 2.1（Windows x64）

## 1. 背景

音乐键盘需要全局键盘钩子与低层音频，这两件事必须在原生层完成。现状是原生代码编译进主程序
（`windows/runner/keyboard_music*.cpp`），通过 `MethodChannel` 暴露给 Dart；插件包只有
`manifest.json + main.js`，无法携带或更新原生能力。

同时，脚本 UI 插件调用 `input.keyboard.*` 会被入口策略拒绝（这些动作只允许 `ui` 入口），
页面关闭时脚本调度器的会话表也没有和宿主共享，导致「装得上但用不了」。

本 ADR 决定把原生能力从宿主内置实现升级为「插件自带 sidecar 进程」，并保留宿主回退路径。

## 2. 决策

1. **原生插件形态只支持进程外 sidecar**（`native.kind = "sidecar"`）。
   - 不做进程内 DLL（`dll`）；原生崩溃不得拖垮主进程，更新/卸载不得要求重启 App。
2. **每个原生插件一个 EXE**，由宿主通用 `NativePluginSupervisor` 启动、监督、通信。
   - 不在本期做「通用宿主 + 插件 DLL」。
3. **只对官方插件开放**：插件 id 必须属于 `com.dobuilder.*`，安装来源必须是官方市场
   （`PluginTrust.market` 或 official 通道）。第三方原生插件需要单独的安全评审。
4. **UI 与原生分离**：插件页继续用 `script`（或后续 `declarative`）UI；sidecar 只提供能力，
   不创建自己的窗口。
5. **原生包必须可验证**：市场 manifest 使用 Ed25519 签名；native 二进制声明 SHA256；
   客户端安装前验签、安装/启动前校验 SHA256 与架构。
6. **生命周期绑定插件页会话**：页面关闭、切换导航、禁用/卸载插件、应用退出都必须停掉
   sidecar 并归还键盘；sidecar 自己守望父进程，防止宿主崩溃留下孤儿进程。
7. **保留回退**：2.0.0 宿主内置实现与旧 `input.keyboard.*` 动作至少保留一个发布周期；
   功能开关可以关闭 native 加载。

## 3. Manifest 契约

```json
{
  "native": {
    "kind": "sidecar",
    "abiVersion": 1,
    "artifacts": [
      {
        "platform": "windows",
        "arch": "x64",
        "entry": "native/win-x64/keyboard-music-host.exe",
        "sha256": "<64 hex>"
      }
    ],
    "capabilities": ["input.keyboard", "audio.output"]
  }
}
```

- `kind` 只接受 `sidecar`；`dll` 报错。
- `abiVersion` 必须等于宿主支持版本（当前 1）。
- `artifacts` 最多 4 条，`platform+arch` 不得重复；`entry` 必须是包内相对路径。
- `sha256` 在源码仓库可省略，发布/打包时必须注入；市场安装与启动时必须校验。
- `capabilities` 必须是 `manifest.permissions` 的子集，用于安装同意与审计展示。
- native 与界面形态正交：`kind=capability` 的插件可以只声明 native 与动作；
  `kind=ui` 的插件仍需声明 `render`。

## 4. 宿主动作

| 动作 | 说明 | 权限 | 入口 |
| --- | --- | --- | --- |
| `native.start` | 启动/复用 sidecar，打开会话，返回 `sessionId` | `native` | ui + script |
| `native.call` | 发送 `{command, params}` 并等待响应 | `native` | ui + script |
| `native.stop` | 关闭会话、优雅停进程 | `native` | ui + script |
| `native.status` | 读取诊断（running/hook/audio/pid） | `native` | ui + script |

访问策略：`publishers = {com.dobuilder}`、`minTrust = market`、`exposures = {ui, script}`。

## 5. Sidecar 协议

stdio 行分隔 JSON（UTF-8），单行 ≤ 1 MB。

- 启动参数：`--plugin-id <id> --parent-pid <pid>`；工作目录为插件版本目录。
- 握手：sidecar 输出 `{"event":"ready","abiVersion":1,"pluginId":"...","version":"..."}`；
  宿主 5 秒内校验，失败则 kill。
- 请求：`{"id":n,"cmd":"...","params":{...}}`
- 响应：`{"id":n,"ok":true,"state":{...}}` 或 `{"id":n,"ok":false,"code":"...","message":"..."}`
- 事件：
  - `{"event":"state","field":"pressed","value":["65","66"]}`
  - `{"event":"stopped","reason":"emergency|systemSleep|hookexit|audiolost"}`
  - `{"event":"heartbeat","hookAlive":true}`
  - `{"event":"log","level":"warn","message":"..."}`
- 状态事件最多 60 Hz，只发「当前按下集合」快照。
- 命令超时 10 秒；`start` 60 秒；`shutdown` 2 秒后强杀。

## 6. 生命周期与安全

- 宿主 `NativePluginSupervisor` 按插件维护单例会话；页面 dispose / `native.stop` /
  导航切换 / 禁用 / 卸载 / 应用退出都要关闭会话。
- sidecar 必须监听父进程退出（Windows：`OpenProcess(SYNCHRONIZE)` + `WaitForSingleObject`），
  父进程死亡立即停钩子并退出。
- 捕获期间 sidecar 自己处理 Ctrl+Alt+Q；宿主不承担紧急退出的按键路径。
- `permissions` 只是告知，不是沙箱；原生插件的真正边界是「只允许官方签名包 + 审计 + 进程外隔离」。
- 未配置市场公钥或指纹不匹配时，native 插件安装必须失败，不得降级放行。

## 7. 市场与发布

- 服务端使用 `PLUGIN_SIGNING_KEY` 对原始 manifest 的规范化 JSON 做 Ed25519 签名；
  `GET /api/market/public-key` 返回公钥与 keyId。
- 客户端用固定指纹 allowlist 校验公钥，用 `canonicalAppJson(manifest)` 验签。
- 打包工具（`pluginctl ship` / GitHub Release CI）在发布前把 native 文件 SHA256 注入 manifest。
- native 版本强制签名；旧的声明式/脚本插件可继续无签名安装，保持兼容。
- Authenticode 作为发布运维要求：CI 提供可选签名步骤，客户端实现校验能力与告警。

## 8. 回退

- 功能开关 `kNativePluginsEnabled` + `kNativePluginAllowlist`。
- 保留 2.0.0 与宿主旧动作，可在插件管理里回退。
- 市场可 `revoke` 2.1，客户端停止解析该版本。
- 客户端公钥 allowlist 预置新旧指纹，支持轮换。
- 灰度通过前不删除 `windows/runner/keyboard_music*.cpp` 与 `KeyboardMusicService`。

## 9. 实施阶段

P0 契约 → P1 脚本 UI 桥接止血 → P2 manifest/Host API → P3 安装校验与 supervisor →
P4 市场签名 → P5 音乐键盘 sidecar → P6 2.1 发布与同意页 → P7 文档与旧路径清理。
