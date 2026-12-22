# 原生插件可行性：以「音乐键盘」为例

> 状态：可行性分析（2026-12-13）；已按 sidecar 方案落地，见 `native-plugin-platform-adr.md`（2026-12-22）
> 问题：音乐键盘这种带 Windows 原生能力（全局键盘钩子 + 音频）的功能，能不能做成「下载插件包 + 重启」就能用？是不是一定没办法？
> 结论：**不是没办法**。之前说「不可行」的是 **Dart/Flutter 界面**的动态加载；**原生代码是另一层**——Windows DLL/EXE 可以随插件包下载、校验后加载。音乐键盘恰好是「原生能力 + 界面」的组合，两边可以分开做。

---

## 0. 结论摘要

1. **可以动态下发**：把 `windows/runner/keyboard_music*.cpp` 从主程序里抽出来，编成 DLL（进程内，`dart:ffi` 加载）或独立 EXE（进程外 sidecar），随插件包下载，重启/启动时加载。
2. **现有实现天生适合**：钩子装在**独立线程**、自己跑 `GetMessageW` 消息循环；音频在**另一条线程**用 `waveOut` 输出；与 Flutter 的耦合只有 `MethodChannel` 和一个 `HWND` 消息转发。拆掉这两处就与 UI 无关了。
3. **两条交付模型**：
   - **A 进程内 DLL**：`DynamicLibrary.open` + C ABI。简单、延迟低；崩溃会拖垮主进程，更新/卸载要重启。
   - **B 进程外 sidecar EXE**：独立进程拥有钩子和音频，JSON/命名管道通信。崩溃隔离、无 ABI、启停和更新不用重启 App；多一层进程管理。
4. **推荐**：如果预期不止一个原生插件，做**通用 sidecar 宿主**；如果只有音乐键盘一个，DLL 更省事。验证阶段优先 sidecar——它不阻塞「界面动态化」，也避免原生崩溃把整个 App 带走。
5. **安全是主要代价，不是技术**：原生插件 = 用户级任意代码；全局键盘钩子 = 能读所有按键（包括密码）。官方插件 + 签名 + 显式同意 + 运行指示 + 一键停止是底线；还要面对杀软/EDR 与代码签名成本。
6. **「任何 Windows 电脑」有边界**：x64 Win10/11 可以；ARM64 要 ARM64 产物（Flutter Windows ARM64 支持需按版本确认）；不需要管理员，但看不到提权窗口和 UAC 安全桌面；企业管控/杀软可能拦截。

---

## 1. 现有实现为什么适合插件化

证据（`windows/runner/`）：

| 事实 | 位置 | 对插件化的意义 |
| --- | --- | --- |
| 钩子装在独立线程 | `keyboard_music.cpp` 的 `hook_thread_` + `HookThreadMain` | 不依赖 Flutter 的消息循环 |
| 自己泵消息 | `GetMessageW` 循环 | DLL 里可以自建 message-only window；sidecar 里就是主循环 |
| 音频独立线程 + `waveOut` | `keyboard_music_audio.cpp` 的 `std::thread` + `waveOutOpen/Write` | 与 UI 无关；不需要 Flutter 音频插件 |
| 音色全部代码合成 | `keyboard_music_audio.h` 注释 | 不依赖外部音频资源，包体小 |
| 与 Flutter 的耦合只有两处 | `MethodChannel("dobuilder/keyboard_music")`、`HWND` + 自定义 `WM_APP` 消息 | 拆掉即可变成纯原生模块 |
| 已有诊断（钩子存活/音频失败/注入事件） | `KeyboardMusicDiagnostics` | 插件化后仍然需要，直接保留 |

**要拆的**：`MethodChannel` → C ABI 或 IPC；`HWND` 消息转发 → DLL 自建隐藏窗口 / sidecar 自己的窗口；构建从 `windows/runner` 的 CMake 目标改成独立 DLL/EXE 目标。

---

## 2. 模型 A：进程内 DLL + `dart:ffi`

### 2.1 接口（示例）

