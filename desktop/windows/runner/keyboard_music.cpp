#include "keyboard_music.h"

#include <flutter/method_result.h>

#include <chrono>
#include <utility>

namespace {

const char* SoundName(KeyboardMusicAudio::Sound sound) {
  switch (sound) {
    case KeyboardMusicAudio::Sound::kClick:
      return "click";
    case KeyboardMusicAudio::Sound::kKick:
      return "kick";
    case KeyboardMusicAudio::Sound::kSnare:
      return "snare";
    case KeyboardMusicAudio::Sound::kHat:
      return "hat";
    case KeyboardMusicAudio::Sound::kTom:
      return "tom";
    case KeyboardMusicAudio::Sound::kNone:
      break;
  }
  return "none";
}

/// 按扫描码把主键区分成左右两半，给打字音一点声场宽度。
float PanForScan(int scan) {
  struct Row {
    int start;
    int end;
  };
  static const Row kRows[] = {
      {0x02, 0x0D},  // 数字行 1…=
      {0x10, 0x1B},  // Q…]
      {0x1E, 0x28},  // A…'
      {0x2C, 0x35},  // Z…/
  };
  for (const Row& row : kRows) {
    if (scan < row.start || scan > row.end) {
      continue;
    }
    const float position = static_cast<float>(scan - row.start) /
                           static_cast<float>(row.end - row.start);
    return position * 1.4f - 0.7f;
  }
  return 0.0f;
}

struct SoundSpec {
  KeyboardMusicAudio::Sound sound = KeyboardMusicAudio::Sound::kClick;
  float gain = 0.55f;
  float pan = 0.0f;
};

/// 旋律音级：每一行独立，行内从左到右递增（五声音阶）。
/// 只对 [KeyboardMusicAudio::Sound::kClick] 生效（木琴 / 芯片音风格）。
int MelodyNoteForScan(int scan) {
  struct Range {
    int start;
    int end;
  };
  static const Range kRanges[] = {
      {0x02, 0x0D},  // 数字行 1…=
      {0x10, 0x1B},  // Q…]
      {0x1E, 0x28},  // A…'
      {0x2C, 0x35},  // Z…/
  };
  for (const Range& range : kRanges) {
    if (scan >= range.start && scan <= range.end) {
      const int index = scan - range.start;
      return index < KeyboardMusicAudio::kMelodyNotes
                 ? index
                 : KeyboardMusicAudio::kMelodyNotes - 1;
    }
  }
  return 0;
}

/// 按键到音色的映射。与 `lib/screens/keyboard_music_page.dart` 中的按键
/// 说明表保持一致：空格=底鼓、回车=军鼓、退格=踩镲、Tab/Esc=嗵鼓。
SoundSpec SoundFor(int vk, int scan) {
  SoundSpec spec;
  switch (vk) {
    case VK_SPACE:
      spec.sound = KeyboardMusicAudio::Sound::kKick;
      spec.gain = 0.85f;
      break;
    case VK_RETURN:
      spec.sound = KeyboardMusicAudio::Sound::kSnare;
      spec.gain = 0.8f;
      spec.pan = 0.25f;
      break;
    case VK_BACK:
      spec.sound = KeyboardMusicAudio::Sound::kHat;
      spec.gain = 0.7f;
      spec.pan = -0.25f;
      break;
    case VK_TAB:
      spec.sound = KeyboardMusicAudio::Sound::kTom;
      spec.gain = 0.8f;
      spec.pan = 0.35f;
      break;
    case VK_ESCAPE:
      spec.sound = KeyboardMusicAudio::Sound::kTom;
      spec.gain = 0.65f;
      spec.pan = -0.45f;
      break;
    case VK_LSHIFT:
    case VK_RSHIFT:
    case VK_LCONTROL:
    case VK_RCONTROL:
    case VK_LMENU:
    case VK_RMENU:
    case VK_LWIN:
    case VK_RWIN:
    case VK_CAPITAL:
    case VK_APPS:
      // 纯修饰键只做界面高亮，不发声，避免组合键时一直响。
      spec.sound = KeyboardMusicAudio::Sound::kNone;
      break;
    default:
      spec.sound = KeyboardMusicAudio::Sound::kClick;
      spec.pan = PanForScan(scan);
      break;
  }
  return spec;
}

double ReadVolume(const flutter::EncodableValue* arguments) {
  const double kDefaultVolume = 0.75;
  if (arguments == nullptr) {
    return kDefaultVolume;
  }
  const auto* map = std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return kDefaultVolume;
  }
  const auto it = map->find(flutter::EncodableValue("volume"));
  if (it == map->end()) {
    return kDefaultVolume;
  }
  if (const auto* value = std::get_if<double>(&it->second)) {
    return *value;
  }
  if (const auto* value = std::get_if<int32_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  if (const auto* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  return kDefaultVolume;
}

int ReadStyle(const flutter::EncodableValue* arguments) {
  const int kDefault = static_cast<int>(KeyboardMusicAudio::Style::kMarimba);
  if (arguments == nullptr) {
    return kDefault;
  }
  const auto* map = std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return kDefault;
  }
  const auto it = map->find(flutter::EncodableValue("style"));
  if (it == map->end()) {
    return kDefault;
  }
  const auto* value = std::get_if<std::string>(&it->second);
  if (value == nullptr) {
    return kDefault;
  }
  if (*value == "typewriter") {
    return static_cast<int>(KeyboardMusicAudio::Style::kTypewriter);
  }
  if (*value == "chip") {
    return static_cast<int>(KeyboardMusicAudio::Style::kChip);
  }
  return kDefault;
}

int ReadInt(const flutter::EncodableValue* arguments, const char* key,
            int fallback) {
  if (arguments == nullptr) {
    return fallback;
  }
  const auto* map = std::get_if<flutter::EncodableMap>(arguments);
  if (map == nullptr) {
    return fallback;
  }
  const auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return fallback;
  }
  if (const auto* value = std::get_if<int32_t>(&it->second)) {
    return *value;
  }
  if (const auto* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*value);
  }
  return fallback;
}

}  // namespace

