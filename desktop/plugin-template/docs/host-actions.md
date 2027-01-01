# LGroup 插件 Host API

> 由 `packages/plugin_core` 的 `kPluginHostActions` 生成，请勿手改。 重新生成：`dart run tool/generate_plugin_sdk.dart`。

## calendar

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `calendar.dataset.fetch` | 读取宿主已验签的日历数据集（holidays / workdays / coverage / timezone）；只允许官方插件调用，网络与验签都在宿主完成。 | `datasetId`<br>`refresh` | `state.dataset`：已验签的数据集对象（id / version / timezone / coverage / holidays / workdays）<br>`state.source`：dataset | — | 仅发布者 com.dobuilder；超时 60s |
| `calendar.workday` | 工作日业务能力（可由插件实现并声明在 manifest.provides）：按 calendarId 区分区域，支持 describe / snapshot / classify。 | `op`<br>`calendarId`<br>`from`<br>`to`<br>`refresh` | `state.calendars`：describe 返回的可用日历列表<br>`state.calendarId`：日历 id<br>`state.days`：snapshot / classify 返回的日期分类映射 | — | 仅发布者 com.dobuilder；超时 30s |

## ui

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `ui.close` | 关闭当前插件页（宿主内建，不需要注册实现）。 | — | `close`：宿主收到后关闭页面 | — | — |
| `ui.cancel` | 取消在途动作或常驻 job（宿主内建）。 | `job`<br>`action`<br>`params` | — | — | — |
| `ui.set_form` | 把参数字段写入 form，用于按钮打开弹窗等纯页面交互（宿主内建）；键名就是字段名，带点的键写嵌套字段。 | — | — | — | — |
| `ui.set_busy` | 设置/清除页面手动忙碌态（宿主内建）。 | `value` | — | — | — |
| `plugin.reload` | 重新加载页面：静态页重跑 onLoad，脚本 UI 重跑 onLoad + render（宿主内建）。 | — | — | — | — |
| `ui.navigate` | 脚本 UI 内打开下一个页面：快照当前页后以新 page/params 重跑 onLoad + render（宿主内建）。 | `page`<br>`params` | — | — | — |
| `ui.back` | 回到上一个页面，恢复它的组件树、state 与 form（宿主内建）。 | — | — | — | — |
| `ui.pick_file` | 弹出系统文件/目录选择器，返回用户选中的路径。 | `title`<br>`extensions`<br>`multiple`<br>`directory`<br>`initialDirectory` | `state.pickedCancelled`：用户是否取消<br>`state.pickedPath`：第一个选中路径<br>`state.pickedPaths`：全部选中路径<br>`state.pickedName`：第一个路径的文件名<br>`state.pickedCount`：选中数量 | files | 超时 600s |
| `ui.save_file` | 弹出系统保存对话框，只返回目标路径，不写文件。 | `title`<br>`fileName`<br>`extensions`<br>`initialDirectory` | `state.pickedCancelled`：用户是否取消<br>`state.pickedPath`：目标路径<br>`state.pickedName`：目标文件名 | files | 超时 600s |

## files

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `files.data.resolve` | 把相对应用数据目录的路径解析为绝对路径（路径不能越出数据目录）；仅官方插件可调用，用于访问随应用升级保留的旧数据目录。 | `relativePath` | `state.path`：解析后的绝对路径<br>`state.exists`：路径是否存在<br>`state.isDirectory`：是否为目录（不存在时为 false） | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `files.data.list` | 列出应用数据目录内某个目录的子项（路径不能越出数据目录）；仅官方插件可调用。 | `relativePath`<br>`recursive` | `state.entries`：数组：name / relativePath / isDirectory / sizeBytes<br>`state.count`：条目数量 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `files.data.rename` | 重命名或移动应用数据目录内的文件/目录（两端都不能越出数据目录）；目标已存在时拒绝。仅官方插件可调用。 | `relativePath`<br>`newRelativePath` | `state.renamed`：是否完成重命名<br>`state.fromRelativePath`：源相对路径<br>`state.toRelativePath`：目标相对路径 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |

## motto

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `motto.load` | 读取座右铭配置。 | — | `form.mottos`：座右铭列表<br>`form.intervalSeconds`：切换间隔（秒）<br>`form.fontFamily`：字体<br>`form.fontSize`：字号 | — | — |
| `motto.status` | 读取座右铭卡片当前轮播到的文案与样式（供卡片 tick 使用）。 | `compact` | `state.motto.empty`：是否还没有座右铭<br>`state.motto.text`：当前轮播到的文案<br>`state.motto.fontFamily`：字体<br>`state.motto.fontSize`：用户设置的字号（卡片空间不足时自动缩放）<br>`state.motto.intervalSeconds`：切换间隔（秒） | — | — |
| `motto.save` | 保存座右铭配置。 | `mottos`<br>`intervalSeconds`<br>`fontFamily`<br>`fontSize` | `toast`：“已保存”<br>`close`：保存后关闭页面 | — | — |

## network

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `network.public_ip` | 查询公网出口 IP 与局域网地址（只读）。 | — | `state.publicIp`：公网 IP<br>`state.location`：归属地<br>`state.isp`：运营商<br>`state.source`：数据来源<br>`state.localAddresses`：局域网地址列表 | network | — |
| `network.load` | 刷新公网 IP、局域网地址与历史记录。 | — | `state.publicIp`：公网 IP<br>`state.publicSummary`：归属地/运营商摘要<br>`state.publicError`：公网 IP 查询失败原因<br>`state.local`：局域网地址列表<br>`state.history`：历史记录列表 | network | — |
| `network.clear_history` | 清空本机保存的 IP 查看历史。 | — | `state.history`：空列表<br>`state.historyCount`：0 | — | — |

