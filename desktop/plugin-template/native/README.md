# native/

把平台相关的源码放在这里（C/C++/Rust/…）。构建产物请输出到仓库根的 `dist/`，
由 `scripts/package.py` 打成 `<id>-<version>-<platform>-<arch>.zip`。

纯声明式插件不需要原生代码，可以删掉这个目录。

注意：

- Windows DLL 需要与宿主 ABI 匹配（x64），建议 Authenticode 签名。
- macOS dylib 需要与宿主同一个 Developer ID 签名，否则 Hardened Runtime 的
  library validation 会拒绝加载。
- `manifest.json` / `ui.json` 不要打进 zip 也没关系，客户端会用服务端返回的
  内容补齐。
