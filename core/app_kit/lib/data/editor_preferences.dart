import 'app_config.dart';
import '../core/design_tokens.dart';

/// 编辑器视图偏好：正文字号与行号显示。
///
/// 这里保存的是「新打开编辑器时使用的默认值」，只由设置页写入；编辑器内的
/// 手动调整属于本次会话的临时状态，不回写到这里。启动时由 [load] 读一次，
/// 之后所有读取都是内存操作。
class EditorPreferences {
  EditorPreferences._();

  static final EditorPreferences instance = EditorPreferences._();

  static const double defaultFontSize = AppTextSizes.title;
  static const double minFontSize = AppTextSizes.small;
  static const double maxFontSize = AppTextSizes.display;
  static const bool defaultShowLineNumbers = true;

  double fontSize = defaultFontSize;
  bool showLineNumbers = defaultShowLineNumbers;

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) {
      return;
    }
    final config = AppConfig.instance;
    final savedSize = await config.readEditorFontSize();
    if (savedSize != null) {
      fontSize = savedSize.clamp(minFontSize, maxFontSize).toDouble();
    }
    showLineNumbers = await config.readShowLineNumbers();
    _loaded = true;
  }

  Future<void> setFontSize(double size) async {
    final next = size.clamp(minFontSize, maxFontSize).toDouble();
    if (next == fontSize) {
      return;
    }
    fontSize = next;
    await AppConfig.instance.writeEditorFontSize(next);
  }

  Future<void> setShowLineNumbers(bool show) async {
    if (show == showLineNumbers) {
      return;
    }
    showLineNumbers = show;
    await AppConfig.instance.writeShowLineNumbers(show);
  }
}