## system_info

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `system_info.load` | 读取系统信息刷新间隔。 | — | `form.intervalSeconds`：刷新间隔（秒） | — | — |
| `system_info.save` | 保存系统信息刷新间隔（1~60 秒）。 | `intervalSeconds` | `toast`：“已保存”<br>`close`：保存后关闭 | — | — |

## js_console

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `js_console.load` | 读取 JS 控制台当前会话输出与历史命令。 | — | `state.lines`：输出行（最近 300 行，含 text / tone）<br>`state.history`：历史命令（最近 50 条，最新在前）<br>`state.statusText`：当前会话状态提示<br>`state.continuation`：是否处于续行输入<br>`state.prompt`：当前提示符 > 或 ...<br>`form.input`：输入框内容 | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `js_console.submit` | 提交一行（或多行）JavaScript；括号/引号未闭合时进入续行。 | `input` | `state.lines`：执行后的输出行<br>`state.history`：更新后的历史命令<br>`state.continuation`：是否进入续行输入<br>`form.input`：清空输入框 | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `js_console.clear` | 清空 JS 控制台输出（保留运行时与历史命令）。 | — | `state.lines`：空列表<br>`state.lineCount`：0 | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `js_console.reset` | 销毁当前 QuickJS 运行时并重建会话，变量和函数丢失。 | — | `state.lines`：包含「会话已重置」提示的输出行<br>`state.continuation`：是否处于续行输入 | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `js_console.recall` | 把一条历史命令回填到输入框。 | `text` | `form.input`：回填后的输入内容 | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## qr

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `qr.generate` | 在本机生成二维码 PNG data URL。 | `text` | `state.qrImage`：data:image/png;base64,...<br>`state.qrText`：生成时使用的文本 | — | — |
| `qr.save` | 把文本重新渲染成 PNG 并弹出保存对话框。 | `text` | `toast`：保存结果提示 | files | — |

## web_bookmarks

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `web_bookmarks.load` | 读取全部网址收藏。 | — | `state.bookmarks`：收藏列表<br>`state.rows`：按分组拍平的列表行（含表头与图标 data URL）<br>`state.count`：数量<br>`state.groupCount`：分组数量<br>`state.empty`：是否为空 | — | — |
| `web_bookmarks.save` | 新增或修改一条网址收藏。 | `id`<br>`title`<br>`url`<br>`group` | `state.bookmarks`：更新后的列表<br>`state.rows`：按分组拍平的列表行（含表头）<br>`form`：清空编辑表单并收起弹窗 | — | 超时 30s |
| `web_bookmarks.delete` | 删除一条网址收藏。 | `id` | `state.bookmarks`：更新后的列表 | — | — |
| `web_bookmarks.open` | 用系统默认浏览器打开一条收藏。 | `id` | — | — | — |
| `web_bookmarks.select` | 把一条收藏载入编辑表单。 | `id` | `form.editOpen`：置 true，交给 dialog.bind 打开弹窗<br>`form.editId`：正在编辑的 id<br>`form.title`：标题<br>`form.url`：网址<br>`form.group`：分组名 | — | — |
| `web_bookmarks.reset` | 清空新增/编辑表单。 | — | `form`：空表单 | — | — |

## opencode

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `opencode_tool.load` | 读取 OpenCode 额度插件页配置（含额度 Key 状态）。 | — | `form.apiKey`：已保存的 Key<br>`form.hasApiKey`：是否已保存 Key<br>`form.uninstall`：清理时是否卸载<br>`form.customPaths`：自定义数据目录<br>`form.reinstallCommand`：重装命令 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `opencode_quota.load` | 读取 OpenCode 额度查询配置。 | — | `form.apiKey`：已保存的 Key<br>`form.hasApiKey`：是否已保存 Key | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `opencode_quota.save` | 保存 OpenCode 额度 Key，并顺带查询一次。 | `apiKey`<br>`close` | `form.hasApiKey`：是否已保存 Key | — | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## app_traces

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `app_traces.load` | 读取应用清理设置。 | — | `form.uninstall`：是否卸载<br>`form.customPaths`：自定义目录<br>`form.reinstallCommand`：重装命令 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `app_traces.save_settings` | 保存应用清理设置。 | `customPaths`<br>`reinstallCommand` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `app_traces.scan` | 按插件清理规则扫描应用数据与缓存。 | `customPaths` | `state.locations`：扫描到的位置<br>`state.existsCount`：存在的目录数<br>`state.totalBytes`：总大小 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 300s |
| `app_traces.clean` | 清理扫描到的应用数据，可选卸载。 | `customPaths`<br>`uninstall` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 600s |
| `app_traces.kill_processes` | 结束占用的应用进程。 | — | — | process | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `app_traces.reinstall` | 执行插件配置的重装命令。 | `reinstallCommand` | — | process | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 960s |

## cleaner

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `cleaner.scan` | 扫描全部清理项并返回可清理大小。 | — | `state.categories`：清理项列表<br>`state.totalBytes`：总大小<br>`state.totalFiles`：总文件数<br>`form.selected`：默认勾选状态 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 300s |
| `cleaner.clean` | 清理选中的项目，完成后重新扫描。 | `ids`<br>`selection` | `state.lastFreedBytes`：本次释放字节数<br>`state.lastFailed`：失败项数<br>`state.categories`：刷新后的列表 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 900s |