```c
// dobuilder_plugin_abi.h
#define DOBUILDER_NATIVE_ABI 1

typedef void (*DobKeyEventFn)(void* user, int vk, int scan, int down,
                              const char* sound);

int  dob_plugin_abi_version(void);
int  dob_km_init(DobKeyEventFn on_key, void* user, const char* log_dir);
int  dob_km_start(double volume, int style);
void dob_km_stop(void);
void dob_km_set_volume(double volume);
void dob_km_set_style(int style);
void dob_km_play_note(int vk, int scan);
int  dob_km_diagnostics(char* out_json, int capacity);
void dob_km_shutdown(void);
```

Dart 侧：

- `DynamicLibrary.open(<数据目录>/plugins/.../keyboard_music.dll)`；
- 用 `lookupFunction` 绑定函数；
- 钩子事件从原生线程回调 → `NativeCallable.listener`（Dart 3.1+，可从任意线程投递到 Dart isolate），不要在原生线程里直接调 Dart 同步回调；
- 启动时或用户打开插件时加载；停用只调 `stop`，卸载 DLL 要等进程退出。

### 2.2 优缺点

| 优点 | 缺点 |
| --- | --- |
| 包最简单：一个 DLL | 原生崩溃 = 主进程崩溃 |
| 调用延迟最低 | ABI 一旦发布就要兼容 |
| 复用现有 C++ 代码几乎不改逻辑 | DLL 被加载时无法删除/替换 → 更新/卸载要重启 |
| 不用 IPC | Windows DLL 搜索路径/依赖要处理（见 §5） |

### 2.3 更新/卸载

- 安装：下载到 `plugins/<id>/<version>/`，校验签名与 SHA256，写 `pending` 状态。
- 重启：启动时先处理 `pending`（替换/删除旧版本），再 `LoadLibrary` 新版本。
- 卸载：标记 `pendingDelete`，下次启动在加载前删除。
- 这就是你说的「下载插件包 + 重启」模型，和 VS Code 装原生扩展、输入法装 IME 是同一类。

---

## 3. 模型 B：进程外 sidecar EXE（更推荐长期）

### 3.1 形态

`keyboard-music-host.exe` 自带钩子 + 音频 + 消息循环，通过 **stdio JSON lines** 或**命名管道**与 App 通信：

```
App → host: {"cmd":"start","volume":0.6,"style":"marimba"}
host → App: {"event":"key","vk":65,"scan":30,"down":true,"sound":"click"}
App → host: {"cmd":"diagnostics"} → {"hookAlive":true,"hookEvents":123,...}
App → host: {"cmd":"stop"}
```

现有 `agent/` 已经有 sidecar 部署与进程管理的先例（`dobuilder-runtime`），通信与打包模式可以复用。

### 3.2 优缺点

| 优点 | 缺点 |
| --- | --- |
| 崩溃隔离：插件挂了 App 还在 | 多一层进程生命周期管理 |
| 无 C ABI 耦合，甚至可以用 Rust/Go 写 | 需要 IPC 协议与版本协商 |
| 启停/更新不用重启 App（停进程→换文件→起进程） | 安装包多一个 EXE；启动延迟几十毫秒 |
| 权限边界更清晰：可以给 sidecar 降权/加 job object | 杀软对「未知 EXE + 全局钩子」同样敏感 |
| 可复用到其他原生插件（通用宿主） | 需要处理控制台窗口、退出清理、孤儿进程 |

### 3.3 通用宿主 vs 每插件一个 EXE

- **每插件一个 EXE**：简单，但每个插件都要自己实现 IPC、日志、生命周期。
- **通用宿主**（`dobuilder-native-host.exe`）加载插件 DLL，在进程外提供稳定 ABI：插件作者只写 DLL，宿主负责隔离与通信。适合原生插件变多以后；首版可以不做。

---

## 4. 包格式与权限

```json
{
  "id": "com.dobuilder.keyboard-music",
  "version": "2.0.0",
  "platforms": ["windows"],
  "native": {
    "kind": "sidecar",            // 或 "dll"
    "arch": ["x64"],
    "entry": "native/keyboard-music-host.exe",
    "abiVersion": 1,
    "sha256": "...",
    "signature": "..."
  },
  "permissions": {
    "native.keyboardHook": true,
    "native.audioOutput": true
  },
  "ui": { "kind": "web", "entry": "ui/index.html" }
}
```

