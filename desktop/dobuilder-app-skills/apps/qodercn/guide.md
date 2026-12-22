# Qoder CN 使用指南

Qoder CN 是 Qoder 中国的命令行编码智能体，命令入口为 `qodercn` /
`qoderclicn`。LGroup 只暴露 `qodercn.run`，由终端代替模型拼装固定参数，
模型不能传路径或任意开关。

## 何时使用

- 用户明确要求用 Qoder CN / qodercn 分析或处理当前工程；
- 需要在目标设备上以非交互方式执行一条只读分析任务；
- 目标设备已上报 `qodercn.run` 且账号已启用 Qoder CN。
- 未安装或未登录时直接提示用户在目标设备安装并完成登录，不要编造结果。

## 参数

- `instruction`：必填，1–4000 字，写清目标、范围与期望输出；
- `allowedTools`：可选，只读工具集，取值 `Read`、`Grep`、`Glob`、`WebSearch`，
  默认 `Read`、`Grep`、`WebSearch`；
- `model`：可选，模型名称；不填沿用 Qoder CN 本机默认。

## 会话续接

`qodercn.run` 支持续接，但会话开关**只能由 owner 控制**：
在「应用」页 → Qoder CN →「运行选项」里打开 `--resume`，执行端会自动记录
上次返回的 `session_id`。模型不能自行传 session id；远程应用会话由服务端
随任务下发并在下一轮自动续接。

## 权限与工作目录

- 默认以 `--permission-mode dont_ask --allowed-tools <只读工具>` 运行，
  需要确认的操作直接拒绝，不会卡在交互提示上；
- 工作目录只能由绑定工程或 owner 在本机「运行选项」里设置，模型不能传路径；
- 每次调用仍按写操作走设备本机确认卡片。

## 执行流程

1. 确认目标设备已安装并登录 Qoder CN、已上报 `qodercn.run`；
2. 发起 `app.invoke`，等待异步任务结果；
3. 预期结果在任务 `task_output` 的 JSON 中回填，原始输出自动截断上传；
4. 写操作被拒或目录缺失时直接说明原因，不要自动重试绕过。

## 限制

- 单次超时 120 秒，最大输出 8KB；
- 不支持模型指定项目目录（目录由工程或 owner 设置）；
- 本动作只负责执行，不负责安装与登录。