## hosts

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `hosts.load` | 读取并解析系统 hosts 文件。 | — | `state.entries`：hosts 条目<br>`state.elevated`：是否有管理员权限<br>`form.text`：原始文本 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `hosts.save` | 把编辑器文本写入系统 hosts 文件。 | `text` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 600s |
| `hosts.apply` | 按条目操作（新增/修改/启停/删除）更新 hosts。 | `op`<br>`entry`<br>`enabled`<br>`ip`<br>`hostnames`<br>`comment`<br>`text` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## startup

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `startup.load` | 列出注册表 Run 与启动文件夹里的登录启动项。 | — | `state.items`：启动项列表<br>`state.count`：数量 | process | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `startup.set_enabled` | 启用或停用一个启动项。 | `item`<br>`enabled` | — | process | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `startup.delete` | 删除一个启动项。 | `item` | — | process | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `startup.add` | 新增一个登录启动项。 | `name`<br>`command`<br>`scope` | — | process | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `startup.copy_command` | 复制某个启动项的启动命令到剪贴板。 | `item` | — | clipboard | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `startup.export` | 把当前启动项列表导出成文本文件。 | — | `toast`：导出结果提示 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 600s |

## input

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `input.keyboard.start` | 开始全局键盘捕获，返回会话 id 与按键状态通道。仅 Windows、仅插件页前台（声明式或脚本 UI）。 | — | `state.sessionId`：捕获会话 id<br>`state.captureSession`：与 sessionId 相同的便捷字段<br>`state.pressedCount`：当前按下的键数 | audio.output、input.keyboard | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `input.keyboard.stop` | 停止全局键盘捕获并归还系统键盘。 | `id` | — | input.keyboard | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `input.keyboard.diagnostics` | 读取捕获会话的原生运行快照。 | `id` | — | input.keyboard | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## audio

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `audio.synth.start` | 打开（或复用）合成音频设备，与键盘捕获共用同一套音源。 | `volume`<br>`instrument` | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `audio.synth.stop` | 关闭合成音频设备；捕获期间原生层会忽略。 | — | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.synth.note_on` | 播放一个音符（不经过键盘钩子）。 | `vk`<br>`scan`<br>`volume` | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.synth.note_off` | 停止一个音符；当前原生音源为一次性采样，保留该动作用于以后的可持续音色。 | `vk` | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.synth.set_instrument` | 切换合成音色。 | `instrument` | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.synth.set_volume` | 设置合成音量。 | `volume` | — | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.sequence.play` | 播放一段音符序列，并在任务中心登记执行记录；支持进度与取消。 | `notes`<br>`bpm`<br>`instrument`<br>`volume`<br>`label` | `state.runId`：序列 runId<br>`state.taskId`：任务中心记录 id<br>`state.noteCount`：音符数<br>`state.durationMs`：预计总时长 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `audio.sequence.stop` | 停止当前插件或指定 runId 的音频序列。 | `runId` | `state.stoppedCount`：停止数量 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.sequence.status` | 查询当前插件的音频序列进度。 | — | `state.runs`：正在播放的序列列表<br>`state.count`：数量 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## browser

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `browser.status` | 查询宿主内置浏览器是否可用及其渲染引擎（Windows WebView2 / macOS WKWebView）。 | — | `state.supported`：当前平台是否有可用的系统 WebView 运行时<br>`state.platform`：宿主平台 id（windows / macos / linux）<br>`state.engine`：渲染引擎名（WebView2 / WKWebView）；不可用时为空<br>`state.version`：引擎版本；未知时为空<br>`state.message`：面向用户的状态说明<br>`state.cefComponentInstalled`：可选 CEF 内核组件是否已安装<br>`state.cefComponentSupported`：当前平台是否有可用的 CEF 组件产物<br>`state.cefComponentVersion`：CEF 组件版本；目录未就绪时省略<br>`state.cefAvailable`：CEF 组件布局完整且原生桥接探测可用时为 true | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.open` | 打开一个 http/https 地址：优先路由到已安装的 browser.open 能力提供者（多个时由用户选择），没有插件提供者时使用内置浏览器窗口；内置浏览器在 CEF 可选组件已安装且原生桥接可用时优先走 CEF 内核，否则回退系统 WebView（WebView2 / WKWebView）；同一插件重复调用会替换旧窗口，资料目录按插件隔离。 | `url`<br>`title`<br>`userAgent`<br>`cookies`<br>`engine` | `state.opened`：是否已打开<br>`state.url`：规范化后的地址<br>`state.title`：窗口标题<br>`state.engine`：实际使用的渲染引擎 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.close` | 关闭当前插件打开的内置浏览器窗口；未打开时返回 false。 | — | `state.closed`：是否真的关闭了一个窗口 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.eval` | 在当前插件的内置浏览器页面中执行 JavaScript 并返回结果。 | `script` | `state.result`：执行结果；对象/数组会序列化为 JSON 字符串<br>`state.type`：结果类型名 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.navigate` | 让当前插件的内置浏览器页面跳转到指定 http/https 地址。 | `url` | `state.navigated`：是否已发起跳转<br>`state.url`：规范化后的地址 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.history` | 控制当前插件内置浏览器页面后退、前进或刷新。 | `op` | `state.op`：执行的操作<br>`state.navigated`：是否已发起页面导航 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.url` | 读取当前插件内置浏览器页面地址。 | — | `state.url`：当前页面地址；未就绪时为空 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.state` | 读取当前插件内置浏览器会话的状态快照（地址、标题、加载中、能否前进后退）；尚未打开时 opened=false。 | — | `state.opened`：浏览器窗口是否已打开<br>`state.url`：当前页面地址<br>`state.title`：当前页面标题<br>`state.isLoading`：页面是否正在加载<br>`state.canGoBack`：当前是否可以后退<br>`state.canGoForward`：当前是否可以前进 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.ua` | 读取或设置当前插件内置浏览器的 User-Agent。 | `userAgent` | `state.userAgent`：当前 User-Agent<br>`state.updated`：本次是否修改过 User-Agent | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.cookies` | 读取、设置或删除当前插件内置浏览器在指定地址下的 Cookie。 | `op`<br>`url`<br>`name`<br>`value`<br>`domain`<br>`path` | `state.cookies`：list 时返回的 Cookie 列表<br>`state.changed`：set 时是否写入成功<br>`state.deleted`：delete 时是否删除成功<br>`state.cleared`：clear 时是否清理成功 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.cef.status` | 查询可选 CEF 浏览器内核组件是否已安装、版本与磁盘占用；未安装时页面据此渲染安装引导。 | — | `state.componentId`：组件 id（cef）<br>`state.componentVersion`：已安装或待安装的版本<br>`state.installed`：是否已安装且入口可用<br>`state.supported`：当前平台是否有可用产物<br>`state.sizeBytes`：产物大小（字节）；0 表示定义里没写<br>`state.executable`：入口文件名（不含安装目录）<br>`state.message`：面向用户的状态说明<br>`state.runtimeDir`：内核运行目录（相对安装根）<br>`state.runtimeReady`：库文件与资源目录是否齐全<br>`state.missingPaths`：内核缺失的关键文件/目录相对路径列表 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.cef.install` | 安装可选 CEF 浏览器内核组件：sha256 校验后解包，已装同一版本时直接返回。 | — | `state.installed`：安装完成后恒为 true<br>`state.componentVersion`：安装到的版本<br>`state.installDir`：安装目录<br>`state.installProgress`：进度百分比<br>`state.runtimeDir`：内核运行目录（相对安装根）<br>`state.runtimeReady`：库文件与资源目录是否齐全<br>`state.missingPaths`：内核缺失的关键文件/目录相对路径列表 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 600s |
| `browser.network` | 读取或清空内置浏览器捕获到的网络请求记录：Windows/macOS 通过页面内 fetch / XHR 钩子记录 URL、方法、请求头、请求体、状态码与响应体（截断保存）；Windows 另包含原生请求回调的 URL、方法、请求头与跳转信息。 | `op`<br>`urlContains`<br>`method` | `state.supported`：当前平台是否支持请求捕获<br>`state.count`：list 时过滤后的记录条数<br>`state.totalCount`：list 时的记录总条数<br>`state.entries`：list 时的请求记录列表<br>`state.cleared`：clear 时是否已清空 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.screenshot` | 截取当前插件内置浏览器页面的部分区域：可传 CSS 选择器截取元素，或传 rect（视口 CSS 像素坐标）截取指定矩形；返回 base64 PNG。 | `selector`<br>`rect` | `state.imageBase64`：PNG 图片的 base64 数据<br>`state.mimeType`：图片 MIME 类型<br>`state.selector`：按选择器截图时回显选择器<br>`state.rect`：按矩形截图时回显矩形 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.session.open` | 打开一个无头（CEF windowless）浏览器自动化会话并返回 sessionId；会话按调用插件隔离，默认使用临时资料目录，空闲超时自动回收。 | `url`<br>`viewportWidth`<br>`viewportHeight`<br>`userAgent`<br>`cookies`<br>`ephemeral` | `state.sessionId`：新会话句柄，后续 browser.page.* 动作都带上它<br>`state.url`：规范化后的地址<br>`state.engine`：渲染引擎（CEF）<br>`state.headless`：恒为 true<br>`state.ephemeral`：是否临时资料目录<br>`state.viewportWidth`：有效视口宽度<br>`state.viewportHeight`：有效视口高度 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.session.close` | 关闭指定的无头浏览器自动化会话并清理临时资料目录。 | `sessionId` | `state.closed`：是否已关闭 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.session.list` | 列出当前插件仍打开的无头浏览器自动化会话。 | — | `state.count`：会话数量<br>`state.sessions`：会话列表：sessionId / ephemeral / viewportWidth / viewportHeight | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.page.goto` | 让无头会话跳转到 http/https 地址，并按 waitUntil 等待页面就绪（load 默认 / domcontentloaded / networkidle / none）。 | `sessionId`<br>`url`<br>`waitUntil`<br>`timeoutMs` | `state.url`：跳转后的当前地址<br>`state.title`：页面标题<br>`state.waitUntil`：实际使用的等待条件 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 70s |
| `browser.page.evaluate` | 在无头会话的当前页面中执行 JavaScript 并返回结果。 | `sessionId`<br>`script` | `state.result`：执行结果；对象/数组会序列化为 JSON 字符串<br>`state.type`：结果类型名 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.page.wait_for` | 轮询等待 CSS 选择器出现，或等待 JavaScript 表达式返回真值。 | `sessionId`<br>`selector`<br>`function`<br>`timeoutMs` | `state.matched`：恒为 true（超时返回失败）<br>`state.selector`：按选择器等待时回显<br>`state.function`：按表达式等待时回显 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 70s |
| `browser.page.click` | 点击页面元素：按 CSS 选择器查找，或按可见文本查找按钮/链接；可传 waitFor 在点击后等待某个选择器出现。 | `sessionId`<br>`selector`<br>`text`<br>`waitFor`<br>`timeoutMs` | `state.clicked`：恒为 true（未找到返回失败）<br>`state.selector`：按选择器点击时回显<br>`state.text`：按文本点击时回显 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 70s |
| `browser.page.fill` | 向输入框/文本域/contenteditable 元素填写值并触发 input/change 事件。 | `sessionId`<br>`selector`<br>`value` | `state.filled`：恒为 true（未找到返回失败）<br>`state.selector`：回显选择器 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.page.content` | 读取页面或指定元素的 HTML 或文本内容。 | `sessionId`<br>`selector`<br>`textOnly` | `state.found`：指定选择器是否命中（整页时恒为 true）<br>`state.content`：HTML 或文本内容<br>`state.selector`：回显选择器<br>`state.textOnly`：回显 textOnly | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.page.screenshot` | 对无头会话页面截图：可传 CSS 选择器截取元素、rect 截取区域，省略时截取整个视口；返回 base64 PNG。 | `sessionId`<br>`selector`<br>`rect` | `state.imageBase64`：PNG 图片的 base64 数据<br>`state.mimeType`：图片 MIME 类型<br>`state.selector`：按选择器截图时回显<br>`state.rect`：按矩形截图时回显 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `browser.page.cookies` | 读取、设置、删除或清空无头会话在指定地址下的 Cookie。 | `sessionId`<br>`op`<br>`url`<br>`name`<br>`value`<br>`domain`<br>`path` | `state.url`：实际操作的地址<br>`state.count`：list 时的 Cookie 数量<br>`state.cookies`：list 时的 Cookie 列表<br>`state.changed`：set 是否成功<br>`state.deleted`：delete 是否成功<br>`state.cleared`：clear 是否成功 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `browser.page.network` | 读取或清空无头会话通过 CDP Network 域捕获到的网络请求记录（含请求头/请求体/状态码/响应体截断 64KB，可按 URL 子串与方法过滤）。 | `sessionId`<br>`op`<br>`urlContains`<br>`method` | `state.supported`：当前平台是否支持请求捕获<br>`state.count`：list 时过滤后的记录条数<br>`state.totalCount`：list 时的记录总条数<br>`state.entries`：list 时的请求记录列表<br>`state.cleared`：clear 时是否已清空 | component.browser | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## media

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `media.ffmpeg.status` | 查询当前媒体提供者（有插件提供者时由用户选择，默认内置 ffmpeg 组件）是否已安装、版本与磁盘占用；未安装时页面据此渲染安装引导。 | — | `state.componentId`：组件 id（ffmpeg）<br>`state.componentVersion`：已安装或待安装的版本<br>`state.installed`：是否已安装且入口可用<br>`state.supported`：当前平台是否有可用产物<br>`state.sizeBytes`：产物大小（字节）；0 表示定义里没写<br>`state.executable`：入口文件名（不含安装目录） | component.media | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `media.ffmpeg.install` | 通过当前媒体提供者安装 ffmpeg 组件（默认内置组件：sha256 校验后解包，已装同一版本时直接返回）。 | — | `state.installed`：安装完成后恒为 true<br>`state.componentVersion`：安装到的版本<br>`state.installDir`：安装目录 | component.media | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 600s |
| `media.probe` | 通过当前媒体提供者（有插件提供者时由用户选择，默认内置 ffprobe）读取媒体文件的容器、流与时长，返回结构化 JSON；只读。 | `input` | `state.format`：容器信息（format_name / duration / size）<br>`state.streams`：视频/音频/字幕流列表<br>`state.durationSec`：总时长（秒） | component.media、files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `media.transcode.start` | 通过当前媒体提供者启动一次转码/重封装任务并立即返回 job id；有插件提供者时由用户选择，后续 status/cancel 回到启动它的提供者。进度通过 job.report 推送，取消用 ui.cancel。参数结构化白名单，宿主拼 argv，不接受任意命令行参数。 | `input`<br>`output`<br>`copy`<br>`startSec`<br>`durationSec`<br>`videoCodec`<br>`audioCodec`<br>`crf`<br>`preset`<br>`scale` | `state.transcodeJobId`：本次任务的 job id<br>`state.transcodeProgress`：进度百分比（0~100，未知时为 -1）<br>`state.transcodeTotalMs`：输入总时长（毫秒）；0 表示未知<br>`state.videoEncoder`：探测后实际选中的视频编码器（只重封装时为空）<br>`state.audioEncoder`：探测后实际选中的音频编码器（只重封装时为空） | component.media、files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `media.transcode.status` | 查询转码任务进度（由启动该任务的提供者执行）：百分比、已处理时长、倍速与是否结束。 | `jobId` | `state.found`：宿主是否还持有该任务<br>`state.progress`：百分比（0~100，未知时为 -1）<br>`state.outTimeMs`：已处理时长（毫秒）<br>`state.speed`：编码倍速，如 1.42x<br>`state.done`：是否已结束 | component.media | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `media.transcode.cancel` | 取消转码任务（由启动该任务的提供者执行）；已写出的半成品输出需要调用方自行清理。 | `jobId` | `state.cancelled`：是否发出了取消信号 | component.media | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## native

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `native.start` | 启动或复用一个插件自带的 sidecar 进程，并打开宿主会话。 | — | `state.sessionId`：原生会话 id<br>`state.pid`：sidecar 进程 pid<br>`state.running`：是否已启动 | native | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `native.call` | 向当前原生 sidecar 发送一条命令并等待响应。 | `command`<br>`params`<br>`id` | `state.response`：sidecar 返回的 state<br>`state.running`：命令执行后是否仍在运行 | native | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `native.stop` | 关闭原生会话并停止 sidecar 进程。 | `id` | — | native | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 60s |
| `native.status` | 读取原生 sidecar 的运行诊断。 | `id` | `state.running`：sidecar 是否在运行<br>`state.diagnostics`：sidecar 返回的诊断对象 | native | 仅发布者 com.dobuilder；需 market 及以上安装来源 |

## sqlite

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `sqlite.open` | 打开用户选中的 SQLite 文件并建立插件会话。 | `path` | `state.sessionId`：会话 id<br>`state.dbPath`：数据库路径<br>`state.tables`：表列表 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.close` | 关闭数据库会话。 | `id` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.tables` | 重新读取表列表。 | `id` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.table` | 读取一张表的列与分页数据。 | `id`<br>`table`<br>`page` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.page` | 上一页 / 下一页。 | `id`<br>`table`<br>`page`<br>`direction` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.row.load` | 读取一行到编辑表单。 | `id`<br>`table`<br>`rowid` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.row.blank` | 为新增打开空白行表单。 | `id`<br>`table` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.row.insert` | 插入一行并刷新当前页。 | `id`<br>`table`<br>`values`<br>`page` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.row.update` | 按 rowid 更新一行。 | `id`<br>`table`<br>`rowid`<br>`values`<br>`page` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.row.delete` | 按 rowid 删除一行。 | `id`<br>`table`<br>`rowid`<br>`page` | — | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |
| `sqlite.exec` | 执行原始 SQL（页面必须二次确认）。 | `id`<br>`sql` | `state.sqlKind`：select / mutate<br>`state.sqlColumns`：结果列<br>`state.sqlRows`：结果行<br>`state.sqlAffected`：影响行数 | files | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 120s |

