# 站点身份登录（用保险箱站点密钥证明身份）

面向自建网站 / 管理后台的接入说明：网站不需要账号密码，也不读取保险箱里的任何
凭据；登录时网站只拿到一次性的 **Ed25519 签名**，私钥始终留在 LGroup 的
SQLCipher 加密库里。

实现：

- `lib/services/vault/site_identity.dart`：本地站点身份服务（HTTP + 签名）
- `lib/services/vault/vault_site_keys.dart`：站点密钥的生成、存储与签名
- `lib/services/vault/site_identity_store.dart`：监听开关与端口
- `lib/screens/site_identity_dialog.dart`：设置页「数据与安全 → 站点身份」

> 旧的「凭据读取 + 访问令牌」通道已经删除：不再有 `GET /v1/credentials/*`，
> 也不再有任何把密码、API Token 或密钥项发给外部进程的接口。

## 1. 边界

| 项目 | 约定 |
| --- | --- |
| 监听地址 | 只绑 `127.0.0.1`，不对外网开放 |
| 默认端口 | `47821`，可在「站点身份」里改 |
| 可用前提 | LGroup 正在运行且保险箱已解锁；锁箱即停止签名 |
| 网站拿到的 | 对一段挑战字符串的 Ed25519 签名、公钥、指纹 |
| 网站拿不到的 | 私钥、密码、密码凭据的任何字段、保险箱主密码 |
| 审计 | 每次签名请求写 `AppLogger`（tag `SiteIdentity`），不记录网站正文 |

## 2. 注册站点（一次）

1. LGroup：设置 → 数据与安全 → **站点身份**，打开「允许站点身份签名」；
2. 点「添加站点」，填站点名称与**站点来源**（浏览器地址栏里的 Origin，
   例如 `https://admin.example.com` 或 `http://127.0.0.1:8080`，不要带路径和结尾斜杠）；
3. 添加成功后，LGroup 会复制**公钥**；同时可以在站点行里分别复制
   **站点 ID** 和 **公钥**；
4. 把站点 ID / 公钥填到网站服务端配置，重启网站服务端；
5. 网页登录页调用本机 LGroup 的 `/v1/sign`；网页本身不保存任何长期令牌。

更换电脑或重装后需要重新注册站点：私钥不会离开那台机器的加密库。

## 3. 登录时序

```text
网页前端                        本机 LGroup                   网站服务端
   |  ① POST /admin/site-auth/challenge --------------------------->|
   |<-- ② { challenge, expiresIn, siteId, signUrl } ----------------|
   |  ③ POST {signUrl} {site: siteId, challenge} ->|
   |     （LGroup 校验 Origin + 可要求本机确认） |
   |<-- ④ { signature, publicKey, fingerprint } ---|
   |  ⑤ POST /admin/site-auth/login {challenge, signature} -------->|
   |                                      （服务端用配置的公钥验签） |
   |<-- ⑥ 管理员会话 ----------------------------------------------|
```

关键点：

- 挑战由**网站服务端**生成并保存，一次性、短 TTL（本项目服务端为 120 秒）；
- LGroup 不解析挑战语义，只对传入的 UTF-8 原始字节签名；
- 签名消息建议带域分离前缀和站点 ID，例如
  `dostory-admin-login:v1:<siteId>:<nonce>`。本项目服务端就是这么生成挑战的，
  网站验签时比对完整字符串即可；
- 网站服务端只相信**自己配置的公钥**，不要相信浏览器回传的 `publicKey`。

## 4. 端点契约

### `GET /v1/health`

不需要凭据。用于网页/运维探活：

```json
{ "ok": true, "service": "dobuilder-site-identity", "unlocked": true }
```

### `POST /v1/sign`

请求头必须带 `Origin`（浏览器自动带），body：

```json
{ "site": "站点ID", "challenge": "由网站服务端生成的一次性挑战" }
```

成功（200）：

```json
{
  "site": "站点ID",
  "algorithm": "Ed25519",
  "signature": "base64 签名",
  "publicKey": "base64 公钥",
  "fingerprint": "abcd 1234 ...",
  "signedAt": "2026-12-15T05:00:00.000Z"
}
```

失败：`403`（Origin 未登记 / 本地用户取消 / 缺少 Origin）、`404`（站点未找到）、
`400`（参数缺失或挑战过长）、`503`（保险箱未解锁）。
成功响应会回显校验通过的 `Access-Control-Allow-Origin`，并对 Chrome 的本地
网络预检返回 `Access-Control-Allow-Private-Network: true`。

## 5. 网页示例

```js
async function loginWithLGroup() {
  // ① 让网站后端生成一次性挑战并保存
  const challengeResp = await fetch('/admin/site-auth/challenge', { method: 'POST' });
  const { challenge, siteId, signUrl } = await challengeResp.json();

  // ② 请求本机 LGroup 签名（浏览器首次会弹「本地网络访问」权限）
  const signResp = await fetch(signUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ site: siteId, challenge }),
  });
  if (!signResp.ok) {
    throw new Error(`本机 LGroup 未授权（${signResp.status}）`);
  }
  const { signature } = await signResp.json();

  // ③ 把签名交回网站后端验签并换取会话
  const loginResp = await fetch('/admin/site-auth/login', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ challenge, signature }),
  });
  if (!loginResp.ok) throw new Error('签名验证失败');
  return loginResp.json();
}
```

## 6. 服务端验签

公钥是**裸 32 字节**的 base64，不是 PEM。Node.js 需要包一层 SPKI 头：

```js
const crypto = require('node:crypto');

function ed25519PublicKey(rawBase64) {
  const raw = Buffer.from(rawBase64, 'base64');
  if (raw.length !== 32) throw new Error('公钥应为 32 字节');
  const der = Buffer.concat([
    Buffer.from('302a300506032b6570032100', 'hex'), // Ed25519 SPKI 前缀
    raw,
  ]);
  return crypto.createPublicKey({ key: der, format: 'der', type: 'spki' });
}

function verifyChallenge(rawBase64, challenge, signatureBase64) {
  return crypto.verify(
    null,
    Buffer.from(challenge, 'utf8'),
    ed25519PublicKey(rawBase64),
    Buffer.from(signatureBase64, 'base64'),
  );
}
```

Python：

```python
import base64
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


def verify_challenge(public_key_b64: str, challenge: str, signature_b64: str) -> bool:
    key = Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key_b64))
    try:
        key.verify(base64.b64decode(signature_b64), challenge.encode("utf-8"))
        return True
    except Exception:
        return False
```

## 7. 网站侧必须自己把住的三件事

1. **挑战一次性**：服务端生成、用过即删、短 TTL；否则签名可被重放。
2. **来源校验**：验签之外仍要做正常的 CSRF / 会话校验；Origin 只是本机
   LGroup 的放行条件，不是网站会话的替代品。
3. **私钥保管**：网页、服务端和仓库都不得保存站点私钥；只保存公钥。

## 8. 已知限制

- Chrome 对「公网 HTTPS 页面请求 `127.0.0.1`」会弹**本地网络访问权限**，用户必须允许；
  Safari / Firefox 表现不同。
- 端口固定：被别的程序占用时 LGroup 会明确报错，不会静默换端口。
- LGroup 没在运行或保险箱锁着时，网页登录直接失败，需要回退到网站自己的登录方案。
- 站点来源必须与浏览器发出的 Origin 完全一致；换了域名或端口要重新登记。
- 桌面软件（本机应用）**不要走这条通道**：改走「本机应用通道」，端口与令牌由端点文件
  自动发现，用户无需填写地址或端口，见 [site-identity-app-integration.md](./site-identity-app-integration.md)。
