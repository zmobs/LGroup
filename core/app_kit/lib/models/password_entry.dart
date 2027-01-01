import 'dart:convert';

/// 自定义选项的类型。
///
/// [standard] 是普通 key-value 文本项（含 `secret` 密钥项）；[folder] 是
/// 「挂载文件夹凭据」的引用项：`value` 存文件夹 id，实际密文在 `vault_folders/`
/// 独立保存，不把目录内容塞进选项。
enum PasswordOptionType { standard, folder }

/// 密码凭据的一条自定义选项（key-value）。
///
/// `key` / `value` 由用户自由填写，默认只在本地保管。密码永远不进这张表。
///
/// [cliReadable] 为 true 时，本机 CLI 可以凭 keypass 只读这一项；密码字段、
/// 账号、备注等内置字段永远不参与。旧版 `external` 字段不迁移，避免历史标记
/// 在升级后突然生效。
///
/// [secret] 为 true 表示「密钥项」：值是多行长文本（PEM 私钥、证书、长令牌），
/// 编辑时默认收起；即使开启 [cliReadable]，也只能由 5 分钟的 secret keypass 读取。
///
/// [type] 为 [PasswordOptionType.folder] 时是一条文件夹凭据引用：`key` 固定为
/// [folderKey]、[value] 是 `VaultFolder.id`；`secret` / `cliReadable` 恒为 false。
/// 一条密码凭据（账号）最多挂载一个文件夹凭据。
class PasswordOption {
  const PasswordOption({
    required this.key,
    required this.value,
    this.secret = false,
    this.cliReadable = false,
    this.type = PasswordOptionType.standard,
  });

  /// 构造一条挂载文件夹凭据的选项，值为 `folderId`。
  factory PasswordOption.folder(String folderId) => PasswordOption(
    key: folderKey,
    value: folderId.trim(),
    type: PasswordOptionType.folder,
  );

  /// 文件夹选项固定的 key。
  static const String folderKey = 'folder';

  final String key;
  final String value;

  /// 是否密钥项（多行、默认收起）。默认 false。
  final bool secret;

  /// 是否允许本机 CLI 读取。默认 false；只写 true，保持旧 JSON 不变。
  final bool cliReadable;

  /// 选项类型；普通选项与旧 JSON 完全一致（不写 `type`）。
  final PasswordOptionType type;

  bool get isFolder => type == PasswordOptionType.folder;

  Map<String, Object?> toJson() => <String, Object?>{
    'key': key,
    'value': value,
    // 只有密钥项才写这个键，普通选项的 JSON 与旧版完全一致。
    if (secret) 'secret': true,
    if (cliReadable) 'cliReadable': true,
    if (isFolder) 'type': 'folder',
  };

  factory PasswordOption.fromJson(Map<String, Object?> json) {
    final type = json['type'] == 'folder'
        ? PasswordOptionType.folder
        : PasswordOptionType.standard;
    return PasswordOption(
      key: json['key'] as String? ?? '',
      value: json['value'] as String? ?? '',
      secret: type == PasswordOptionType.standard && json['secret'] == true,
      cliReadable:
          type == PasswordOptionType.standard && json['cliReadable'] == true,
      type: type,
    );
  }
}

/// 规范化密钥文本：统一换行、去掉 BOM 与首尾空白。
///
/// PEM 从浏览器/网页复制过来常带 CRLF 和尾部空格；统一成 LF 之后，
/// 首尾行判断、哈希与签名前的处理都只面对一种形式。
String normalizeSecretText(String raw) {
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  return text.trim();
}

/// 检查密钥文本是否像「被截断的 PEM」。
///
/// 只在文本看起来是 PEM（含 `-----BEGIN xxx-----`）时检查首尾配对；
/// 返回 null 表示没问题，返回非空字符串是可以直接展示给用户的问题说明。
/// 下载中断得到的半个私钥在签名时才报错，那时已经很难看出原因，所以在保存
/// 前就拦下来。
String? secretTextIssue(String raw) {
  final text = normalizeSecretText(raw);
  if (text.isEmpty || !text.contains('-----BEGIN ')) {
    return null;
  }
  final match = RegExp(r'-----BEGIN ([A-Z0-9 ]+?)-----').firstMatch(text);
  if (match == null) {
    return '密钥格式不完整：BEGIN 行缺少结尾的五个连字符';
  }
  final label = match.group(1)!.trim();
  if (!text.contains('-----END $label-----')) {
    return '密钥内容不完整：缺少 "-----END $label-----"，可能是复制或下载被截断';
  }
  final body = text
      .replaceAll('-----BEGIN $label-----', '')
      .replaceAll('-----END $label-----', '')
      .replaceAll('\n', '')
      .trim();
  if (body.isEmpty) {
    return '密钥内容为空：只有 BEGIN / END 两行';
  }
  return null;
}