## server_manager

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `server_manager.config.get` | 读取保险箱里当前插件名下第一条服务器连接配置（不含私钥明文）。 | — | `form.entryId`：保险箱条目 id<br>`form.host`：主机<br>`form.user`：用户<br>`form.port`：端口<br>`form.identityFile`：私钥路径<br>`form.knownHostsFile`：known_hosts 路径<br>`form.remoteBinary`：远端 CLI 路径<br>`form.hasPrivateKey`：是否保存了 PEM 私钥内容 | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.config.set` | 把 SSH 连接配置写入保险箱（当前插件名下条目）。 | `entryId`<br>`title`<br>`host`<br>`user`<br>`port`<br>`identityFile`<br>`privateKey`<br>`knownHostsFile`<br>`remoteBinary` | — | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.identity.import` | 读取用户选中的私钥文件内容（校验 PEM 完整性），供写入保险箱。 | `path` | `state.privateKey`：PEM 私钥内容 | files、vault | 仅 com.dqq.server_manager；超时 30s |
| `server_manager.ping` | 探测远端 CLI 是否可用。 | `entryId` | — | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.env` | 读取远端环境信息。 | `entryId` | — | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.apps.list` | 列出远端受管应用。 | `entryId` | — | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.apps.show` | 查看单个应用详情。 | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 60s |
| `server_manager.apps.deploy` | 部署指定版本。 | `entryId`<br>`id`<br>`version` | — | vault | 仅 com.dqq.server_manager；超时 600s |
| `server_manager.apps.start` | 应用生命周期：start。 | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 300s |
| `server_manager.apps.stop` | 应用生命周期：stop。 | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 300s |
| `server_manager.apps.restart` | 应用生命周期：restart。 | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 300s |
| `server_manager.apps.rollback` | 应用生命周期：rollback。 | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 600s |
| `server_manager.apps.logs` | 读取应用日志。 | `entryId`<br>`id`<br>`lines` | — | vault | 仅 com.dqq.server_manager；超时 120s |
| `server_manager.apps.health` | Read managed app health. | `entryId`<br>`id` | — | vault | 仅 com.dqq.server_manager；超时 120s |

## gsm

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `gsm.config.get` | Read go-server-manager connection config. | — | `form.serverUrl`：server url<br>`form.appId`：app id<br>`form.keyVersion`：key version<br>`form.key`：base64 aes-256 key<br>`form.configured`：whether configured | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.config.set` | Save go-server-manager connection config. | `serverUrl`<br>`appId`<br>`keyVersion`<br>`key`<br>`insecureTls`<br>`timeoutSeconds` | — | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.ping` | Verify connection and admin key. | — | — | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.status` | Read machine status and managed apps. | — | `state.machine`：machine status<br>`state.apps`：managed apps<br>`state.version`：manager version | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.apps.list` | List managed apps. | — | — | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.apps.get` | Read one managed app. | `id` | — | network | 仅 com.dobuilder.server_manager；超时 30s |
| `gsm.apps.create` | Create a managed app from the bundled template. | `id`<br>`name`<br>`port` | — | network | 仅 com.dobuilder.server_manager；超时 600s |
| `gsm.apps.delete` | Delete a managed app. | `id`<br>`keepData` | — | network | 仅 com.dobuilder.server_manager；超时 300s |
| `gsm.apps.start` | Managed app lifecycle: start. | `id` | — | network | 仅 com.dobuilder.server_manager；超时 300s |
| `gsm.apps.stop` | Managed app lifecycle: stop. | `id` | — | network | 仅 com.dobuilder.server_manager；超时 300s |
| `gsm.apps.restart` | Managed app lifecycle: restart. | `id` | — | network | 仅 com.dobuilder.server_manager；超时 300s |
| `gsm.apps.rotate` | Rotate the app encryption key. | `id`<br>`revokePrevious` | — | network | 仅 com.dobuilder.server_manager；超时 300s |
| `gsm.apps.logs` | Read managed app logs. | `id`<br>`lines` | — | network | 仅 com.dobuilder.server_manager；超时 120s |