- `native.keyboardHook` 是高危权限：安装时单独一屏说明「可读取你在任何程序中输入的按键」，必须显式勾选；运行期间主界面/托盘要有「正在监听键盘」的持续指示和一键停止。
- 插件不碰日记/保险箱/终端 token（沿用上一轮的决定）；原生能力只通过 `native.*` 权限暴露。
- `platforms: ["windows"]`：macOS/Linux 分身端不显示该插件。

---

## 5. 安全与信任（这是真正的成本）

| 风险 | 说明 | 对策 |
| --- | --- | --- |
| 原生代码 = 任意代码执行 | 无沙箱，可读文件、发网络、开进程 | 只做官方插件；包必须 Ed25519 签名 + SHA256；未验签拒绝加载 |
| 键盘钩子 = 键盘记录器能力 | 可读所有按键，包括密码 | 显式同意、持续指示、一键停、审计日志；默认关闭 |
| DLL 劫持/搜索路径 | `LoadLibrary` 默认搜索顺序可能加载错 DLL | 绝对路径加载；`SetDefaultDllDirectories`；依赖静态链接或同目录 |
| 杀软/EDR 误报 | 全局钩子是恶意软件常见行为 | 代码签名（OV/EV）、提交信誉、提供 SHA256；避免加壳/混淆 |
| 崩溃 | DLL 崩溃拖垮主进程 | 优先 sidecar；DLL 方案要包 try/catch、看门狗、限制回调 |
| 提权窗口/UAC | 非提权进程收不到提权窗口的按键；Secure Desktop 完全收不到 | 文档说明；不要为了「收全」而让整个 App 提权 |
| 钩子被系统摘除 | 回调超时（`LowLevelHooksTimeout`）会被移除 | 回调里只入队；保留现有 `hookSilent` 诊断与自动恢复 |
| 注入按键 | 罗技等软件用 `SendInput` 合成事件 | 现有代码已统计 `injectedEvents`，保留过滤策略 |

---

## 6. 「任何 Windows 电脑」的真实边界

| 条件 | 是否满足 |
| --- | --- |
| Windows 10/11 x64 | ✅ 可以（App 与插件都是 x64） |
| ARM64 Windows | ⚠️ 需要 ARM64 产物；Flutter Windows ARM64 支持按当前版本确认；x64 模拟下能否装低级钩子需实测 |
| 不需要管理员 | ✅ 低级钩子不需要管理员 |
| 能捕获提权窗口的按键 | ❌ 不能（除非整个 App 提权，代价更大） |
| 锁屏/UAC 安全桌面 | ❌ 收不到 |
| 企业管控/杀软 | ⚠️ 可能拦截，需要签名与白名单 |
| 远程桌面/多会话 | ⚠️ 只在当前会话内有效 |
| 无音频设备/静音 | ⚠️ 钩子仍工作，音频失败要能诊断（现有代码已处理） |

---

## 7. 工作量（只做音乐键盘这一个原生插件）

| 工作 | 人日 |
| --- | --- |
| 把 `keyboard_music*.cpp` 从 runner 抽成独立目标（DLL 或 EXE），去掉 Flutter 依赖 | 5~10 |
| 宿主：DLL FFI 加载 / sidecar 进程管理 + 协议 + 生命周期 | 5~10 |
| 音乐键盘页面改成动态 UI（WebView/Canvas 或 DSL） | 5~8 |
| 权限同意、运行指示、诊断面板、日志 | 2~3 |
| 签名、构建产物、x64/ARM64、安装包 | 2~3 |
| **合计** | **19~34** |

如果做「通用原生宿主」供后续多个原生插件复用，再加 10~15 人日。

---

## 8. 推荐路径

