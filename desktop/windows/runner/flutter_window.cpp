#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool show_on_first_frame)
    : project_(project), show_on_first_frame_(show_on_first_frame) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 「音乐键盘」需要全局低级键盘钩子和低延迟音频，二者都放在 runner 里，
  // 不依赖第三方插件：钩子在独立线程泵消息，避免界面卡顿导致系统摘钩。
  keyboard_music_ = std::make_unique<KeyboardMusic>(
      flutter_controller_->engine()->messenger(), GetHandle());

  // 只有主实例（且非静默启动）才在首帧后自动显示窗口；次实例保持隐藏，
  // 由 Dart 侧把启动请求转发给主实例后直接退出。
  if (show_on_first_frame_) {
    flutter_controller_->engine()->SetNextFrameCallback([&]() {
      this->Show();
    });
  }

  // 即使窗口保持隐藏，也要让引擎继续出帧并执行 Dart 入口（单实例转发逻辑
  // 就在那里）。首帧如果已经完成，这个调用是空操作。
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // 先停钩子与音频，再销毁引擎，避免回调打到已经销毁的通道上。
  keyboard_music_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 键盘钩子线程把按键与紧急停止消息投递到窗口线程，这里转交原生模块；
  // 系统睡眠/唤醒（WM_POWERBROADCAST）也从这里转交，不消费。
  if (keyboard_music_ &&
      keyboard_music_->HandleWindowMessage(message, wparam, lparam)) {
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
