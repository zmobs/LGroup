# OpenCode 使用指南

OpenCode 是本机命令行编码助手。DoBuilder 只暴露 `opencode.run` 一个动作：
主终端的大模型负责把用户意图拆成一句明确指令，分身端只校验参数并执行，
**分身端没有大模型**。

## 何时使用

- 需要检索本机代码、阅读文件、做只读分析；
- 用户明确说「用 opencode」或指定了这个应用；
- 目标设备上报中已经有 `opencode`，且状态为就绪。

设备没有安装时，直接告诉用户「该设备未安装 OpenCode」，不要尝试换参数重试。

## 参数

- `instruction`：必填，1–4000 字。写清楚目标与范围，例如「列出 X 项目里所有
  引用 foo 的文件并说明用途」，不要写「帮我看看」。
- `allowedTools`：可选数组，取值只能是 `Read`、`Grep`、`Glob`、`WebSearch`、
  `Edit`、`Write`；缺省用 `Read, Grep, WebSearch`。需要改文件时显式加
  `Edit` / `Write`，不要默认请求写权限，也不要要求执行任意命令。

## 调用流程

1. 先确认设备 `ready`，且 `capabilities` 含 `opencode.run`；
2. 派发后立刻返回 taskId，不要声称已经拿到结果；
3. 结果由 `bot_task_result` / 机器人回复异步回填；预览不够时用
   `task_output(taskId, offset, limit)` 分段读；
4. 写操作会弹设备本机确认卡，拒绝后不要自动重试。

## 限制

- 单次超时 120 秒；超时按失败处理，可让用户决定是否重派。
- 输出上限 8KB；更大的输出走文件通道，模型只看前 2KB 预览 + 文件 id。
- 不支持会话续接；每轮都要给完整指令。
