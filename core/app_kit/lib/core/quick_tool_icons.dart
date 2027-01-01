import 'package:flutter/material.dart';

/// 快捷入口可选的图标。
///
/// 配置里只保存 [key]，避免把 IconData 的 codePoint 写进 JSON。
class QuickToolIconOption {
  const QuickToolIconOption(this.key, this.icon, this.label);

  final String key;
  final IconData icon;
  final String label;
}

const List<QuickToolIconOption> quickToolIconOptions = [
  QuickToolIconOption('play', Icons.play_arrow_rounded, '运行'),
  QuickToolIconOption('rocket', Icons.rocket_launch_outlined, '发布'),
  QuickToolIconOption('build', Icons.build_circle_outlined, '构建'),
  QuickToolIconOption('package', Icons.inventory_2_outlined, '打包'),
  QuickToolIconOption('bug', Icons.bug_report_outlined, '调试'),
  QuickToolIconOption('terminal', Icons.terminal_rounded, '终端'),
  QuickToolIconOption('code', Icons.code_rounded, '代码'),
  QuickToolIconOption('folder', Icons.folder_outlined, '目录'),
  QuickToolIconOption('cloud', Icons.cloud_upload_outlined, '上传'),
  QuickToolIconOption('flash', Icons.bolt_rounded, '快速'),
  QuickToolIconOption('sync', Icons.sync_rounded, '同步'),
  QuickToolIconOption('file', Icons.description_outlined, '文件'),
  QuickToolIconOption('settings', Icons.settings_suggest_outlined, '设置'),
  QuickToolIconOption('science', Icons.science_outlined, '实验'),
  QuickToolIconOption('clean', Icons.cleaning_services_rounded, '清理'),
  QuickToolIconOption('qr', Icons.qr_code_2_rounded, '二维码'),
  QuickToolIconOption('music', Icons.music_note_rounded, '音乐'),
  QuickToolIconOption('piano', Icons.piano_rounded, '音乐键盘'),
  QuickToolIconOption('image', Icons.auto_awesome_rounded, '图片'),
  QuickToolIconOption('screenshot', Icons.photo_camera_outlined, '截图'),
  QuickToolIconOption('bookmarks', Icons.bookmarks_outlined, '网址收藏'),
  QuickToolIconOption('split', Icons.vertical_split_rounded, '双屏'),
];

IconData quickToolIconFor(String key) {
  for (final option in quickToolIconOptions) {
    if (option.key == key) {
      return option.icon;
    }
  }
  return Icons.play_arrow_rounded;
}
