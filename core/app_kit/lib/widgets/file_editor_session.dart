import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../services/project_file_service.dart';

/// 单个文件的编辑会话。
///
/// 会话持有文本、未保存标记与加载状态，独立于界面存在：标签在分屏之间
/// 拖动时界面会重建，但内容、光标与未保存状态都留在会话里，不会丢失。
class FileEditorSession extends ChangeNotifier {
  FileEditorSession(this.path) {
    controller.addListener(_handleTextChanged);
  }

  /// 文件的绝对路径。
  final String path;

  final TextEditingController controller = TextEditingController();
  final FocusNode focusNode = FocusNode();

  String _savedContent = '';
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _lastError;
  Uint8List? _imageBytes;
  bool _loaded = false;
  int _token = 0;

  bool get isImage => ProjectFileService.isImageFile(path);
  bool get isText => ProjectFileService.isTextFile(path);
  bool get loading => _loading;
  bool get saving => _saving;
  String? get error => _error;
  Uint8List? get imageBytes => _imageBytes;

  /// 是否已经尝试过加载，避免界面重建时重复读盘。
  bool get loaded => _loaded;

  /// 最近一次保存失败的原因。
  String? get lastError => _lastError;

  /// 是否有未保存的修改。
  bool get isDirty =>
      isText && !_loading && _error == null && controller.text != _savedContent;

  void _handleTextChanged() {
    notifyListeners();
  }

  /// 读取文件内容，只在第一次调用时真正读盘。
  Future<void> load() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    final token = ++_token;
    _loading = true;
    _error = null;
    _imageBytes = null;
    controller.text = '';
    _savedContent = '';
    notifyListeners();

    try {
      if (isImage) {
        final bytes = await ProjectFileService.readImageFile(path);
        if (token != _token) {
          return;
        }
        _imageBytes = bytes;
        _loading = false;
        notifyListeners();
        return;
      }

      if (isText) {
        final content = await ProjectFileService.readTextFile(path);
        if (token != _token) {
          return;
        }
        controller.text = content;
        _savedContent = content;
        _loading = false;
        notifyListeners();
        focusNode.requestFocus();
        return;
      }

      _loading = false;
      _error = '该文件不是支持的文本或图片格式';
      notifyListeners();
    } catch (error) {
      if (token != _token) {
        return;
      }
      _loading = false;
      _error = '$error';
      notifyListeners();
    }
  }

  /// 保存文件，返回是否保存成功。
  Future<bool> save() async {
    if (_saving || _error != null) {
      return false;
    }
    final text = controller.text;
    if (text == _savedContent) {
      // 无改动时也要清除上一次失败，避免界面弹出过期错误。
      _lastError = null;
      return true;
    }
    _saving = true;
    _lastError = null;
    notifyListeners();
    try {
      await ProjectFileService.writeTextFile(path, text);
      _savedContent = text;
      _saving = false;
      notifyListeners();
      return true;
    } catch (error) {
      _saving = false;
      _lastError = '$error';
      notifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    controller.removeListener(_handleTextChanged);
    controller.dispose();
    focusNode.dispose();
    super.dispose();
  }
}
