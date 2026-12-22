# 示例：续接上一轮分析

用户在北京的 Windows 设备上，希望用 Qoder CN 接着上一轮继续排查工程问题。

前提：owner 已在应用页打开 `--resume`，目标设备已上报 `qodercn.run` 可用。

可以这样发起：

```json
{
  "app": "qodercn",
  "action": "qodercn.run",
  "args": {
    "instruction": "基于上一轮结论继续定位失败的测试，只给出根因与修复建议，不要修改文件。",
    "allowedTools": ["Read", "Grep", "Glob"]
  }
}
```

可返回结果或错误说明；首次调用不需要也不允许模型传 session id。