## vault

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `vault.status` | 查看保险箱解锁状态与当前插件名下的条目数量（不需解锁也能调用）。 | — | `state.unlocked`：保险箱是否已解锁<br>`state.entryCount`：当前插件创建的条目数量；未解锁时为 0 | vault | — |
| `vault.entries.list` | 列出当前插件名下的保险箱条目摘要（不含密钥项明文）。 | — | `state.entries`：条目摘要数组：id / title / username / website / group / notes / optionKeys / options（非密钥项）/ updatedAt<br>`state.unlocked`：保险箱是否已解锁 | vault | — |
| `vault.entry.get` | 读取当前插件名下的一条保险箱条目；密钥项默认打码，需显式 includeSecrets 才返回明文。 | `id`<br>`includeSecrets` | `state.entry`：条目详情（options 里密钥项在未包含明文时 value 为空、hidden 为 true） | vault | — |
| `vault.entry.save` | 新建或更新当前插件名下的保险箱条目；新条目自动归属调用插件。 | `id`<br>`title`<br>`username`<br>`website`<br>`group`<br>`notes`<br>`options` | `state.entry`：保存后的条目详情 | vault | — |
| `vault.entry.delete` | 删除当前插件名下的一条保险箱条目。 | `id` | `state.deleted`：是否已删除 | vault | — |
| `vault.store.get` | 读取当前插件专属保险箱存储里的一个 key 的文本值。 | `key` | `state.found`：是否存在该 key<br>`state.value`：文本值；不存在时为空串 | vault.store | — |
| `vault.store.set` | 写入当前插件专属保险箱存储的 key-value 文本（新建或覆盖）。 | `key`<br>`value` | `state.saved`：是否已保存 | vault.store | — |
| `vault.store.delete` | 删除当前插件专属保险箱存储里的一个 key。 | `key` | `state.deleted`：是否已删除 | vault.store | — |
| `vault.store.list` | 列出当前插件专属保险箱存储的 key 摘要（只含 key / 大小 / 时间，不含值）。 | — | `state.entries`：条目摘要数组：key / valueBytes / createdAt / updatedAt<br>`state.unlocked`：保险箱是否已解锁 | vault.store | — |
| `vault.key.generate` | 为当前插件生成一条身份依据（Ed25519 密钥对）；只返回公钥与指纹，私钥留在宿主持有。 | `label`<br>`target`<br>`targetKind`<br>`requireConfirm` | `state.key`：身份依据公开字段：id / label / target / targetKind / publicKey / fingerprint / requireConfirm / createdAt / updatedAt | vault.key | — |
| `vault.key.list` | 列出当前插件名下的身份依据公开字段（绝不含私钥）。 | — | `state.keys`：身份依据公开字段数组<br>`state.unlocked`：保险箱是否已解锁 | vault.key | — |
| `vault.key.sign` | 用当前插件名下某条身份依据的私钥对挑战串签名；私钥不出宿主，需要确认时由宿主弹窗。 | `id`<br>`challenge` | `state.id`：身份依据 id<br>`state.algorithm`：签名算法（Ed25519）<br>`state.signature`：对 challenge 的 base64 签名<br>`state.publicKey`：对应公钥<br>`state.fingerprint`：公钥指纹<br>`state.signedAt`：签名时间（UTC ISO8601） | vault.key | — |
| `vault.key.delete` | 删除当前插件名下的一条身份依据。 | `id` | `state.deleted`：是否已删除 | vault.key | — |

