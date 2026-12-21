# 示例：只读代码检索

用户：「让 Mac 分身用 opencode 看看项目里哪里用了 dispatch_task。」

主终端模型应派发：

```json
{
  "app": "opencode",
  "action": "opencode.run",
  "args": {
    "instruction": "在项目目录里查找所有引用 dispatch_task 的文件，逐个列出路径与用途；只读，不要修改文件",
    "allowedTools": ["Read", "Grep", "Glob"]
  }
}
```

派发后回复用户「已派发，结果稍后回填」，不要编造检索结果。
