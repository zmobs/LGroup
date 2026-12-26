# server-manager（Debian Go + SQLite 部署管理）

`server-manager` 是运行在 Debian 上的独立 Go 服务/CLI，用来管理同一台机器上的多个 Go + SQLite 应用部署。LGroup 侧的人机入口是普通插件 `com.dqq.server_manager`（`lg-plugin/com.dqq.server_manager`，脚本 UI）：桌面主终端通过 SSH 调用远端 CLI，支持多台服务器与每台上的多个受管应用。服务器连接配置与 PEM 私钥保存在个人数据（保险箱）里、归属该插件；插件声明 `vault` / `files` 权限，通过宿主 `vault.*` 与 `server_manager.*` 动作读写，执行 SSH 时由宿主把 PEM 临时落盘（0600）用完即删。

> 2026-12：一级「服务」分区与 `server_manager` 应用页条目已移除；服务器管理回到插件入口。移动端不接 SSH，只读视图属于后续阶段。`core/app_core` 的 `server_manager.*` 运行时契约保留，继续供 `app.invoke`（机器人/自动化）使用。

二进制不经过 LGroup 上传；服务器自己从 GitHub Releases 拉取并校验 SHA256。

## 架构

```text
LGroup 插件 UI
  → 宿主 action: server_manager.*
      → ssh deploy@host sudo -n /usr/local/bin/server-manager ...
          → systemd (serverapp-<id>.service)
          → /var/lib/server-manager/apps/<id>/

LGroup app.invoke
  → server_manager.env / apps_deploy / ...
      → 同一套 server-manager CLI
```

- 插件没有 `network` 权限，也拿不到 SSH key；连接配置由宿主保存，私钥只存路径。
- 管理端口不暴露公网；不需要 HTTP 管理 API。
- 制品库只给服务器只读 token；LGroup 不持有制品库凭据。

## 目录

```text
server_manager/
  cmd/server-manager/main.go
  internal/config          配置
  internal/deploy          manifest / state / 版本目录
  internal/artifact        制品下载与 SHA256
  internal/env             环境探测
  internal/systemd         unit 生成与 systemctl
  internal/service         部署 / 启停 / 回滚 / 自更新
  internal/cli             CLI 与 JSON 输出
  deploy/                  install.sh / sudoers / 示例 manifest
```

## 安装

```bash
# 在 Debian 上
sudo bash deploy/install.sh ./server-manager-linux-amd64
```

安装脚本会创建：

- `/usr/local/bin/server-manager`
- `/etc/server-manager/config.json`
- `/var/lib/server-manager/apps/`
- 系统用户 `server-manager` / `serverapp`
- `/etc/sudoers.d/server-manager`（只允许固定 CLI）

## 配置

```json
{
  "dataDir": "/var/lib/server-manager",
  "appsDir": "/var/lib/server-manager/apps",
  "runUser": "serverapp",
  "artifact": {
    "githubRepo": "dqq/billing",
    "tokenFile": "/etc/server-manager/github_token",
    "baseUrl": ""
  },
  "selfUpdate": {
    "index": "https://github.com/dqq/server-manager/releases/download/server-manager-latest/latest.json"
  }
}
```

- `artifact.tokenFile`：私有仓库只读 token，权限 0600；
- `selfUpdate.index`：server-manager 自身的 `latest.json`；
- `githubRepo` / `baseUrl` 目前只作为提示与后续扩展，实际下载地址由 manifest 或索引给出。

## 部署 manifest

```json
{
  "id": "billing",
  "name": "Billing API",
  "version": "1.2.0",
  "artifact": {
    "index": "https://github.com/dqq/billing/releases/download/server-manager-latest/latest.json"
  },
  "binary": "billing",
  "argv": ["--port", "8081"],
  "env": {
    "PORT": "8081",
    "DB_PATH": "/var/lib/server-manager/apps/billing/current/billing.db"
  },
  "health": {
    "url": "http://127.0.0.1:8081/health",
    "timeoutSeconds": 10
  }
}
```

规则：