## clipboard

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `clipboard.write` | 把文本写入系统剪贴板。 | `text` | `state.copied`：是否已写入 | clipboard | — |

## library

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `library.status` | 查看资料库中当前插件导入的条目数量与分类分布（不需解锁保险箱）。 | — | `state.itemCount`：当前插件导入的条目数<br>`state.totalItemCount`：资料库全部条目数（未声明 library.shared 时等于 itemCount）<br>`state.buckets`：当前插件条目按分类桶计数：photo/video/document/attachment | library | — |
| `library.items.list` | 分页列出资料库条目；默认只返回当前插件拥有的条目（scope=own，含本插件沙盒私有条目），scope=shared 可读用户共享资料库的条目，scope=all 合并两者；scope 非 own 时必须额外声明 library.shared 权限；返回不透明 library://item/<id> 地址，不含本地文件路径。 | `bucket`<br>`mediaKind`<br>`extension`<br>`query`<br>`favorite`<br>`scope`<br>`limit`<br>`offset` | `state.items`：条目数组：id / uri / bucket / extension / mediaKind / fileName / mime / sizeBytes / width / height / durationMs / takenAt / importedAt / note / favorite / folderId / owned / visibility（private/shared）<br>`state.total`：过滤后的总条数<br>`state.count`：当前页条数<br>`state.offset`：当前偏移量<br>`state.hasMore`：是否还有下一页 | library | 超时 60s |
| `library.item.get` | 按条目 id 或 library://item/<id> 读取单条元数据；其他插件独占的条目不可见，读取用户共享条目需额外声明 library.shared。 | `id`<br>`uri` | `state.item`：条目详情，字段同 library.items.list 的元素 | library | — |
| `library.item.import` | 把用户选中（ui.pick_file）的文件或目录导入当前插件的私有沙盒（资料库内 plugins/<pluginId>/ 目录）并归当前插件所有，默认 visibility=private，不出现在用户资料库默认视图；.ncm 会先解密成 mp3/flac 再入库；同内容命中共享资料库时直接复用该条目（不改归属），命中本插件沙盒时视为重复，不会复制第二份；后续只能更新或删除本插件拥有的条目，分享到资料库请用 library.item.share。 | `paths` | `state.added`：新增条数<br>`state.duplicates`：命中已有条目数<br>`state.skipped`：跳过数<br>`state.failed`：失败数<br>`state.hasChanges`：是否发生变化<br>`state.summary`：导入结果摘要<br>`state.items`：涉及条目数组（字段同 library.items.list，owned 表示是否归当前插件）<br>`state.errors`：逐项失败原因 | files、library | 超时 600s |
| `library.item.update` | 修改当前插件导入的资料库条目元数据（文件名 / 备注 / 收藏）；共享条目只读。 | `id`<br>`uri`<br>`fileName`<br>`note`<br>`favorite` | `state.item`：更新后的条目详情 | library | — |
| `library.item.delete` | 删除当前插件导入的一条资料库条目并移除对象文件；必须显式传 confirm: true，且被日记引用的条目会被拒绝删除。 | `id`<br>`uri`<br>`confirm` | `state.deleted`：是否已删除<br>`state.id`：被删除的条目 id | library | 需二次确认 |
| `library.item.share` | 把当前插件沙盒里的私有条目分享到用户资料库：对象文件从插件沙盒目录搬到共享库，条目变为 shared，其他声明 library.shared 的插件随后可只读访问；共享库已有相同内容时拒绝。 | `id`<br>`uri` | `state.item`：分享后的条目详情（visibility 为 shared） | library | — |
| `library.item.unshare` | 把当前插件分享过的共享条目收回为私有：对象文件搬回该插件沙盒目录，其他插件不再可见；只能操作由本插件分享的条目。 | `id`<br>`uri` | `state.item`：收回后的条目详情（visibility 为 private） | library | — |
| `library.folders.list` | 只读列出用户资料库文件夹树（插件不能新建、改名或删除文件夹）；需要额外声明 library.shared 权限。 | — | `state.folders`：文件夹数组：id / name / note / coverItemId / sortOrder / parentId / createdAt / updatedAt<br>`state.count`：文件夹数量 | library | — |
| `library.item.metadata` | 读取资料库音频条目的标签（标题/歌手/专辑/时长/码率）与歌词；歌词优先取音频内嵌内容，其次读取原文件同目录同名 .lrc；读取用户共享条目需额外声明 library.shared。 | `id`<br>`uri` | `state.metadata`：标签对象：title / artist / album / albumArtist / durationMs / bitrate / sampleRate<br>`state.lyrics`：歌词行数组：timeMs / text；无歌词为空数组<br>`state.lyricSource`：歌词来源：embedded / sidecar / 空字符串<br>`state.coverUri`：内嵌封面的不透明短地址 library-cover://item/<id>；无封面为空字符串，直接交给 image 组件 src | library | 超时 30s |
| `library.item.resolve` | 按本地文件路径批量查找已导入的资料库条目（用于把旧数据里的文件路径换算成 library://item/<id> 引用）；返回不暴露本地路径，其他插件独占的条目视为不存在；命中用户共享条目需额外声明 library.shared。 | `paths` | `state.entries`：数组：path（调用方传入的路径）/ item（字段同 library.items.list，找不到为 null） | files、library | 超时 60s |

