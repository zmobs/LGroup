# 内置像素头像

> 状态：现行 ｜ 最后更新：2026-12-14 ｜ 相关：`lib/widgets/chat_avatar_presets.dart`、`server/src/shared.ts`

## 1. 两条头像链路

| 链路 | 字段 | 使用场景 |
| --- | --- | --- |
| 终端头像 | `terminals.avatar` | 终端聊天室成员 / 消息气泡 |
| 账号头像 | `users.avatar` | 共享聊天室（用户聊天室）显示名旁的头像 |

两者共用同一套头像 id 与白名单，但**互不覆盖**：在终端聊天室换头像只改
`terminals.avatar`，在账号对话框换头像走 `PATCH /api/me/profile` 改 `users.avatar`。

## 2. 内置像素头像

资源目录：`assets/avatars/pixel/*.png`，32×32、透明背景、最近邻放大。
生成脚本：`tool/generate_pixel_avatars.py`（改素材后重跑即可）。

当前 id（人形角色）：

```text
px_explorer px_hero px_wizard px_ninja px_chef
px_doctor px_athlete px_punk px_artist px_scholar
px_pirate px_knight px_princess px_detective px_farmer
px_pilot px_firefighter px_police px_teacher px_musician
px_dancer px_monk px_astronaut px_cowboy px_sailor
px_gardener px_photographer px_gamer px_samurai px_scientist
```

![内置像素头像](./pixel-avatars-preview.png)

头像只保留这一套像素画，不再提供 Material 图标头像。
id 一旦发布就不能改：它会写进 `terminals.avatar` / `users.avatar`，老客户端
遇到未知 id 会回退到名字首字。新增头像只往后追加。

## 3. 客户端渲染

`NameAvatar` 的优先级：

1. `chatAvatarAsset(id)` 命中 → `ClipOval` + `Image.asset(filterQuality: none)`，尺寸吸附到 32 的整数倍；
2. 回退名字首字（未知 id / 旧图标 id 都走这里）。

像素资源加载失败时走 `errorBuilder` 回退首字，不会白屏。

选择器 `ChatAvatarPicker` 只有一个「像素头像」分组（5 列），第一项「默认」
表示空 id、用名字首字头像。

## 4. 服务端白名单

`server/src/shared.ts` 的 `CHAT_AVATAR_IDS` 同时约束：

- 终端创建 / 认证 / 头像帧（`terminals.avatar`）；
- 共享聊天室资料（`users.avatar`，`shared_room.ts` 也改走 `sanitizeAvatar`）。

**发布顺序：先服务端白名单，再客户端。** 否则新 id 会被服务端静默回退成空串。

## 5. 测试

- `test/chat_avatar_test.dart`：资源存在、id 映射、`NameAvatar` 渲染 / 回退、选择器回调；
- `test/chat_page_test.dart`：终端聊天室换头像仍会发 `avatar` 帧并落盘；
- 新增 id 时同步 `kChatAvatarAssets`、`kChatAvatarAssetLabels`、`CHAT_AVATAR_IDS`
  与 `tool/generate_pixel_avatars.py`。
