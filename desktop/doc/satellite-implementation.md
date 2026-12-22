# 分身实现：可分发标准件与选择规则

> 状态：现行 ｜ 最后更新：2026-12-22 ｜ 适用范围：主力端「分身」页、实例表单、服务端 `terminal_slots.extra`
> 相关：[terminal-management.md](./terminal-management.md)（席位与配对）｜[plugin-host-boundary.md](./plugin-host-boundary.md)（插件边界）

## 0. 三个名

| 名 | 含义 | 落点 |
|---|---|---|
| **分身实现** | 一类可分发、可安装的分身程序，类似插件的"标准件" | 客户端 `core/satellite_implementations.dart` |
| **分身实例** | 账号下的一个席位，引用一个实现并声明平台与架构 | `terminal_slots` 一行，`extra['impl']` |
| **分身网格** | 页面上的席位网格，一行最多 4 个 | `terminal_platforms_page.dart` |

实例**不存**版本号，也**不存**产物 SHA。SHA 属于实现产物，随构建变；实例只引用
实现 id 与平台/架构。

## 1. 实现声明什么

```dart
class SatelliteImplementation {
  String id;        // 'official'
  String name;      // '官方分身'
  String vendor;
  SatelliteImplementationSource source; // builtin | registered
  List<SatelliteArtifactRef> artifactRefs; // 自注册实现自带 url + sha256
}
```

- **支持的平台** = 产物实际覆盖的平台（内置实现取桌面三平台口径）。
- **支持的架构** = `(platform, arch)` 产物矩阵：
  - macOS：`arm64`、`x64`
  - Linux：`x64`、`arm64`
  - Windows：`x64`（目前只有这一份）
- 与 `lg-server/src/artifacts.ts` 的 `COMBOS` 同口径；新增架构时两边一起改。

## 2. 产物与 SHA 的关系（与"预期产物"的旧设计区分）

- 旧版表单让用户选一条"分身构建产物"，存 `extra['artifact.sha']`，只做版本漂移提示。
- 新版把产物归属到实现：
  - **内置实现**：产物坐标读服务端 `/api/artifacts/latest`（`platform × arch` 各一条），
    SHA256 由 CI 上传时 `x-artifact-sha256` 登记，下载时回发同一头；
  - **自注册实现**：登记时自带下载地址 + SHA256，管理员/用户自行保证来源。
- 目标机安装脚本下载后**必须重算 SHA256 并比对**，不一致拒绝安装（防中间人/坏包）。
- 实例上的旧 `artifact.*` 键在编辑时清掉，不再写入；读取时忽略。

## 3. 选择规则

- 实现**只在新建时选择**，编辑时锁定：换实现等于换运行时，应删除后重建实例。
- 平台下拉 = `实现支持的平台 ∩ 桌面三平台`；实现切换后平台不合法时重置到第一个支持平台。
- 架构默认「自动」（安装机自检）；实现只有一个架构时不显示该项；跨机准备安装包时可手选。
- 平台与架构的组合必须命中实现声明，否则客户端拦截、服务端拒绝。

## 4. 服务端口径（v1）

- `terminal_slots.extra['impl']` 缺省 `official`，旧实例不用迁移。
- 新建：只接受已注册实现（v1 仅 `official`），平台必须在该实现支持列表内。
- 编辑：`extra['impl']` 不得改变，返回 400「分身实现只能在新建时指定」。
- 第三方实现 v1 **不开放**：注册表结构保留（`registered` + `artifactRefs`），
  后续接第三方时再建 `satellite_implementations` 表与注册入口。

## 5. 界面展示

- 卡片：实现名 + 状态标签；设备上报版本与该平台最新产物不一致时标「版本落后」。
- 详情：`分身实现`、`架构`、`版本`、`最新产物`、`版本对齐`（不再有"预期产物/预期核对"）。
- 顶部不再展示主终端 / 分身限额；席位满时"新增分身"置灰。

## 6. 与插件的区别

插件跑在 QuickJS / WebView 沙箱里，能力由 bridge 白名单约束；**分身是原生可执行文件**，
装上即本机任意代码。因此：

- v1 只有官方实现可选；
- 自注册实现只对自己可见，不进入公共列表，不做市场推荐；
- 撤销/下线不远程停用已安装设备（那等于砍掉用户的机器），只禁止新装。