std::atomic<KeyboardMusic*> KeyboardMusic::binding_(nullptr);

KeyboardMusic::KeyboardMusic(flutter::BinaryMessenger* messenger, HWND window)
    : messenger_(messenger), window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger_, "dobuilder/keyboard_music",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  // 音频线程自救失败（设备被切换且重开不起来）时，投递到 UI 线程统一收尾：
  // 否则钩子继续吞键盘、却一点声音都没有，用户只能以为「捕获被打断了」。
  audio_.SetFailureCallback(
      [this]() { ::PostMessageW(window_, kAudioLostMessage, 0, 0); });
}

KeyboardMusic::~KeyboardMusic() {
  StopInternal();
  if (channel_ != nullptr) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
}

bool KeyboardMusic::HandleWindowMessage(UINT message, WPARAM wparam,
                                        LPARAM /*lparam*/) {
  if (message == WM_POWERBROADCAST) {
    HandlePowerBroadcast(static_cast<DWORD>(wparam));
    // 故意不消费：Flutter 引擎还要靠这条消息更新 App 生命周期。
    return false;
  }
  if (message == kKeyEventMessage) {
    FlushKeyEvents();
    return true;
  }
  if (message == kStoppedMessage) {
    const bool was_running = running_.load();
    StopInternal();
    if (was_running) {
      PublishStopped("emergency");
    }
    return true;
  }
  if (message == kHookExitMessage || message == kAudioLostMessage) {
    // 钩子线程退出 / 音频彻底失效：两层就地收尾，交给 Dart 显示原因。
    const bool was_running = running_.load();
    StopInternal();
    if (was_running) {
      PublishStopped(message == kHookExitMessage ? "hookexit" : "audiolost");
    }
    return true;
  }
  return false;
}

