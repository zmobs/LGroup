/// 内置像素头像：头像 id → 资源路径。
///
/// id 会随终端凭据 / 账号资料存到服务端（`terminals.avatar` /
/// `users.avatar`），一旦发布就不能再改，只能往后追加。
/// 资源是 32x32 PNG 的人形像素画，渲染时用最近邻放大，保证像素边缘不糊。
const Map<String, String> kChatAvatarAssets = <String, String>{
  'px_explorer': 'assets/avatars/pixel/explorer.png',
  'px_hero': 'assets/avatars/pixel/hero.png',
  'px_wizard': 'assets/avatars/pixel/wizard.png',
  'px_ninja': 'assets/avatars/pixel/ninja.png',
  'px_chef': 'assets/avatars/pixel/chef.png',
  'px_doctor': 'assets/avatars/pixel/doctor.png',
  'px_athlete': 'assets/avatars/pixel/athlete.png',
  'px_punk': 'assets/avatars/pixel/punk.png',
  'px_artist': 'assets/avatars/pixel/artist.png',
  'px_scholar': 'assets/avatars/pixel/scholar.png',
  'px_pirate': 'assets/avatars/pixel/pirate.png',
  'px_knight': 'assets/avatars/pixel/knight.png',
  'px_princess': 'assets/avatars/pixel/princess.png',
  'px_detective': 'assets/avatars/pixel/detective.png',
  'px_farmer': 'assets/avatars/pixel/farmer.png',
  'px_pilot': 'assets/avatars/pixel/pilot.png',
  'px_firefighter': 'assets/avatars/pixel/firefighter.png',
  'px_police': 'assets/avatars/pixel/police.png',
  'px_teacher': 'assets/avatars/pixel/teacher.png',
  'px_musician': 'assets/avatars/pixel/musician.png',
  'px_dancer': 'assets/avatars/pixel/dancer.png',
  'px_monk': 'assets/avatars/pixel/monk.png',
  'px_astronaut': 'assets/avatars/pixel/astronaut.png',
  'px_cowboy': 'assets/avatars/pixel/cowboy.png',
  'px_sailor': 'assets/avatars/pixel/sailor.png',
  'px_gardener': 'assets/avatars/pixel/gardener.png',
  'px_photographer': 'assets/avatars/pixel/photographer.png',
  'px_gamer': 'assets/avatars/pixel/gamer.png',
  'px_samurai': 'assets/avatars/pixel/samurai.png',
  'px_scientist': 'assets/avatars/pixel/scientist.png',
};

/// 像素头像的展示名（选择器 tooltip / 无障碍标签）。
const Map<String, String> kChatAvatarAssetLabels = <String, String>{
  'px_explorer': '探险家',
  'px_hero': '勇者',
  'px_wizard': '法师',
  'px_ninja': '忍者',
  'px_chef': '厨师',
  'px_doctor': '医生',
  'px_athlete': '运动员',
  'px_punk': '朋克',
  'px_artist': '画家',
  'px_scholar': '学者',
  'px_pirate': '海盗',
  'px_knight': '骑士',
  'px_princess': '公主',
  'px_detective': '侦探',
  'px_farmer': '农夫',
  'px_pilot': '飞行员',
  'px_firefighter': '消防员',
  'px_police': '警察',
  'px_teacher': '教师',
  'px_musician': '音乐家',
  'px_dancer': '舞者',
  'px_monk': '僧侣',
  'px_astronaut': '宇航员',
  'px_cowboy': '牛仔',
  'px_sailor': '水手',
  'px_gardener': '园丁',
  'px_photographer': '摄影师',
  'px_gamer': '玩家',
  'px_samurai': '武士',
  'px_scientist': '科学家',
};

/// 按头像 id 取像素资源；没有登记这个 id 就返回 null。
String? chatAvatarAsset(String id) => kChatAvatarAssets[id.trim()];

/// 头像是否已登记；用于旧 ID / 未知值的兜底判断。
bool hasChatAvatar(String id) {
  final key = id.trim();
  return key.isEmpty || kChatAvatarAssets.containsKey(key);
}

/// 头像展示名；未知 ID 返回空串。
String chatAvatarLabel(String id) {
  final key = id.trim();
  return kChatAvatarAssetLabels[key] ?? '';
}

/// 稳定的 32 位 FNV-1a 哈希。
///
/// 不用 `String.hashCode`：Dart 规范不保证它在不同进程 / 编译目标之间一致，
/// 同一个头像可能在别人的客户端里变成另一种颜色。FNV-1a 只依赖字符编码，
/// 任何终端算出来的值都一样。
int stableChatHash(String value) {
  var hash = 0x811c9dc5;
  for (final unit in value.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  return hash;
}
