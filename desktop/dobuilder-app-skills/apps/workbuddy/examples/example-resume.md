# 示例：续接上一次任务

用户：「让 Windows 分身用 WorkBuddy 继续上次的分析。」

前提：owner 已在应用页开启 `--resume`，且设备上报的 `workbuddy.run` 可用。

派发参数：

```json
{
  "app": "workbuddy",
  "action": "workbuddy.run",
  "args": {
    "instruction": "继续上一次的分析，补上遗漏的调用链说明；只读，不要修改文件",
    "allowedTools": ["Read", "Grep"]
  }
}
```

不要传 `session_id` / `--resume` / `-y`；这些由执行端按本机设置决定。