void KeyboardMusic::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "start") {
    const double volume = ReadVolume(call.arguments());
    audio_.SetVolume(volume);
    audio_.SetStyle(ReadStyle(call.arguments()));
    const bool started = StartInternal(volume);
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("ok")] = flutter::EncodableValue(started);
    payload[flutter::EncodableValue("error")] =
        flutter::EncodableValue(std::string(failure_reason_));
    result->Success(flutter::EncodableValue(payload));
    return;
  }
  if (method == "stop") {
    StopInternal();
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "setVolume") {
    audio_.SetVolume(ReadVolume(call.arguments()));
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "setStyle") {
    audio_.SetStyle(ReadStyle(call.arguments()));
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "isRunning") {
    result->Success(flutter::EncodableValue(running_.load()));
    return;
  }
  if (method == "diagnostics") {
    // 停止捕获、界面心跳都靠这份快照判断「是不是早就不工作了」。
    const DWORD last = last_hook_tick_.load();
    flutter::EncodableMap payload;
    payload[flutter::EncodableValue("running")] =
        flutter::EncodableValue(running_.load());
    payload[flutter::EncodableValue("hookAlive")] =
        flutter::EncodableValue(hook_alive_.load());
    payload[flutter::EncodableValue("hookEvents")] =
        flutter::EncodableValue(static_cast<int64_t>(hook_events_.load()));
    payload[flutter::EncodableValue("injectedEvents")] =
        flutter::EncodableValue(static_cast<int64_t>(injected_events_.load()));
    payload[flutter::EncodableValue("msSinceLastHook")] =
        flutter::EncodableValue(last == 0 ? -1 : static_cast<int64_t>(
                                                 ::GetTickCount() - last));
    payload[flutter::EncodableValue("audioRunning")] =
        flutter::EncodableValue(audio_.IsRunning());
    payload[flutter::EncodableValue("audioState")] =
        flutter::EncodableValue(static_cast<int32_t>(audio_.state()));
    payload[flutter::EncodableValue("audioWriteFailures")] =
        flutter::EncodableValue(
            static_cast<int64_t>(audio_.write_failures()));
    payload[flutter::EncodableValue("audioReopens")] =
        flutter::EncodableValue(static_cast<int32_t>(audio_.reopens()));
    result->Success(flutter::EncodableValue(payload));
    return;
  }
  if (method == "startAudio") {
    // 播放模式单独开音频：不装钩子、不拦截键盘，只把音源准备好。
    const double volume = ReadVolume(call.arguments());
    audio_.SetVolume(volume);
    audio_.SetStyle(ReadStyle(call.arguments()));
    const bool started = audio_.IsRunning() || audio_.Start(volume);
    result->Success(flutter::EncodableValue(started));
    return;
  }
  if (method == "stopAudio") {
    // 捕获期间音频归捕获用，别被播放模式顺手关掉。
    if (!running_.load()) {
      audio_.Stop();
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }
  if (method == "playNote") {
    const int vk = ReadInt(call.arguments(), "vk", -1);
    const int scan = ReadInt(call.arguments(), "scan", 0);
    result->Success(flutter::EncodableValue(PlayNote(vk, scan)));
    return;
  }
  result->NotImplemented();
}

bool KeyboardMusic::PlayNote(int vk, int scan) {
  if (vk < 0 || vk > 255) {
    return false;
  }
  if (!audio_.IsRunning()) {
    return false;
  }
  const SoundSpec spec = SoundFor(vk, scan);
  if (spec.sound == KeyboardMusicAudio::Sound::kNone) {
    return false;
  }
  const int note = spec.sound == KeyboardMusicAudio::Sound::kClick
                       ? MelodyNoteForScan(scan)
                       : -1;
  audio_.NoteOn(spec.sound, spec.gain, spec.pan, note);
  return true;
}

bool KeyboardMusic::StartInternal(double volume) {
  if (running_.load()) {
    return true;
  }
  failure_reason_ = "";

  // 先确认音频设备可用：没有声音的「全局拦截」只会让键盘失灵。
  if (!audio_.Start(volume)) {
    failure_reason_ = "audio";
    return false;
  }

  for (bool& state : pressed_) {
    state = false;
  }
  ctrl_down_ = false;
  alt_down_ = false;
  hook_events_.store(0);
  last_hook_tick_.store(0);
  hook_alive_.store(false);
  injected_events_.store(0);
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    queue_.clear();
  }
  {
    std::lock_guard<std::mutex> lock(hook_mutex_);
    thread_started_ = false;
    hook_reported_ = false;
    hook_installed_ = false;
    hook_thread_id_ = 0;
  }

  binding_.store(this);
  enabled_.store(true);
  running_.store(true);
  hook_thread_ = std::thread(&KeyboardMusic::HookThreadMain, this);

  bool installed = false;
  DWORD thread_id = 0;
  {
    std::unique_lock<std::mutex> lock(hook_mutex_);
    hook_ready_.wait_for(lock, std::chrono::seconds(3),
                         [this] { return hook_reported_; });
    installed = hook_installed_;
    thread_id = hook_thread_id_;
  }
  if (!installed) {
    // 钩子没装上：先让钩子线程退出（它可能已经进入消息循环），再回收音频。
    failure_reason_ = "hook";
    enabled_.store(false);
    running_.store(false);
    binding_.store(nullptr);
    if (thread_id != 0) {
      ::PostThreadMessageW(thread_id, WM_QUIT, 0, 0);
    }
    if (hook_thread_.joinable()) {
      hook_thread_.join();
    }
    {
      std::lock_guard<std::mutex> lock(hook_mutex_);
      hook_thread_id_ = 0;
    }
    SetKeepAwake(false);
    audio_.Stop();
    return false;
  }
  // 捕获期间键盘就是乐器：用户可能连着弹很久、完全不碰鼠标，Windows 会把
  // 这段时间当成闲置，到点息屏甚至睡眠（日志里表现为「捕获中突然断掉」）。
  SetKeepAwake(true);
  return true;
}

