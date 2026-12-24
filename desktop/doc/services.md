# 服务（远端部署管理）

「服务」是「扩展能力」组下的一级分区（`NavSectionId.services`），用桌面主终端通过 SSH 管理远端 Debian 上受 `server-manager` 托管的多个 Go + SQLite 应用。

替代了旧的「服务器应用管理」应用与 `com.dqq.server_manager` 插件：服务器管理不再作为可安装/启动的应用出现，也不在插件页出现。

## 定位

- 只在桌面主终端可用；移动端不接 SSH，只读视图属于后续阶段。
- 默认不启用：没有配置任何服务器时，整页只显示启用向导（`EmptyState`）。
- 通过 SSH 调用固定 CLI，不开放公网管理 API；私钥只保存路径，不保存密钥内容，也不上传任何第三方。

## 代码位置

- 配置模型与存储：`core/app_kit/lib/services/server_manager/services_config.dart`
  - `ServiceServer` / `ServicesConfig` / `ServicesConfigStore`
  - 数据文件：`<数据目录>/services/config.json`
- 状态与操作：`core/app_kit/lib/services/server_manager/services_controller.dart`
  - `ServicesController extends ChangeNotifier`
  - 复用单机客户端 `ServerManagerClient`（`server_manager_client.dart`），每台服务器按 `ServiceServer.toClientConfig()` 构造
- 页面：`desktop/lib/screens/services_page.dart`
  - 左栏服务器列表（添加 / 编辑 / 测试 / 移除），右栏选中服务器的受管应用与生命周期操作
- 导航：`core/app_kit/lib/core/nav_sections.dart` 的 `NavSectionId.services`（`group: capability`）
- 主壳装配：`desktop/lib/screens/home_shell.dart` 的 `_buildSectionPage` → `ServicesPage`

## 支持的操作

- 连接：测试 SSH 与远端 CLI（`version --json`）
- 环境信息：`env --json`（主机名、系统、CPU、内存、磁盘可用、部署数）
- 应用列表：`apps list --json`
- 部署 / 升级：`apps deploy <id> [--version x] --json`（id 已存在即升级，失败回滚）
- 生命周期：`apps start|stop|restart|rollback|health --json`
- 日志：`apps logs <id> --lines 200 --json`（弹窗展示）

所有参数都经过 `ServerManagerClient` 的白名单校验（id / version），不接受任意命令字符串。

## 与 app.invoke 的关系

`core/app_core` 的 `server_manager.*` 运行时契约仍然保留，供机器人 / 自动化经 `app.invoke` 调用。它只是不再作为「应用」在应用页展示（`snapshot.json` 已移除该条目，应用页另按 id 兜底过滤）。

## 后续（未实现）

- 移动端只读视图：需要 `lg-server` 存一份服务器/应用状态镜像，鸿蒙端读取，不接 SSH。
- 服务器列表/元数据随账号同步（本地权威、云端镜像）；密钥永不同步。