## audio

| 动作 | 说明 | 参数 | 返回 | 权限 | 限制 |
| --- | --- | --- | --- | --- | --- |
| `audio.playback.play` | 把资料库里的音频条目装载为播放队列并开始播放；条目必须对当前插件可见且为音频，播放用户共享条目需额外声明 library.shared。播放状态变化和进度通过事件源 audio.playback 推送（channel 为当前插件 id）。 | `items`<br>`startIndex`<br>`positionMs` | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.volume`：音量 0~1<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.durationMs`：当前曲目总时长（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.currentUri`：当前曲目的 library://item/<id> 地址<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle<br>`state.queueUris`：当前播放队列的条目地址数组<br>`state.queueLength`：队列长度 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源；超时 30s |
| `audio.playback.status` | 读取当前音频播放状态（曲目、进度、音量、队列）；未初始化时 playing=false。 | — | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.volume`：音量 0~1<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.durationMs`：当前曲目总时长（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.currentUri`：当前曲目的 library://item/<id> 地址<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle<br>`state.queueUris`：当前播放队列的条目地址数组<br>`state.queueLength`：队列长度 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.toggle` | 切换播放 / 暂停。 | — | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.stop` | 暂停并把播放位置归零。 | — | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.next` | 切到下一首。 | — | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.previous` | 切到上一首。 | — | `state.initialized`：播放器是否已初始化<br>`state.playing`：是否正在播放<br>`state.positionMs`：当前播放位置（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id<br>`state.playMode`：播放模式：sequence / loopAll / loopOne / shuffle | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.cycle_play_mode` | 按「顺序 → 列表循环 → 单曲循环 → 随机」切换播放模式。 | — | `state.playMode`：切换后的播放模式：sequence / loopAll / loopOne / shuffle<br>`state.playing`：是否正在播放 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.seek` | 把播放位置跳到指定毫秒。 | `positionMs` | `state.playing`：是否正在播放<br>`state.positionMs`：跳转后的播放位置（毫秒）<br>`state.currentItemId`：当前曲目的资料库条目 id | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
| `audio.playback.set_volume` | 设置播放音量（0~1）。 | `volume` | `state.volume`：设置后的音量 | audio.output | 仅发布者 com.dobuilder；需 market 及以上安装来源 |