void KeyboardMusic::StopInternal() {
  running_.store(false);
  enabled_.store(false);
  hook_alive_.store(false);
  binding_.store(nullptr);

  DWORD thread_id = 0;
  {
    std::lock_guard<std::mutex> lock(hook_mutex_);
    thread_id = hook_thread_id_;
  }
  if (thread_id != 0) {
    ::PostThreadMessageW(thread_id, WM_QUIT, 0, 0);
  }
  if (hook_thread_.joinable()) {
    hook_thread_.join();
  }
  {
    std::lock_guard<std::mutex> lock(hook_mutex_);
    hook_thread_id_ = 0;
  }

  audio_.Stop();

  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    queue_.clear();
  }
  SetKeepAwake(false);
}

void KeyboardMusic::HookThreadMain() {
  // 先创建消息队列并登记线程 id，Stop 才能可靠地投递 WM_QUIT。
  MSG message = {};
  ::PeekMessageW(&message, nullptr, 0, 0, PM_NOREMOVE);
  const DWORD thread_id = ::GetCurrentThreadId();
  {
    std::lock_guard<std::mutex> lock(hook_mutex_);
    hook_thread_id_ = thread_id;
    thread_started_ = true;
  }
  hook_ready_.notify_all();

  hook_handle_ = ::SetWindowsHookExW(
      WH_KEYBOARD_LL, &KeyboardMusic::LowLevelKeyboardProc,
      ::GetModuleHandleW(nullptr), 0);

  {
    std::lock_guard<std::mutex> lock(hook_mutex_);
    hook_installed_ = hook_handle_ != nullptr;
    hook_reported_ = true;
  }
  hook_ready_.notify_all();

  if (hook_handle_ == nullptr) {
    return;
  }
  hook_alive_.store(true);

  while (::GetMessageW(&message, nullptr, 0, 0) > 0) {
    ::TranslateMessage(&message);
    ::DispatchMessageW(&message);
  }

  hook_alive_.store(false);
  ::UnhookWindowsHookEx(hook_handle_);
  hook_handle_ = nullptr;

  // 正常停止时 running_ 已经是 false；这里还为 true 说明消息循环自己退出了
  // （例如 GetMessageW 返回 -1），钩子已经被卸下，必须让上层知道。
  if (running_.load()) {
    ::PostMessageW(window_, kHookExitMessage, 0, 0);
  }
}

void KeyboardMusic::FlushKeyEvents() {
  std::deque<KeyEvent> events;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    if (queue_.empty()) {
      return;
    }
    events.swap(queue_);
  }
  if (channel_ == nullptr) {
    return;
  }
  flutter::EncodableList list;
  for (const KeyEvent& event : events) {
    flutter::EncodableMap item;
    item[flutter::EncodableValue("vk")] = flutter::EncodableValue(event.vk);
    item[flutter::EncodableValue("scan")] = flutter::EncodableValue(event.scan);
    item[flutter::EncodableValue("down")] = flutter::EncodableValue(event.down);
    item[flutter::EncodableValue("sound")] =
        flutter::EncodableValue(std::string(SoundName(event.sound)));
    list.push_back(flutter::EncodableValue(item));
  }
  channel_->InvokeMethod("keys",
                         std::make_unique<flutter::EncodableValue>(list));
}

void KeyboardMusic::PublishStopped(const char* reason) {
  if (channel_ == nullptr) {
    return;
  }
  channel_->InvokeMethod(
      "stopped",
      std::make_unique<flutter::EncodableValue>(std::string(reason)));
}

void KeyboardMusic::PublishPower(const char* event, int seconds) {
  if (channel_ == nullptr) {
    return;
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("event")] =
      flutter::EncodableValue(std::string(event));
  payload[flutter::EncodableValue("seconds")] =
      flutter::EncodableValue(seconds);
  channel_->InvokeMethod("power",
                         std::make_unique<flutter::EncodableValue>(payload));
}

