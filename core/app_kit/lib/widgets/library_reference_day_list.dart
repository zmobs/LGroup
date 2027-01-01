import 'package:flutter/material.dart';

import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../core/file_icons.dart';
import '../models/library_item.dart';
import '../services/library/library_reference_index.dart';

/// 日历视窗里某一天被日记引用的文件行列表（只读）。
///
/// 不参与拖拽与多选；点击打开、右键或尾部按钮定位文件。
class LibraryReferenceDayList extends StatelessWidget {
  const LibraryReferenceDayList({
    super.key,
    required this.items,
    required this.references,
    required this.onOpen,
    required this.onReveal,
  });

  final List<LibraryItem> items;
  final LibraryReferenceIndex references;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<LibraryItem> onReveal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final item in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: GestureDetector(
              onSecondaryTapDown: (details) => onReveal(item),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadii.sm),
                child: InkWell(
                  onTap: () => onOpen(item),
                  borderRadius: BorderRadius.circular(AppRadii.sm),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.xs,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          attachmentIconFor(item.fileName),
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.fileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.body(scheme),
                              ),
                              Text(
                                '${item.bucket.label} · 引用 ${references.countFor(item.id)} 篇',
                                style: AppTextStyles.caption(scheme),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '打开所在位置',
                          onPressed: () => onReveal(item),
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 16,
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
