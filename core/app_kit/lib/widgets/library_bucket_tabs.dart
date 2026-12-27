import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/library_bucket.dart';

/// 资料库顶部的类型轴：混合 + 四个互斥桶。
///
/// [selected] 为 null 表示「混合」——不按类型筛，跨四个桶一起看；
/// 非 null 时只看对应桶。四桶仍由后缀规则严格互斥，混合只是不加类型过滤，
/// 不是第五个桶。日记引用视图与这一轴正交，不再有「都不高亮」的特例。
class LibraryBucketTabs extends StatelessWidget {
  const LibraryBucketTabs({
    super.key,
    required this.selected,
    required this.counts,
    required this.onSelected,
  });

  final LibraryBucket? selected;
  final Map<LibraryBucket, int> counts;

  /// 回调收到 null 表示切到「混合」。
  final ValueChanged<LibraryBucket?> onSelected;

  @override
  Widget build(BuildContext context) {
    final total = counts.values.fold<int>(0, (sum, count) => sum + count);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedButton<LibraryBucket?>(
        segments: [
          ButtonSegment<LibraryBucket?>(value: null, label: Text('混合 $total')),
          for (final bucket in LibraryBucket.values)
            ButtonSegment<LibraryBucket?>(
              value: bucket,
              label: Text('${bucket.label} ${counts[bucket] ?? 0}'),
            ),
        ],
        selected: <LibraryBucket?>{selected},
        showSelectedIcon: false,
        onSelectionChanged: (selection) {
          if (selection.isNotEmpty) {
            onSelected(selection.first);
          }
        },
        style: ButtonStyle(
          textStyle: WidgetStatePropertyAll(
            TextStyle(fontSize: AppTextSizes.body),
          ),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }
}