void KeyboardMusic::HandlePowerBroadcast(DWORD event) {
  switch (event) {
    case PBT_APMSUSPEND: {
      const bool was_running = running_.load();
      if (!was_running) {
        return;
      }
      // 睡眠期间钩子收不到键，用户回来看到的是锁屏；不主动收尾的话，
      // 页面会一直显示「捕获中」，看起来像程序自己重启过。
      suspend_tick_.store(::GetTickCount());
      PublishPower("suspend", 0);
      StopInternal();
      PublishStopped("systemSleep");
      return;
    }
    case PBT_APMRESUMEAUTOMATIC: {
      const DWORD suspended_at = suspend_tick_.exchange(0);
      const bool was_running = running_.load();
      if (suspended_at == 0 && !was_running) {
        return;
      }
      const int seconds = suspended_at == 0
                              ? 0
                              : static_cast<int>((::GetTickCount() - suspended_at) /
                                                 1000);
      PublishPower("resume", seconds);
      // 少数路径只投递唤醒不投递挂起：这时捕获还开着，同样要收尾。
      if (was_running) {
        StopInternal();
        PublishStopped("systemSleep");
      }
      return;
    }
    default:
      return;
  }
}

void KeyboardMusic::SetKeepAwake(bool enabled) {
  if (keep_awake_.exchange(enabled) == enabled) {
    return;
  }
  // ES_* 是「调用线程」的状态：这里始终在 UI 线程调用，线程活到进程退出，
  // 所以唤醒锁不会因为某条临时线程结束而被系统清掉。
  ::SetThreadExecutionState(
      enabled ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED)
              : ES_CONTINUOUS);
}

void KeyboardMusic::DispatchKey(int vk, int scan, bool down) {
  if (vk < 0 || vk > 255) {
    return;
  }

  if (vk == VK_CONTROL || vk == VK_LCONTROL || vk == VK_RCONTROL) {
    ctrl_down_ = down;
  } else if (vk == VK_MENU || vk == VK_LMENU || vk == VK_RMENU) {
    alt_down_ = down;
  }

  // 紧急停止：Ctrl+Alt+Q。捕获期间所有按键都被拦截，必须留一条纯键盘的退路。
  if (down && ctrl_down_ && alt_down_ && vk == 'Q') {
    enabled_.store(false);
    ::PostMessageW(window_, kStoppedMessage, 0, 0);
    return;
  }

  if (down) {
    if (pressed_[vk]) {
      // 长按的系统重复键不再发声，避免一连串噪音。
      return;
    }
    pressed_[vk] = true;
  } else {
    pressed_[vk] = false;
  }

  const SoundSpec spec = SoundFor(vk, scan);
  if (down && spec.sound != KeyboardMusicAudio::Sound::kNone) {
    const int note = spec.sound == KeyboardMusicAudio::Sound::kClick
                         ? MelodyNoteForScan(scan)
                         : -1;
    audio_.NoteOn(spec.sound, spec.gain, spec.pan, note);
  }

  bool should_post = false;
  {
    std::lock_guard<std::mutex> lock(queue_mutex_);
    should_post = queue_.empty();
    queue_.push_back(KeyEvent{vk, scan, down, spec.sound});
  }
  if (should_post) {
    ::PostMessageW(window_, kKeyEventMessage, 0, 0);
  }
}

LRESULT CALLBACK KeyboardMusic::LowLevelKeyboardProc(int code,
                                                     WPARAM wparam,
                                                     LPARAM lparam) {
  if (code == HC_ACTION) {
    KeyboardMusic* self = binding_.load();
    const auto* info = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lparam);
    if (self != nullptr) {
      // 钩子被调用本身就是「它还活着」的证据，先记账再做别的判断。
      self->hook_events_.fetch_add(1, std::memory_order_relaxed);
      self->last_hook_tick_.store(::GetTickCount(), std::memory_order_relaxed);
      if (info != nullptr && (info->flags & LLKHF_INJECTED) != 0) {
        self->injected_events_.fetch_add(1, std::memory_order_relaxed);
      }
    }
    // 注入事件也必须吞掉：罗技 Options+ 之类的键盘软件会把某些键改写成
    // SendInput 合成序列（实测按 F4 会过来一对 injected 的 Alt+F4），
    // 放行就等于让窗口被关掉——用户看到的是「按一下 F4 程序就退了」。
    if (self != nullptr && self->enabled_.load() && info != nullptr) {
      const bool down = wparam == WM_KEYDOWN || wparam == WM_SYSKEYDOWN;
      self->DispatchKey(static_cast<int>(info->vkCode),
                        static_cast<int>(info->scanCode), down);
      // 返回非 0 表示吞掉这次按键：其他程序收不到任何输入。
      return 1;
    }
  }
  return ::CallNextHookEx(nullptr, code, wparam, lparam);
}