1. **先做 sidecar**（不改 App 的 UI 架构）：把现有原生代码抽成 `keyboard-music-host.exe`，App 通过 stdio/管道控制；页面先用现有 Flutter 页面验证（临时），验证「下载 → 校验 → 启动 → 钩子生效 → 音频出声 → 停止」。
2. **再做动态 UI**：把页面改成 `web`（WebView + Canvas 画钢琴）或 `declarative`；原生部分完全不变。
3. **最后决定是否做 DLL**：如果 sidecar 的延迟/进程管理可接受，就保持 sidecar；如果要更低延迟或更简单的分发，再做 DLL。
4. **通用化**：如果后续还有原生插件（音频、串口、系统钩子），把 sidecar 升级成「通用原生宿主 + 插件 DLL」，避免每个插件一套进程管理。

---

## 9. 验收标准

1. 在一台没装过 LGroup 的 x64 Win10/11 上：装 App → 装插件包 → 重启 → 打开插件页 → 按键出声、页面高亮。
2. 拔掉/切换音频设备：钩子仍工作，界面显示音频失败并可恢复。
3. 停止捕获：钩子卸载、按键恢复正常输入。
4. 卸载插件：下次启动后不加载、文件删除干净。
5. 篡改插件包（改一个字节）：签名校验失败，拒绝安装/加载。
6. 杀软环境：签名后的产物不被拦截（需实测主流杀软）。

---

## 10. 待确认

1. **只做音乐键盘一个原生插件，还是预期以后还有？** 决定 DLL 还是通用 sidecar 宿主。
2. **是否接受「原生插件需要重启 App 才能启用/更新」？** DLL 模型需要；sidecar 不需要。
3. **是否愿意做代码签名（OV/EV 证书）？** 不做的话，杀软/SmartScreen 误报会直接影响「任何 Windows 电脑都能用」。
4. **音乐键盘的 UI 用 WebView 还是 DSL？** 钢琴键盘用 Canvas 画最自然；WebView 更省事，DSL 需要自绘图组件。
5. **是否允许插件在未打开页面时也捕获全局键盘？** 这是产品/隐私决策，不只是技术。

---

## 11. 「远端编译 DLL + HTML 界面」的完整链路

这是可行的，而且是原生插件最标准的做法：**插件仓库 → CI 编译 Windows DLL → 签名 → 上架 → 客户端下载 → 校验 → 重启加载 → WebView 打开 HTML**。关键是把「远端编译」理解成 **CI 构建**（GitHub Actions / 自建 Windows runner），不是 Worker——Worker 只负责存储与分发，不编译 C++。

### 11.1 插件仓库与构建

```
keyboard-music-plugin/
├── CMakeLists.txt
├── native/
│   ├── keyboard_music.cpp        # 从 windows/runner 抽出来，去掉 Flutter 依赖
│   ├── keyboard_music_audio.cpp
│   ├── plugin_abi.h              # 纯 C ABI，宿主与插件共用
│   └── plugin_entry.cpp          # 导出 dob_plugin_* 函数
├── ui/
│   ├── index.html
│   ├── piano.js / piano.css
│   └── songs.json
├── assets/icon.png
└── manifest.json
```

CI（`windows-2022`，x64）：

1. `cmake -A x64 -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded`（**静态 CRT `/MT`**，避免用户机器缺 VC Runtime）；
2. 编译 `keyboard_music.dll`；`/Brepro` 减少时间戳差异；PDB 单独归档，不进插件包；
3. 跑单元测试（如果有）；
4. **产物扫描**（可选 VirusTotal/Defender）；
5. 上传未签名产物 → 在**独立签名作业**里用 Authenticode 证书签名（签名私钥不进构建作业）；
6. 计算 SHA256 + 平台签名（Ed25519，插件市场密钥），写进 manifest；
7. 上传 R2：`plugins/<id>/<version>/plugin.zip` + `.sig`；
8. 记录 `buildId / compilerVersion / sourceSha` 到版本表，便于追溯。

**安全边界**：官方插件也不能让构建脚本随便跑——固定分支、固定工具链、构建作业无 secrets、签名作业最小权限、产物哈希与 SBOM 留档。

### 11.2 插件包

