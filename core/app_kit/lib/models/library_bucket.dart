/// 资料库的四个互斥分类桶。
///
/// 归属完全由「后缀 → 桶」的全局规则表决定（见 `data/library_type_rules.dart`），
/// 页面、导入、迁移都走同一份判定，不再有第二套 `space` / `folder_type`。
enum LibraryBucket {
  photo('photo', '相册'),
  video('video', '视频库'),
  document('document', '文档库'),
  attachment('attachment', '其他附件');

  const LibraryBucket(this.databaseValue, this.label);

  final String databaseValue;
  final String label;

  /// 图片与视频：后缀不可改归类，页面用媒体视图展示。
  bool get isMedia => this == photo || this == video;

  static LibraryBucket? tryParse(String value) {
    for (final bucket in values) {
      if (bucket.databaseValue == value) {
        return bucket;
      }
    }
    return null;
  }

  static LibraryBucket fromDatabase(String value) {
    return tryParse(value) ??
        (throw ArgumentError.value(value, 'value', '未知的资料库分类'));
  }
}
