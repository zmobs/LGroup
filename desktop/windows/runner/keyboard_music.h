#ifndef RUNNER_KEYBOARD_MUSIC_H_
#define RUNNER_KEYBOARD_MUSIC_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "keyboard_music_audio.h"

/// 「音乐键盘」插件的原生实现。
///
/// - 低级键盘钩子装在**独立线程**上：低级钩子要求安装线程自己泵消息，
///   放到 UI 线程上会被界面卡顿连累；
/// - 钩子回调直接返回 1 拦截按键，按键不会再进入其他程序；
/// - 发声由 [KeyboardMusicAudio] 在另一条线程完成，不走 Dart，避免界面忙时
///   声音延迟变大；
/// - 电文通过窗口消息回到 UI 线程，再经 MethodChannel 发给 Dart，仅用于界面
///   高亮和状态展示。
class KeyboardMusic {
 public:
  static constexpr UINT kKeyEventMessage = WM_APP + 0x51;
  static constexpr UINT kStoppedMessage = WM_APP + 0x52;
  /// 钩子线程的消息循环意外结束（GetMessageW 返回 -1 等），钩子已被卸下。
  static constexpr UINT kHookExitMessage = WM_APP + 0x53;
  /// 音频设备彻底失效（重开三次都失败），键盘还在拦截但已经没声音了。
  static constexpr UINT kAudioLostMessage = WM_APP + 0x54;

  KeyboardMusic(flutter::BinaryMessenger* messenger, HWND window);
  ~KeyboardMusic();

  KeyboardMusic(const KeyboardMusic&) = delete;
  KeyboardMusic& operator=(const KeyboardMusic&) = delete;

  /// 处理钩子线程投递到窗口线程的消息；返回 true 表示消息已被消费。
  bool HandleWindowMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  struct KeyEvent {
    int vk;
    int scan;
    bool down;
    KeyboardMusicAudio::Sound sound;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool StartInternal(double volume);
  void StopInternal();
  void HookThreadMain();
  void FlushKeyEvents();
  void PublishStopped(const char* reason);
  /// 播放模式：不经过钩子、不拦截键盘，只借用同一套音源发一个音。
  /// 返回 false 表示音频没起来或这个键本来就不发声。
  bool PlayNote(int vk, int scan);
  /// 把睡眠/唤醒告诉 Dart：日志里能直接看到「系统睡了多久」，不用再翻
  /// Windows 事件日志去猜「捕获为什么断在这里」。
  void PublishPower(const char* event, int seconds);
  void HandlePowerBroadcast(DWORD event);
  /// 捕获期间占住系统/显示器的唤醒锁；必须在 UI 线程调用（状态按线程计）。
  void SetKeepAwake(bool enabled);

  /// 钩子线程里执行：拦截并分发一次按键。
  void DispatchKey(int vk, int scan, bool down);

  static LRESULT CALLBACK LowLevelKeyboardProc(int code,
                                               WPARAM wparam,
                                               LPARAM lparam);

  flutter::BinaryMessenger* messenger_;
  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  KeyboardMusicAudio audio_;

  std::thread hook_thread_;
  std::mutex hook_mutex_;
  std::condition_variable hook_ready_;
  DWORD hook_thread_id_ = 0;
  bool thread_started_ = false;
  bool hook_reported_ = false;
  bool hook_installed_ = false;

  HHOOK hook_handle_ = nullptr;  // 只在钩子线程内读写。

  std::atomic<bool> running_{false};
  std::atomic<bool> enabled_{false};

  /// 钩子存活证据：钩子进程每收到一次 HC_ACTION 就自增，并记下时刻。
  /// 停止捕获时把这两个值连同音频计数写进日志，用来判断「状态显示在跑、
  /// 实际早就不工作」这类无痕故障。
  std::atomic<std::uint64_t> hook_events_{0};
  std::atomic<DWORD> last_hook_tick_{0};
  std::atomic<bool> hook_alive_{false};

  /// 其中由键盘软件（罗技 Options+ 等）用 SendInput 合成的事件数。
  /// 这些事件以前被放行，是「按 F4 就把窗口关掉」的根因。
  std::atomic<std::uint64_t> injected_events_{0};

  /// 捕获期间收到 PBT_APMSUSPEND 的时刻；0 表示这段时间没睡过。
  /// 用来在唤醒时算出睡了多久，写进日志。
  std::atomic<DWORD> suspend_tick_{0};

  /// 当前是否占着 SetThreadExecutionState 的唤醒锁，避免重复下发。
  std::atomic<bool> keep_awake_{false};

  std::mutex queue_mutex_;
  std::deque<KeyEvent> queue_;

  bool pressed_[256] = {};
  bool ctrl_down_ = false;
  bool alt_down_ = false;

  /// 最近一次启动失败的原因，取值 audio / hook / 空串。
  const char* failure_reason_ = "";
  static std::atomic<KeyboardMusic*> binding_;
};

#endif  // RUNNER_KEYBOARD_MUSIC_H_