```
plugin.zip
├── manifest.json
├── native/win-x64/keyboard_music.dll
├── ui/index.html + assets
└── assets/icon.png
```

manifest 片段：

```json
{
  "native": {
    "kind": "dll",
    "arch": ["x64"],
    "entry": "native/win-x64/keyboard_music.dll",
    "abiVersion": 1,
    "sha256": "…",
    "authenticode": "…",
    "marketSignature": "…"
  },
  "ui": { "kind": "web", "entry": "ui/index.html" },
  "permissions": { "native.keyboardHook": true, "native.audioOutput": true }
}
```

### 11.3 客户端加载链路

1. 下载 zip → 校验市场签名 + SHA256 → 解压到 `plugins/<id>/<version>/`；
2. 写 `pendingLoad`，提示「重启后生效」（DLL 被占用无法热替换）；
3. 下次启动：处理 pending（删旧版本/切换 current）→ `SetDefaultDllDirectories` → `DynamicLibrary.open(绝对路径)` → `dob_plugin_abi_version()` 校验 → `dob_km_create(host)`；
4. 打开插件页：WebView 加载 `ui/index.html`（自定义 scheme，禁 `file://`）→ 页面通过 bridge 调 `start/stop/setVolume/playNote`；
5. 按键事件：DLL 钩子线程 → 宿主回调 → `NativeCallable.listener` → Dart → `postMessage` 给 WebView（按 60fps 合批，避免高频键盘刷爆桥）；
6. 关闭页面：停 UI、保留钩子（如果产品允许后台捕获）或 `stop`；
7. 卸载：标记 pendingDelete，下次启动在 `LoadLibrary` 之前删除。

### 11.4 C ABI 的硬规矩

- **只暴露 C**：不跨边界传 `std::string`/`std::vector`/异常；用 `const char*` + 长度、不透明句柄 `DobKmHandle*`；谁分配谁释放。
- **回调不能阻塞**：钩子线程里只入队；Dart 侧用 listener 异步接收。
- **异常在 DLL 内兜住**：任何 C++ 异常不得穿过 C 边界。
- **初始化显式**：`abiVersion` 不匹配直接拒绝加载，给出可读错误。
- **依赖静态链接**：CRT、C++ 标准库、winmm；避免用户机器缺 DLL。
- **不要依赖 Flutter 头文件**：插件只依赖 `plugin_abi.h` 和 Win32 SDK。

### 11.5 HTML 界面的适配点

现有页面（1278 行）拆成：

| 区块 | HTML 实现 | 数据来源 |
| --- | --- | --- |
| 虚拟钢琴/键盘高亮 | Canvas 画键位 + `requestAnimationFrame` 高亮 | bridge 的 key 事件（合批） |
| 曲目列表/播放 | 列表 + 时间轴 | 包内 `songs.json` |
| 设置（音量/风格/映射） | 表单 | bridge + 宿主 storage |
| 诊断（钩子存活/音频失败） | 状态卡 | `diagnostics` 轮询 |
| 主题 | CSS 变量（宿主注入） | 宿主主题 |

- 音频**不要**搬到 HTML：`waveOut` 留在 DLL，延迟最低；HTML 只负责画和交互。
- 事件频率：普通键盘几十 Hz，游戏键盘可到 1000 Hz；桥按帧合批，只推「当前按下的键集合 + 最近事件」，不逐条转发。
- WebView2 依赖：Win10/11 一般自带；启动前检测，缺失时提示安装（或随安装包带 Evergreen Bootstrapper）。

### 11.6 这条链路的风险清单

| 风险 | 说明 | 对策 |
| --- | --- | --- |
| 构建系统被污染 | 所有用户拿到恶意 DLL | 固定分支/工具链、构建无 secrets、签名分离、产物扫描、可追溯 |
| DLL 崩溃 | 整个 App 退出 | 官方插件可接受；否则改 sidecar |
| DLL 被替换 | 本地攻击者替换文件 | 每次加载前校验 SHA256 + 市场签名；路径固定 |
| 杀软误报 | 全局钩子 + 未知 DLL | Authenticode 签名、EV 证书、提交信誉、提供哈希 |
| ABI 破坏 | 旧插件加载失败/崩溃 | `abiVersion` + 兼容层；宿主先升 API 再要求插件升级 |
| 多原生插件冲突 | 多个全局钩子、音频设备争用 | 通用宿主统一仲裁；或限制同时启用一个 |
| 架构不匹配 | x64 App 加载 ARM64 DLL | manifest 声明 arch；加载前比对进程架构 |

