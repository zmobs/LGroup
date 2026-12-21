import 'package:flutter/material.dart';

import 'package:dobuilder_app_kit/models/music_track.dart';

/// 批量挑选曲目加入某个分组的对话框。
///
/// 返回勾选后的完整曲目 id 集合；取消返回 null。
/// 已经属于该分组的曲目会预勾选，重复添加由数据库层去重。
class MusicTrackPickerDialog extends StatefulWidget {
  const MusicTrackPickerDialog({
    super.key,
    required this.tracks,
    required this.selectedIds,
  });

  final List<MusicTrack> tracks;
  final Set<String> selectedIds;

  static Future<Set<String>?> show(
    BuildContext context, {
    required List<MusicTrack> tracks,
    required Set<String> selectedIds,
  }) {
    return showDialog<Set<String>>(
      context: context,
      builder: (_) =>
          MusicTrackPickerDialog(tracks: tracks, selectedIds: selectedIds),
    );
  }

  @override
  State<MusicTrackPickerDialog> createState() => _MusicTrackPickerDialogState();
}

class _MusicTrackPickerDialogState extends State<MusicTrackPickerDialog> {
  late final Set<String> _selected = Set<String>.from(widget.selectedIds);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加歌曲到分组'),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '已选择 ${_selected.length} 首 / 共 ${widget.tracks.length} 首',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: widget.tracks.length,
                itemBuilder: (context, index) {
                  final track = widget.tracks[index];
                  return CheckboxListTile(
                    dense: true,
                    value: _selected.contains(track.id),
                    title: Text(
                      track.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      track.artistOrUnknown,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: (checked) {
                      setState(() {
                        if (checked == true) {
                          _selected.add(track.id);
                        } else {
                          _selected.remove(track.id);
                        }
                      });
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(Set<String>.from(_selected)),
          child: const Text('确定'),
        ),
      ],
    );
  }
}
