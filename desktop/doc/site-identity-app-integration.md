# 站点身份 · 本机应用接入（桌面软件免配置登录）

面向本机桌面软件（例如统一管理台 `lg-admin`、自建站点的桌面客户端）的接入说明：
应用**不需要用户填写地址或端口**，读取本机端点文件自动发现通道，首次接入时由用户在
LGroup 里确认，之后只拿 Ed25519 签名，私钥始终留在 LGroup 的 SQLCipher 加密库里。

实现：

- `core/site_identity_core/`：协议常量、端点文件读写、客户端（纯 Dart，可与 LGroup 共用）
- `core/app_kit/lib/services/vault/site_app_auth.dart`：本机应用通道服务（`SiteAppAuthServer`）
- `core/app_kit/lib/services/vault/site_identity.dart`：两条通道的统一生命周期
- `desktop/lib/screens/site_identity_dialog.dart`：设置页「站点身份」（含「本机应用接入」区块）

> 浏览器（网页）接入请继续看 [web-auth-integration.md](./web-auth-integration.md)：
> 网页通道要用固定端口 + `Origin` 白名单，浏览器读不了本地文件。

## 1. 与网页通道的区别

| 项目 | 网页通道 | 本机应用通道 |
| --- | --- | --- |
| 客户端 | 浏览器页面 | 本机桌面软件 |
| 监听 | `127.0.0.1:<固定端口>`（默认 47821） | `127.0.0.1:<临时端口>`（每次解锁随机） |
| 端口发现 | 网站服务端配置里写死 | 读端点文件，无需配置 |
| 调用方鉴权 | `Origin` 必须等于站点登记的来源 | 端点文件里的 Bearer 令牌 |
| 站点类型 | `kind = web` | `kind = app`（来源为空） |
| CORS | 有（仅回显已登记 Origin） | 无（不是浏览器） |
| 前提 | LGroup 运行且已解锁 | 同左 |

两条通道**互不通用**：网页站点发到本机应用通道会被拒绝（`web_site_requires_origin`），
本机应用站点发到网页通道也会被拒绝。

## 2. 边界

| 项目 | 约定 |
| --- | --- |
| 监听地址 | 只绑 `127.0.0.1` |
| 端点文件 | `<数据目录>/vault/site_identity_app.json` |
| 可用前提 | LGroup 正在运行且保险箱已解锁 |
| 应用拿到的 | 站点 ID、公钥、指纹、对挑战串的签名 |
| 应用拿不到的 | 私钥、密码、保险箱主密码 |
| 审计 | 每次注册 / 签名 / 拒绝写 `AppLogger`（tag `SiteIdentity`），不记录挑战正文 |

端点文件只在解锁期间存在，锁箱 / 退出即删除；属性尽量收紧到 0600（Windows 依赖用户目录 ACL）。
**同用户进程能读端点文件就能签名**，与 `cli_endpoint.json` 的信任模型一致，因此本机应用站点
默认「每次签名都询问」，只有用户在设置里显式关闭才静默。

## 3. 端点文件

```json
{
  "protocol": 1,
  "port": 51234,
  "token": "dbsi_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
  "pid": 12345,
  "startedAt": "2026-12-25T09:00:00.000Z"
}
```

- `protocol` 必须等于 `1`，否则客户端应报版本不一致。
- `token` 明文只在这里；应用每次请求都要带 `Authorization: Bearer <token>`。
- LGroup 重启 / 重新解锁会换端口和令牌，客户端应**每次请求前重新读文件**（`SiteIdentityAppClient` 已内置）。

## 4. 端点契约

除 `GET /v1/health` 外，所有请求都要带：

```
X-Site-Identity-Protocol: 1
Authorization: Bearer <endpoint.token>
```

响应统一为 `{"ok":true,"data":{...}}` 或 `{"ok":false,"error":{"code":"...","message":"..."}}`。

### `GET /v1/health`

不需要令牌。

```json
{ "ok": true, "data": { "service": "dobuilder-site-identity-app", "protocol": 1, "unlocked": true } }
```

### `POST /v1/sites/register`

应用首次接入时调用。LGroup 会弹本机确认框，用户点「允许接入」后才生成密钥。

```json
{ "name": "统一管理台", "clientLabel": "lg-admin 1.0.3" }
```

成功（200）：

```json
{
  "ok": true,
  "data": {
    "site": "站点ID",
    "algorithm": "Ed25519",
    "publicKey": "base64 公钥",
    "fingerprint": "abcd 1234 ..."
  }
}
```

应用应把 `site` 与 `publicKey` 保存到自己的配置里（公钥可内嵌/写库，私钥不在应用侧）。
失败：`403`（用户拒绝）、`400`（名称非法）、`423`（保险箱未解锁 / 通道未开启）。

### `POST /v1/sign`

```json
{ "site": "站点ID", "challenge": "由应用或服务端生成的一次性挑战" }
```

成功（200）：

```json
{
  "ok": true,
  "data": {
    "site": "站点ID",
    "algorithm": "Ed25519",
    "signature": "base64 签名",
    "publicKey": "base64 公钥",
    "fingerprint": "abcd 1234 ...",
    "signedAt": "2026-12-25T09:00:00.000Z"
  }
}
```

失败：`401`（令牌缺失/错误）、`403`（站点未配对 / 用户取消 / 网页站点走错通道）、
`400`（参数缺失或挑战过长）、`423`（保险箱未解锁）。

## 5. 客户端示例

Dart（推荐，直接依赖内核包，`lg-admin` 已按同样方式接入）：

```dart
import 'package:lgroup_site_identity_core/site_identity_core.dart';

final endpointFile = siteIdentityAppEndpointFileForDataDirectory(
  defaultSiteIdentityDataDirectory(),
);
final client = SiteIdentityAppClient(endpointFile: endpointFile);

// 首次接入：用户会在 LGroup 里看到确认框
final registration = await client.register(
  name: '统一管理台',
  clientLabel: 'lg-admin 1.0.3',
);
// 保存 registration.siteId / registration.publicKey

// 登录：挑战由你的服务端或应用生成并保存，一次性、短 TTL
final signature = await client.sign(
  siteId: savedSiteId,
  challenge: challenge,
);
```

其他语言：直接读端点文件，按上表发 HTTP 即可（无需任何 SDK）。

## 6. 服务端 / 应用侧必须把住的三件事

1. **挑战一次性**：自己生成、用过即删、短 TTL；否则签名可被重放。
2. **只信自己保存的公钥**：不要把请求里回显的 `publicKey` 当信任来源；首次注册后落库的才是。
3. **私钥不出本机**：应用、服务端、仓库都不得保存站点私钥；应用只保存 `siteId` + 公钥。

## 7. 已知限制

- 端点文件对同用户可读：同一用户下的其他程序也能读到令牌并请求签名；靠站点的
  「每次签名都询问」兜底，请在设置里按需关闭。
- LGroup 没运行 / 保险箱锁着 / 关闭了「允许站点身份签名」时，应用登录直接失败，需要回退到
  应用自己的登录方案。
- 本机应用站点的密钥仍是每机独立生成：换电脑或重装后要重新注册（重新拿站点 ID 与公钥）。
- 网页通道仍然需要固定端口（浏览器限制），两者不要混配。