### 11.7 工作量（这条链路，只做音乐键盘）

| 工作 | 人日 |
| --- | --- |
| 插件仓库 + CMake + CI（编译/签名/上传/清单） | 3~5 |
| 原生代码抽离 + C ABI + 静态 CRT | 5~10 |
| 客户端 DLL 加载器 + 签名校验 + pending 安装/卸载 | 5~8 |
| HTML 页面（Canvas 钢琴 + 列表 + 设置 + 诊断） | 5~8 |
| bridge（事件合批、命令白名单、主题注入） | 3~5 |
| 权限同意/运行指示/失败提示 | 2~3 |
| **合计** | **23~39** |

### 11.8 结论

- **可以**：远端 CI 编译 DLL、HTML 做界面，是完全成立的组合；App 里只保留「通用原生宿主 + WebView + 签名校验」这些基础设施，音乐键盘本身全部在插件包里。
- **但原生权限不是沙箱**：DLL 一旦加载就能调用任意 Win32 API，manifest 里的 `permissions` 只是告知与同意，不是强制隔离；真正的边界是「只做官方插件 + 签名 + 审核 + 可追溯构建」。
- **如果以后原生插件会变多**，把 DLL 放进通用 sidecar 宿主（进程外加载）更稳：崩溃隔离、可热更新、统一仲裁；首版只为音乐键盘做 DLL 也可以，但要接受崩溃拖垮主进程与重启更新。

---

## 12. 全原生插件：效率、安全与平台成本

> 前提修正：这里的「原生」= C/C++/Rust 编译出的 `windows .dll` / `macOS .dylib`，不是 Dart。终端平台覆盖 Windows + macOS（Intel + ARM）。

### 12.1 效率：原生确实更好，但收益要看场景

| 维度 | 原生 C/C++/Rust | JS（QuickJS） |
| --- | --- | --- |
| CPU 密集计算 | 高（无解释/JIT 开销） | 低~中 |
| I/O 密集（HTTP/文件/SQLite） | 略好（少一层序列化） | 差别不大 |
| 音频/键盘/实时 | **必须原生** | 做不了或延迟差 |
| 启动 | 快（直接调用） | 要建 runtime、加载脚本 |
| 内存 | 可控 | 引擎占用 + 脚本对象 |

**结论**：只有「实时、音频、系统钩子、大计算量」这几类，原生优势明显；普通取数/表单/看板，差异可以忽略。UI 本来就在 Dart 层渲染，原生插件也不会让界面更快。

### 12.2 安全：不是「原生 > JS」，是两个不同的威胁模型

| 安全目标 | 原生 DLL | JS 沙箱 |
| --- | --- | --- |
| 插件不能乱来（最小权限） | ❌ 无沙箱，进程权限全开 | ✅ 能力白名单、无 DOM/网络 |
| 插件自身内存安全 | ❌ C/C++ 容易越界/UAF；Rust 好很多 | ✅ 引擎保证 |
| 引擎/运行时漏洞 | 无解释器，攻击面小 | 有 JS 引擎攻击面 |
| 崩溃影响 | 进程内崩溃拖垮 App | 异常可捕获，沙箱隔离 |
| 供应链 | 签名只证明来源，不证明安全 | 同样 |

**所以**：
- 如果担心「插件作者乱来」——**JS 沙箱更强**；
- 如果担心「引擎漏洞 / 解释器开销」——**原生更强**；
- **原生 = 完全信任的代码**。只做官方插件 + 签名 + 代码审计时，这个信任是成立的；一旦开放第三方，原生插件就是「用户级任意代码」，不能靠 manifest 权限兜底。
- 用 **Rust** 写原生插件可以兼顾性能与内存安全（C ABI 导出），代价是团队工具链与构建复杂度。

