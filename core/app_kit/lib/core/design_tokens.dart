import 'package:flutter/material.dart';

/// 应用级设计 token：统一间距、圆角与字号，避免页面里散落的魔法数字。
///
/// 优先使用这里的常量，而不是直接写 8、12、16 之类的数字；主题切换或整体
/// 调整密度时只需改这一处。
class AppSpacing {
  const AppSpacing._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double page = 30;

  /// 页面统一外边距：左右 [page]，上下 [xxl]。
  /// 各功能页的外层 Padding 一律使用它，避免手写数字造成密度不一致。
  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(
    page,
    xxl,
    page,
    xxl,
  );
}

class AppRadii {
  const AppRadii._();

  static const double xs = 4;
  static const double sm = 6;
  static const double md = 8;
  static const double lg = 10;

  /// 胶囊状标签（状态、数量）：足够大，任何高度下都是全圆角。
  static const double pill = 999;
}

/// 统一间隙：替代 `SizedBox(width|height: 数字)`。
///
/// 只接受 [AppSpacing] 的档位，避免出现 6 / 10 / 18 这类一次性数字：
///
/// ```dart
/// Column(
///   children: [
///     Text('标题'),
///     const AppGap.sm(),
///     Text('说明'),
///   ],
/// )
/// ```
class AppGap extends StatelessWidget {
  const AppGap(this.size, {super.key});

  const AppGap.xxs({super.key}) : size = AppSpacing.xxs;
  const AppGap.xs({super.key}) : size = AppSpacing.xs;
  const AppGap.sm({super.key}) : size = AppSpacing.sm;
  const AppGap.md({super.key}) : size = AppSpacing.md;
  const AppGap.lg({super.key}) : size = AppSpacing.lg;
  const AppGap.xl({super.key}) : size = AppSpacing.xl;
  const AppGap.xxl({super.key}) : size = AppSpacing.xxl;

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(width: size, height: size);
}

/// 统一的动效与 Loading 时序 token：宿主与插件共用，避免各处写死毫秒数。
///
/// - [loadingDelay]：异步操作超过该时长才显示转圈/进度条，避免快操作闪烁；
/// - [minVisible]：进度指示一旦出现至少停留该时长，避免一闪而过；
/// - [skeletonPulse]：骨架屏呼吸周期。
class AppMotion {
  const AppMotion._();

  static const Duration fast = Duration(milliseconds: 120);
  static const Duration normal = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 300);

  /// 异步操作延迟多久后才显示 Loading 指示。
  static const Duration loadingDelay = Duration(milliseconds: 150);

  /// Loading 指示出现后的最短展示时长。
  static const Duration minVisible = Duration(milliseconds: 400);

  /// 骨架屏呼吸动画周期。
  static const Duration skeletonPulse = Duration(milliseconds: 900);

  static const Curve standardCurve = Curves.easeOutCubic;
  static const Curve exitCurve = Curves.easeInCubic;
}

/// 全应用统一使用的字体族。
class AppFonts {
  const AppFonts._();

  static const String family = 'Microsoft YaHei UI';

  /// 字体回退链：主字体缺字时依次尝试，兼顾 Windows / macOS。
  static const List<String> fallback = <String>[
    'Segoe UI',
    'PingFang SC',
    'sans-serif',
  ];
}

/// 全应用统一的字号阶梯。
///
/// 页面里所有 `fontSize` 都应引用这里的常量；需要整体放大/缩小界面时只改
/// 这一组数值即可。新增字号前先看能否复用现有档位。
class AppTextSizes {
  const AppTextSizes._();

  /// 辅助说明、徽标、极小的元信息。
  static const double caption = 10;

  /// 次要信息、列表副标题。
  static const double small = 11.5;

  /// 正文、表格内容。
  static const double body = 12.5;

  /// 需要强调的正文。
  static const double bodyLarge = 13.5;

  /// 小标题、按钮文字。
  static const double title = 14.5;

  /// 卡片标题、对话框小节标题。
  static const double titleLarge = 16;

  /// 区块标题、页面内主标题。
  static const double heading = 18;

  /// 页面标题。
  static const double headline = 22;

  /// 大号数字、强调指标。
  static const double display = 24;

  /// 更大的统计数字。
  static const double displayLarge = 30;

  /// 巨号数字、欢迎页等特殊展示。
  static const double displayXl = 36;
}
