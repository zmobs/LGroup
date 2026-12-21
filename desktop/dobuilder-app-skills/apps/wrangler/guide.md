# Cloudflare Wrangler 使用指南

Wrangler 是 Cloudflare Workers / D1 / KV 的官方 CLI，npm 全局包。DoBuilder 暴露
`wrangler.whoami` 与 `wrangler.deploy` 两个动作；主终端的大模型负责拆意图，
分身端只校验并执行，**分身端没有大模型**。

## 何时使用

- 用户要查 Cloudflare 登录账号、确认授权范围；
- 用户明确要求把某个 Workers 项目部署到 Cloudflare；
- 目标设备上报中已经有 `wrangler`，且状态为就绪。

设备未安装时，直接告诉用户「该设备未安装 Wrangler」，不要尝试换参数重试。

## 前置条件

- 本机已装 Node.js（npm 渠道安装 Wrangler 本身也依赖它）；
- 首次使用需在终端执行 `wrangler login` 完成浏览器授权，或预先配置
  `CLOUDFLARE_API_TOKEN` 环境变量；
- `wrangler.deploy` 需要在「应用 → 运行选项」里设置工作目录（含 wrangler.toml
  的项目目录）；未设置或目录不存在时动作直接失败。

## 调用流程

1. `wrangler.whoami` 不接参数，失败时把 stderr 原样反馈（含未登录提示）；
2. `wrangler.deploy` 同样不接参数，部署的就是工作目录里 wrangler.toml 声明的应用；
3. 部署超时 5 分钟；部署属于写操作，会弹设备本机确认卡，拒绝后不要自动重试；
4. 结果由 `bot_task_result` / 机器人回复异步回填。

## 限制

- 动作不接任何模型参数；不能指定路径、环境或命名空间。
- whoami 单次超时 30 秒，deploy 超时 5 分钟；超时按失败处理。
- 输出上限 8KB；更大的输出走文件通道。
- 不支持会话续接；每次部署相互独立。
