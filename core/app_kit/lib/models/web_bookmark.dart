/// 一条收藏的网页地址。
class WebBookmark {
  const WebBookmark({
    required this.id,
    required this.title,
    required this.url,
    this.group = '',
    this.iconFileName,
  });

  final String id;
  final String title;
  final String url;

  /// 用户自定义的分组名；空串表示「未分组」。
  final String group;

  /// 本地缓存的站点图标文件名（相对数据目录下的 `bookmark_icons/`），没抓到时为 null。
  ///
  /// 文件名里带抓取时间戳：重新抓取会换成一个新文件，顺带让 Flutter 的图片缓存
  /// 自动失效，不用再额外维护版本号。
  final String? iconFileName;

  static String newId() => 'bm_${DateTime.now().microsecondsSinceEpoch}';

  bool get hasIcon => iconFileName != null && iconFileName!.isNotEmpty;

  /// 站点域名，用于「名称留空时自动取名」与列表展示；非法网址返回空串。
  String get host => normalizeWebUrl(url)?.host ?? '';

  WebBookmark copyWith({
    String? title,
    String? url,
    String? group,
    String? iconFileName,
    bool clearIcon = false,
  }) {
    return WebBookmark(
      id: id,
      title: title ?? this.title,
      url: url ?? this.url,
      group: group ?? this.group,
      iconFileName: clearIcon ? null : (iconFileName ?? this.iconFileName),
    );
  }

  /// 图标文件名只允许纯粹的文件名，避免历史数据或恢复的备份里带出 `../`。
  static String? sanitizeIconFileName(Object? raw) {
    if (raw is! String) {
      return null;
    }
    final name = raw.trim();
    if (name.isEmpty ||
        name == '.' ||
        name.contains('..') ||
        name.contains('/') ||
        name.contains(r'\') ||
        name.contains(':')) {
      return null;
    }
    return name;
  }

  /// 分组名只做去空白与长度截断；空串保留为「未分组」。
  static String sanitizeGroup(Object? raw) {
    if (raw is! String) {
      return '';
    }
    final name = raw.trim();
    if (name.isEmpty) {
      return '';
    }
    return String.fromCharCodes(name.runes.take(40));
  }

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'title': title,
      'url': url,
      if (group.isNotEmpty) 'group': group,
      if (iconFileName != null) 'iconFileName': iconFileName,
    };
  }

  factory WebBookmark.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    final rawTitle = json['title'];
    final rawUrl = json['url'];
    final title = rawTitle is String ? rawTitle.trim() : '';
    final url = rawUrl is String ? rawUrl.trim() : '';
    return WebBookmark(
      id: rawId is String && rawId.trim().isNotEmpty ? rawId.trim() : newId(),
      title: title.isEmpty ? url : title,
      url: url,
      group: sanitizeGroup(json['group']),
      iconFileName: sanitizeIconFileName(json['iconFileName']),
    );
  }
}

/// 把用户输入规范化为仅允许 http/https 的网址；非法输入返回 null。
///
/// 缺省协议时按 https 补全，避免把 `file:` 之类的本地路径交给浏览器。
Uri? normalizeWebUrl(String input) {
  final text = input.trim();
  if (text.isEmpty) {
    return null;
  }
  // 先挡掉空白：Uri 会把空格转义成 %20，等解析完再检查 host 已经看不出问题，
  // `not a url` 会被当成合法主机 `not%20a%20url`。
  if (text.contains(RegExp(r'\s'))) {
    return null;
  }
  final candidate = text.contains('://') ? text : 'https://$text';
  final uri = Uri.tryParse(candidate);
  if (uri == null) {
    return null;
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    return null;
  }
  if (uri.host.isEmpty || uri.host.contains(RegExp(r'[\s\\]'))) {
    return null;
  }
  return uri;
}
