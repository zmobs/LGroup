/// 标签可以附着的目标类型。
///
/// 日记里的标签只服务内容原子（当前叫 Segment，页模型落地后即为「页」）。
/// 提醒是独立的定时功能，不属于日记内容，也不再接受标签；主题同理。
enum DiaryTagTargetType {
  segment('segment');

  const DiaryTagTargetType(this.dbValue);

  final String dbValue;

  static DiaryTagTargetType fromDb(String value) {
    return DiaryTagTargetType.values.firstWhere(
      (type) => type.dbValue == value,
    );
  }

  /// 宽松解析：无法识别的目标类型返回 null，由调用方跳过。
  ///
  /// 旧库里可能还留着已废弃的目标类型（`topic` / `text_range` / `todo` /
  /// `reminder`），迁移会清掉它们，这里再兜一层，避免读到残留数据时抛异常。
  static DiaryTagTargetType? tryFromDb(String value) {
    for (final type in DiaryTagTargetType.values) {
      if (type.dbValue == value) {
        return type;
      }
    }
    return null;
  }
}

/// 一条标签关联：某个标签打在某个目标上。
///
/// [dateKey] 用于搜索结果跳转：内容原子会带上所属日期。
class DiaryTagging {
  const DiaryTagging({
    required this.tagId,
    required this.targetType,
    required this.targetId,
    this.dateKey,
  });

  final String tagId;
  final DiaryTagTargetType targetType;
  final String targetId;
  final String? dateKey;
}