- `id`：`^[a-z][a-z0-9_-]{1,40}$`；决定 unit `serverapp-<id>.service`；
- `artifact.index`：按 `linux-amd64` / `linux-arm64` 选择；
- `artifact.url` + `artifact.sha256`：固定版本；此时不支持 `--version`；
- 部署到 `versions/<version>/`，切换 `current` symlink，保留上一版本用于回滚；
- 应用以 `serverapp` 非 root 运行，unit 带 `NoNewPrivileges`、`ProtectSystem=strict`、`ReadWritePaths`。

## CLI

```bash
server-manager version
server-manager env --json
server-manager apps list --json
server-manager apps show billing --json
server-manager apps deploy billing --manifest ./billing.json --json
server-manager apps deploy billing --version 1.2.0 --json
server-manager apps start|stop|restart billing --json
server-manager apps logs billing --lines 200 --json
server-manager apps health billing --json
server-manager apps rollback billing --json
server-manager self-update --json
```

所有命令支持 `--json`；失败返回非零退出码与 `{ok:false,code,message}`。

## LGroup 插件

插件包：`lg-plugin/com.dqq.server_manager/`（`uiKind=script`，`main.js` 只组织界面与调用宿主动作）

- 安装：LGroup「插件管理 → 从文件夹安装」选择该目录，入口在「插件」页；
- 页面内配置 SSH host / port / user / 私钥文件（PEM 存入保险箱）/ known_hosts；
- 环境、部署列表、部署、启停、重启、日志、健康、回滚；
- 不需要 `network` 权限；私钥与连接配置保存在保险箱中归属本插件的条目。

宿主 action 注册在：

- `packages/app_kit/lib/services/plugins/server_manager_actions.dart`
- `packages/app_kit/lib/services/plugins/vault_actions.dart`
- `packages/app_kit/lib/services/plugins/plugin_ui_action_registry.dart`

动作只允许 `com.dqq.server_manager` 插件调用；需要 `vault` 权限（导入私钥另需 `files`）；SSH 使用 `BatchMode=yes` + `StrictHostKeyChecking=yes`。

## app.invoke

`packages/app_core/lib/src/catalog.dart` 注册：

- app id：`server_manager`
- 平台：`linux_64`（`AppPlatforms.linux64`）
- 检测路径：`/usr/local/bin/server-manager`

可用动作：

- 只读：`server_manager.version` / `server_manager.env` / `server_manager.apps_list` / `server_manager.apps_health` / `server_manager.apps_logs`
- 写：`server_manager.apps_deploy` / `server_manager.apps_start` / `server_manager.apps_stop` / `server_manager.apps_restart` / `server_manager.apps_rollback`

写动作走现有 `app.invoke` 写确认/审批；`app.invoke` 是程序入口，不替代插件页的实时刷新。

`AppPlatforms.linux64` 只用于无头执行端的检测与调用，不加入 `AppPlatforms.all`，因此应用页不会出现空的 Linux 安装标签。

## 发布

`.github/workflows/release-server-manager.yml`：

- 触发：`server-manager-v*` tag 或手动；
- 构建 `linux/amd64`、`linux/arm64`；
- 生成 `server-manager-<version>-linux-<arch>`、`.sha256`、`latest.json`；
- 上传 GitHub Release。

被管理应用各自发布二进制与 `latest.json`，在 manifest 中引用即可。

## 安全边界

- 不提供任意 shell / 任意 SQL；只接受固定 CLI 与 manifest；
- 应用以非 root `serverapp` 运行；
- LGroup 只存 SSH 私钥路径，不存密钥内容；
- 插件无网络权限；SSH 目标主机严格校验；
- 制品校验 SHA256，失败不替换；
- 管理 API 不暴露公网。

## 回滚

- 应用：`server-manager apps rollback <id>`；
- server-manager 自身：`self-update` 失败保留旧二进制；必要时手工还原 `/usr/local/bin/server-manager`；
- 数据：升级前备份 `/var/lib/server-manager`；server-manager 不删除各应用数据库。
