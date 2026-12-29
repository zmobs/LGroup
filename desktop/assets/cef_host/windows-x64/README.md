# Windows CEF 宿主预编译产物

`lgroup_cef_host.exe` 是可选 CEF 组件（158.0.3）的原生宿主进程，源码在
`desktop/native/cef_host/`。它随桌面应用安装到 `lgroup.exe` 同目录，
在 `browser.cef.install` 安装组件或 `browser.cef.status` / `browser.*` 打开 CEF 时，
由 `deployCefHostIntoComponent` 复制到已安装 CEF 组件的 `Release/` 目录
（与 `libcef.dll` 同目录，保证 CEF 子进程按 exe 目录解析运行时）。

重新构建：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File desktop\scripts\build_cef_host.ps1 -Download
Copy-Item "$env:LOCALAPPDATA\Temp\deveco\cef-sdk\extract\cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_windows64_minimal\Release\lgroup_cef_host.exe" desktop\assets\cef_host\windows-x64\lgroup_cef_host.exe -Force
```

- 基线：CEF `158.0.3+g8c29be2+chromium-158.0.8127.18`（Windows x64 minimal）
- sha256：`c01c592746a1e3a0c6109efb44343185abd1f3cf42c631593502d9413eafb907`
- 大小：1039872 字节
