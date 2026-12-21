# WorkBuddy 使用指南

WorkBuddy 是本机的 AI 工作台，命令行入口是 `codebuddy` / `cbc`。DoBuilder
只暴露 `workbuddy.run`：主终端大模型拆任务，分身端按参数执行，不装配大模型。

## 何时使用

- 用户明确说「用 WorkBuddy / codebuddy」；
- 需要让目标设备执行带上下文的编码或检索任务；
- 目标设备已上报 `workbuddy.run` 且状态就绪。

未安装时直接提示用户，不要换参数重试，也不要编造结果。

## 参数

- `instruction`：必填，1–4000 字，写清目标、范围和期望产物；
- `allowedTools`：可选，只能是 `Read`、`Grep`、`Glob`、`WebSearch`。

## 会话续接

`workbuddy.run` 支持续接，但开关在**本机 owner** 手里：
「应用 → WorkBuddy → 运行选项」里开启 `--resume` 后，执行端会自动带上上一次
`session_id`。模型永远不能传 session id，`-y` 也只能由 owner 开启。
即使开了 `-y`，机器人调用仍要过聊天室确认卡片。

## 调用流程

1. 确认设备就绪并开放 `workbuddy.run`；
2. 派发后返回 taskId，结果异步回填；
3. 预览不足用 `task_output` 分段读；大输出会自动上传成文件；
4. 写操作被拒绝时不要自动重试。

## 限制

- 单次超时 120 秒；输出上限 8KB；
- 不支持模型指定项目目录或任意 CLI 开关；
- 分身只做执行，不做任务拆解。
