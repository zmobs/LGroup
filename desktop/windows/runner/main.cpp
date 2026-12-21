#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>
#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Dart 侧的 SingleInstanceService 用独占句柄持有
// %APPDATA%\DoBuilder\single-instance.lock。窗口创建前先探一次：如果锁已被
// 别的进程持有，本次启动必然是「转发启动请求后退出」的次实例，不必显示
// 自己的窗口，否则点击任务栏固定图标时会闪出一个空白窗口。
//
// 锁靠进程句柄独占，而不是靠文件是否存在，所以上次异常退出留下的空文件
// 不会被误判成仍有实例在运行。
bool IsAnotherInstanceRunning() {
  wchar_t app_data[MAX_PATH] = {0};
  const DWORD length =
      ::GetEnvironmentVariableW(L"APPDATA", app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return false;
  }
  // 目录名必须与 lib/data/app_config.dart 里的 appFolderName 保持一致。
  const std::wstring lock_path =
      std::wstring(app_data) + L"\\DoBuilder\\single-instance.lock";
  HANDLE lock = ::CreateFileW(lock_path.c_str(), GENERIC_READ | GENERIC_WRITE,
                              0, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (lock != INVALID_HANDLE_VALUE) {
    ::CloseHandle(lock);
    return false;
  }
  return ::GetLastError() == ERROR_SHARING_VIOLATION;
}

// 与 lib/services/single_instance_service.dart 里的窗口类名、标题一致。
constexpr wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kWindowTitle[] = L"DoBuilder";

// 把已经在运行的主窗口显示出来并调到前台。
//
// 这一步必须发生在启动 Flutter 引擎之前：窗口被 SW_HIDE 隐藏到托盘后任务栏
// 没有按钮，点击固定图标会再启动一个进程。如果等 Dart 侧的单实例转发（甚至
// 超时重试）跑完才显示窗口，用户要等好几秒才能看到界面。
bool ActivateRunningWindow() {
  const DWORD self_pid = ::GetCurrentProcessId();
  HWND window = nullptr;
  while ((window = ::FindWindowExW(nullptr, window, kWindowClassName,
                                   kWindowTitle)) != nullptr) {
    DWORD owner_pid = 0;
    ::GetWindowThreadProcessId(window, &owner_pid);
    if (owner_pid == self_pid) {
      continue;
    }
    if (::IsIconic(window)) {
      ::ShowWindow(window, SW_RESTORE);
    } else {
      // 只有 SW_SHOW 能把被 SW_HIDE 隐藏到托盘的窗口重新显示出来。
      ::ShowWindow(window, SW_SHOW);
    }
    ::BringWindowToTop(window);
    // 本进程是用户刚点开的前台进程，借前台线程的输入队列抢焦点更可靠。
    const DWORD foreground_thread =
        ::GetWindowThreadProcessId(::GetForegroundWindow(), nullptr);
    const DWORD current_thread = ::GetCurrentThreadId();
    if (foreground_thread != 0 && foreground_thread != current_thread) {
      ::AttachThreadInput(current_thread, foreground_thread, TRUE);
      ::SetForegroundWindow(window);
      ::AttachThreadInput(current_thread, foreground_thread, FALSE);
    } else {
      ::SetForegroundWindow(window);
    }
    return true;
  }
  return false;
}

// 命令行里是否带有需要转发给主实例的文件参数。
// 判断规则与 Dart 侧 parseFileArguments 一致：空串和以 '-' 开头的都忽略。
bool HasForwardableArguments(const std::vector<std::string>& args) {
  for (const auto& arg : args) {
    if (!arg.empty() && arg[0] != '-') {
      return true;
    }
  }
  return false;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // 单实例由 Dart 侧负责：它需要把命令行里的文件路径转发给已经运行的
  // 实例，因此这里不能再提前退出进程。

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // 开机自启动是静默的，窗口交给 Dart 侧按 startHidden 决定。
  const bool autostart =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--autostart") != command_line_arguments.end();

  const bool another_instance = IsAnotherInstanceRunning();
  // 先把主窗口拉回前台：窗口显示不再依赖 Dart 侧的 IPC 转发结果。
  const bool activated = another_instance && ActivateRunningWindow();

  // 没有文件参数需要转发、且窗口已经激活时，连 Flutter 引擎都不必启动，
  // 直接退出。点击任务栏固定图标因此是毫秒级响应，也不会闪出空白窗口。
  if (activated && !HasForwardableArguments(command_line_arguments)) {
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // 已有主实例时不显示本进程窗口：次实例只需把启动请求转发过去然后退出，
  // 避免任务栏固定图标点击时先闪出一个空窗口再消失。
  const bool show_on_first_frame = !autostart && !another_instance;
  FlutterWindow window(project, show_on_first_frame);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 760);
  if (!window.Create(L"DoBuilder", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