### 12.3 跨平台的真实成本

| 平台 | 产物 | 签名/校验 | 备注 |
| --- | --- | --- | --- |
| Windows x64 | `.dll` | Authenticode + 市场签名 | 主流 |
| Windows ARM64 | `.dll`（ARM64） | 同上 | **Flutter Windows ARM64 支持需按当前版本确认**；x64 模拟下原生插件行为要实测 |
| macOS Intel | `.dylib`（x86_64 slice） | codesign + notarization | 可用 universal binary |
| macOS Apple Silicon | `.dylib`（arm64 slice） | 同上 | 可 `lipo` 合成 universal |

macOS 有两个硬约束：

1. **Hardened Runtime + Library Validation**：已公证的 App 加载第三方 dylib 时，若签名 Team ID 不同会被拒绝；要么用同一 Team ID 签插件，要么加 `com.apple.security.cs.disable-library-validation` entitlement（等于削弱安全性）。
2. **公证与隔离**：插件是后下载的，不在 App 公证范围内；需要单独签名（最好也公证），并处理 `com.apple.quarantine`。这套流程比 Windows 麻烦得多。

ABI 也要跨平台统一：只用 C、固定宽度类型、显式 packing、不跨边界传 STL/异常、`__cdecl`/平台默认调用约定、Windows `__declspec(dllexport)` / macOS 默认导出；结构体用版本号 + 大小字段演进。

### 12.4 「全原生」也替代不了 UI 声明层

C 代码不能创建 Flutter Widget。原生插件只有三种出界面方式：

1. **声明式 UI + 宿主渲染**（推荐）：插件提供 `ui.json`，Dart 渲染；原生只提供动作与数据。
2. 原生自建窗口（Win32/AppKit）：与主界面风格分裂，窗口管理、DPI、主题都要重做。
3. 平台视图嵌入（Windows HWND / macOS NSView）：Flutter 桌面平台视图能力有限，复杂度高。

所以「全部用原生代码」只能覆盖**逻辑与能力**，界面仍然要声明式。插件包 = `manifest + 各平台二进制 + ui.json + assets`。

### 12.5 成本对比

| 方案 | 新增成本 | 适合 |
| --- | --- | --- |
| 逻辑在宿主 Dart（T1） | 0（就是正常发版） | 14 个插件 |
| 全原生插件（每插件 DLL/dylib） | 原生宿主 10~15 + 构建/签名/公证 5~10 + 每插件 1~3（简单）/5~10（复杂），15 个约 **60~110** | 需要不发版加能力、或实时/系统级 |
| 全 JS | QuickJS 宿主 8~12 + 沙箱/权限 6~8 | 想不发版改逻辑、又不想碰原生 |

**注意**：全原生并不会省掉「声明式 UI 渲染器」的 40~60 人日，也不会省掉市场、签名、安装流程；它只是在「能力实现」这一层换了语言。

### 12.6 建议

1. **不要为了「原生」而全原生**：14 个插件的能力都是文件/注册表/SQLite/HTTP/音频，宿主 Dart 已经能做，编进 App 最省事、最安全（有 Dart 的内存安全与异常隔离）。
2. **原生只给宿主做不到的**：全局键盘钩子（音乐键盘）、低层音频设备、特殊驱动/硬件。其余保持 T1。
3. 如果确实要「插件自带能力且不发版」：
   - 用**进程外原生宿主**（sidecar）而不是进程内 DLL：崩溃隔离、可热更新、可统一签名/公证；
   - ABI 用 C，实现语言优先 **Rust**（内存安全）或严格规范的 C++；
   - 每个平台单独构建、签名；macOS 走同一 Team ID + 公证；
   - UI 仍然是声明式，不要让原生插件自绘窗口。
4. **安全口径**：原生插件的 `permissions` 只是告知，不是沙箱；真正的边界是「官方 + 签名 + 审计 + 进程外隔离」。如果未来开放第三方，必须回到 JS 沙箱或容器化，不能直接加载第三方 DLL。
