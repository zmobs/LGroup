#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "keyboard_music.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // |show_on_first_frame| 为 false 时窗口创建后保持隐藏，由 Dart 侧决定何时
  // 显示：次实例只需转发启动请求然后退出，不能让它的窗口在任务栏点击时闪现。
  explicit FlutterWindow(const flutter::DartProject& project,
                         bool show_on_first_frame = true);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // Whether to show the window once the first frame has been rendered.
  bool show_on_first_frame_ = true;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // 「音乐键盘」插件的全局键盘钩子与音频，生命周期跟随窗口。
  std::unique_ptr<KeyboardMusic> keyboard_music_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