/// 解析 `options` 列的 JSON 文本；空串或非法内容都视为没有选项。
List<PasswordOption> parsePasswordOptions(String raw) {
  if (raw.trim().isEmpty) {
    return const [];
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const [];
  }
  if (decoded is! List) {
    return const [];
  }
  return [
    for (final item in decoded)
      if (item is Map) PasswordOption.fromJson(item.cast<String, Object?>()),
  ];
}

class PasswordEntry {
  const PasswordEntry({
    this.id,
    required this.title,
    required this.username,
    required this.password,
    required this.notes,
    this.phone = '',
    this.email = '',
    this.website = '',
    this.group = '',
    this.options = const [],
    this.ownerPlugin = '',
    required this.createdAt,
    required this.updatedAt,
  });

  final int? id;

  /// 服务名称。
  ///
  /// 同一服务下可以保存多个账号：`title` 相同的多条记录在保险箱列表里
  /// 归为一组展示。数据库列名沿用 `title`，语义是「服务名称」。
  final String title;

  /// 账号（登录名）。
  ///
  /// 数据库列名沿用 `username`，语义是「账号」；手机号与邮箱各有独立列。
  final String username;
  final String password;
  final String notes;

  /// 手机号，可选。
  final String phone;

  /// 邮箱，可选。
  final String email;

  /// 网站主页，可选。用于标明这条账号属于哪个网站。
  final String website;

  /// 用户自建的凭据分组；空串表示「未分组」。仅用于列表组织，不参与加密。
  final String group;

  /// 自定义 key-value 选项；密码是内置字段，不在其中。
  final List<PasswordOption> options;

  /// 创建并归属该条目的插件 id；空串表示用户手动创建。
  final String ownerPlugin;

  final DateTime createdAt;
  final DateTime updatedAt;

  /// 该账号挂载的文件夹凭据 id；未挂载时为 null。
  String? get folderId {
    for (final option in options) {
      if (option.isFolder && option.value.trim().isNotEmpty) {
        return option.value.trim();
      }
    }
    return null;
  }

  bool get hasFolder => folderId != null;

  factory PasswordEntry.fromMap(Map<String, Object?> map) {
    return PasswordEntry(
      id: map['id'] as int?,
      title: map['title'] as String? ?? '',
      username: map['username'] as String? ?? '',
      password: map['password'] as String? ?? '',
      notes: map['notes'] as String? ?? '',
      phone: map['phone'] as String? ?? '',
      email: map['email'] as String? ?? '',
      website: map['website'] as String? ?? '',
      group: map['group_name'] as String? ?? '',
      options: parsePasswordOptions(map['options'] as String? ?? ''),
      ownerPlugin: map['owner_plugin'] as String? ?? '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
    );
  }

  Map<String, Object?> toMap() {
    return {
      'title': title,
      'username': username,
      'password': password,
      'notes': notes,
      'phone': phone,
      'email': email,
      'website': website,
      'group_name': group,
      'options': jsonEncode([for (final option in options) option.toJson()]),
      'owner_plugin': ownerPlugin,
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
    };
  }

  PasswordEntry copyWith({
    int? id,
    String? title,
    String? username,
    String? password,
    String? notes,
    String? phone,
    String? email,
    String? website,
    String? group,
    List<PasswordOption>? options,
    String? ownerPlugin,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return PasswordEntry(
      id: id ?? this.id,
      title: title ?? this.title,
      username: username ?? this.username,
      password: password ?? this.password,
      notes: notes ?? this.notes,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      website: website ?? this.website,
      group: group ?? this.group,
      options: options ?? this.options,
      ownerPlugin: ownerPlugin ?? this.ownerPlugin,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
