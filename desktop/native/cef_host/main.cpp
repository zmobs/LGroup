// LGroup CEF 宿主进程（Windows / 可选组件内 CEF 运行时的独立宿主）
//
// 与 Dart 侧 ProcessCefBrowserBridge 通过 stdio 行协议通信：
//   请求（Dart -> 宿主）：{"id":1,"method":"open","params":{...}}
//   响应（宿主 -> Dart）：{"id":1,"result":...} 或 {"id":1,"error":{"code":-1,"message":"..."}}
//   事件（宿主 -> Dart）：{"event":"sessionClosed","params":{"pluginId":"..."}}
//
// 启动参数：--component-root=<CEF 组件根目录>（含 Release/ 与 Resources/）。
// 宿主可执行文件约定放在 <componentRoot>/Release/lgroup_cef_host.exe，
// 与 libcef.dll 同目录，保证 CEF 子进程能按 exe 目录解析运行时 DLL。

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_cookie.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_display_handler.h"
#include "include/cef_load_handler.h"
#include "include/cef_frame.h"
#include "include/cef_life_span_handler.h"
#include "include/cef_parser.h"
#include "include/cef_request.h"
#include "include/cef_request_context.h"
#include "include/cef_render_handler.h"
#include "include/cef_request_handler.h"
#include "include/cef_resource_request_handler.h"
#include "include/cef_response.h"
#include "include/cef_task.h"
#include "include/cef_values.h"
#include "include/cef_version.h"

namespace {

const char kDefaultUserAgent[] =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36 LGroupCef/1.0";

const char kWindowClassName[] = "LGroupCefSessionWindow";

// ---------------------------------------------------------------------------
// 输出
// ---------------------------------------------------------------------------

std::mutex g_output_mutex;

void SendJsonLine(const std::string& line) {
  std::lock_guard<std::mutex> lock(g_output_mutex);
  std::fwrite(line.data(), 1, line.size(), stdout);
  std::fputc('\n', stdout);
  std::fflush(stdout);
}

void WriteRootValue(CefRefPtr<CefDictionaryValue> dict) {
  CefRefPtr<CefValue> root = CefValue::Create();
  root->SetDictionary(dict);
  CefString json = CefWriteJSON(root, JSON_WRITER_DEFAULT);
  if (json.empty()) {
    return;
  }
  SendJsonLine(json.ToString());
}

void SendResultValue(int id, CefRefPtr<CefValue> result) {
  CefRefPtr<CefDictionaryValue> dict = CefDictionaryValue::Create();
  dict->SetInt("id", id);
  if (result) {
    dict->SetValue("result", result);
  } else {
    dict->SetNull("result");
  }
  WriteRootValue(dict);
}

void SendResultString(int id, const std::string& value) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetString(CefString(value));
  SendResultValue(id, v);
}

void SendResultBool(int id, bool value) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetBool(value);
  SendResultValue(id, v);
}

void SendResultInt(int id, int value) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetInt(value);
  SendResultValue(id, v);
}

void SendResultList(int id, CefRefPtr<CefListValue> list) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetList(list);
  SendResultValue(id, v);
}

void SendResultNull(int id) {
  SendResultValue(id, nullptr);
}

void SendError(int id, const std::string& message, int code = -32000) {
  CefRefPtr<CefDictionaryValue> error = CefDictionaryValue::Create();
  error->SetInt("code", code);
  error->SetString("message", CefString(message));
  CefRefPtr<CefDictionaryValue> dict = CefDictionaryValue::Create();
  dict->SetInt("id", id);
  dict->SetDictionary("error", error);
  WriteRootValue(dict);
}

void SendEvent(const char* event, CefRefPtr<CefDictionaryValue> params) {
  CefRefPtr<CefDictionaryValue> dict = CefDictionaryValue::Create();
  dict->SetString("event", CefString(event));
  if (params) {
    dict->SetDictionary("params", params);
  }
  WriteRootValue(dict);
}

// ---------------------------------------------------------------------------
// 工具
// ---------------------------------------------------------------------------

int64_t NowEpochMs() {
  FILETIME ft;
  GetSystemTimeAsFileTime(&ft);
  ULARGE_INTEGER ul;
  ul.LowPart = ft.dwLowDateTime;
  ul.HighPart = ft.dwHighDateTime;
  const uint64_t kUnixEpochDelta = 116444736000000000ULL;
  return static_cast<int64_t>((ul.QuadPart - kUnixEpochDelta) / 10000ULL);
}

std::string CefVersionShort() {
  std::string version(CEF_VERSION);
  const size_t pos = version.find('+');
  if (pos != std::string::npos) {
    version = version.substr(0, pos);
  }
  return version;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int size = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                       static_cast<int>(wide.size()), nullptr,
                                       0, nullptr, nullptr);
  std::string out(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int size = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                       static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring out(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                      out.data(), size);
  return out;
}

bool FileExists(const std::string& path) {
  const DWORD attrs = GetFileAttributesW(Utf8ToWide(path).c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

bool DirExists(const std::string& path) {
  const DWORD attrs = GetFileAttributesW(Utf8ToWide(path).c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

void CopyDirIfMissing(const std::string& src, const std::string& dst) {
  CreateDirectoryW(Utf8ToWide(dst).c_str(), nullptr);
  WIN32_FIND_DATAW data;
  HANDLE handle = FindFirstFileW(Utf8ToWide(src + "\\*").c_str(), &data);
  if (handle == INVALID_HANDLE_VALUE) {
    return;
  }
  do {
    const std::wstring name = data.cFileName;
    if (name == L"." || name == L"..") {
      continue;
    }
    const std::string srcEntry = src + "\\" + WideToUtf8(name);
    const std::string dstEntry = dst + "\\" + WideToUtf8(name);
    if (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
      CopyDirIfMissing(srcEntry, dstEntry);
    } else if (!FileExists(dstEntry)) {
      CopyFileW(Utf8ToWide(srcEntry).c_str(), Utf8ToWide(dstEntry).c_str(), FALSE);
    }
  } while (FindNextFileW(handle, &data));
  FindClose(handle);
}

void EnsureResourcesBesideExe(const std::string& resourcesDir,
                              const std::string& exeDir) {
  if (!DirExists(resourcesDir)) {
    return;
  }
  CopyDirIfMissing(resourcesDir, exeDir);
}

std::string GetStringParam(CefRefPtr<CefDictionaryValue> params,
                           const char* key,
                           const std::string& fallback = std::string()) {
  if (!params || !params->HasKey(key)) {
    return fallback;
  }
  const CefValueType type = params->GetType(key);
  if (type == VTYPE_STRING) {
    return params->GetString(key).ToString();
  }
  if (type == VTYPE_NULL) {
    return fallback;
  }
  return fallback;
}

bool GetBoolParam(CefRefPtr<CefDictionaryValue> params,
                  const char* key,
                  bool fallback = false) {
  if (!params || !params->HasKey(key)) {
    return fallback;
  }
  return params->GetType(key) == VTYPE_BOOL ? params->GetBool(key) : fallback;
}

int GetIntParam(CefRefPtr<CefDictionaryValue> params,
                const char* key,
                int fallback = 0) {
  if (!params || !params->HasKey(key)) {
    return fallback;
  }
  const CefValueType type = params->GetType(key);
  if (type == VTYPE_INT) {
    return params->GetInt(key);
  }
  if (type == VTYPE_DOUBLE) {
    return static_cast<int>(params->GetDouble(key));
  }
  return fallback;
}

double GetDoubleParam(CefRefPtr<CefDictionaryValue> params,
                      const char* key,
                      double fallback = 0) {
  if (!params || !params->HasKey(key)) {
    return fallback;
  }
  const CefValueType type = params->GetType(key);
  if (type == VTYPE_DOUBLE) {
    return params->GetDouble(key);
  }
  if (type == VTYPE_INT) {
    return static_cast<double>(params->GetInt(key));
  }
  return fallback;
}

class FunctionTask : public CefTask {
 public:
  explicit FunctionTask(std::function<void()> fn) : fn_(std::move(fn)) {}
  void Execute() override {
    if (fn_) {
      fn_();
    }
  }

 private:
  std::function<void()> fn_;
  IMPLEMENT_REFCOUNTING(FunctionTask);
};

void PostUi(std::function<void()> fn) {
  CefPostTask(TID_UI, new FunctionTask(std::move(fn)));
}

// ---------------------------------------------------------------------------
// 会话共享状态（UI / IO 线程共用）
// ---------------------------------------------------------------------------

struct NetworkEntry {
  std::string url;
  std::string method;
  std::map<std::string, std::string> headers;
  std::string requestBody;
  std::string responseBody;
  int statusCode = 0;
  int64_t timestampMs = 0;
  bool isForMainFrame = false;
  bool isRedirect = false;
  std::string source;
};

struct SessionShared {
  std::mutex mutex;
  std::string userAgent = kDefaultUserAgent;
  std::vector<NetworkEntry> network;
  bool useCdpNetwork = false;
  std::map<std::string, NetworkEntry> cdpNetwork;
  std::vector<std::string> cdpOrder;
  std::atomic<int> nextDevToolsId{1};
  std::atomic<int> viewportWidth{1280};
  std::atomic<int> viewportHeight{720};
};

struct InitialCookie {
  std::string name;
  std::string value;
  std::string path;
  std::string domain;
};

struct Session;

const size_t kCdpNetworkBodyLimit = 64 * 1024;
const size_t kCdpNetworkEntryLimit = 500;

struct SessionDevToolsObserver : public CefDevToolsMessageObserver {
  using Callback =
      std::function<void(const std::string& error,
                         CefRefPtr<CefDictionaryValue> result)>;

  explicit SessionDevToolsObserver(std::shared_ptr<SessionShared> shared)
      : shared_(std::move(shared)) {}

  std::shared_ptr<SessionShared> shared_;
  std::map<int, Callback> pending;

  std::string GetString(CefRefPtr<CefDictionaryValue> dict,
                        const char* key) {
    if (!dict || !dict->HasKey(key) || dict->GetType(key) != VTYPE_STRING) {
      return std::string();
    }
    return dict->GetString(key).ToString();
  }

  // 不能在 OnDevToolsEvent 回调里同步重入 DevTools，否则会卡住消息处理。
  void FetchResponseBody(CefRefPtr<CefBrowser> browser,
                         const std::string& requestId,
                         int attempt,
                         CefRefPtr<SessionDevToolsObserver> self) {
    if (!browser || !shared_) {
      return;
    }
    const int messageId = shared_->nextDevToolsId.fetch_add(1);
    pending[messageId] = [shared = shared_, requestId, attempt, browser, self](
                             const std::string& error,
                             CefRefPtr<CefDictionaryValue> result) {
      std::string body;
      if (error.empty() && result &&
          result->HasKey("body") &&
          result->GetType("body") == VTYPE_STRING) {
        body = result->GetString("body").ToString();
      }
      if (!body.empty()) {
        const bool base64 =
            result && result->HasKey("base64Encoded") &&
            result->GetType("base64Encoded") == VTYPE_BOOL &&
            result->GetBool("base64Encoded");
        if (base64) {
          CefRefPtr<CefBinaryValue> binary =
              CefBase64Decode(CefString(body));
          if (binary) {
            const size_t decodedSize = binary->GetSize();
            if (decodedSize > 0) {
              const size_t take =
                  decodedSize > kCdpNetworkBodyLimit ? kCdpNetworkBodyLimit
                                                     : decodedSize;
              std::vector<char> buffer(take);
              binary->GetData(buffer.data(), take, 0);
              body.assign(buffer.data(), take);
            }
          }
        } else if (body.size() > kCdpNetworkBodyLimit) {
          body.resize(kCdpNetworkBodyLimit);
        }
        std::lock_guard<std::mutex> lock(shared->mutex);
        auto it = shared->cdpNetwork.find(requestId);
        if (it != shared->cdpNetwork.end()) {
          it->second.responseBody = body;
        }
        return;
      }
      if (attempt < 2 && self) {
        self->FetchResponseBody(browser, requestId, attempt + 1, self);
      }
    };
    CefRefPtr<CefDictionaryValue> callParams = CefDictionaryValue::Create();
    callParams->SetString("requestId", CefString(requestId));
    PostUi([browser, messageId, callParams]() {
      if (browser && browser->GetHost()) {
        browser->GetHost()->ExecuteDevToolsMethod(
            messageId, CefString("Network.getResponseBody"), callParams);
      }
    });
  }

  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser,
                       const CefString& method,
                       const void* params,
                       size_t params_size) override {
    if (!shared_ || !browser || params_size == 0 || !params) {
      return;
    }
    CefRefPtr<CefValue> root =
        CefParseJSON(params, params_size, JSON_PARSER_RFC);
    if (!root || root->GetType() != VTYPE_DICTIONARY) {
      return;
    }
    CefRefPtr<CefDictionaryValue> dict = root->GetDictionary();
    if (!dict) {
      return;
    }
    const std::string name = method.ToString();
    if (name == "Network.requestWillBeSent") {
      const std::string requestId = GetString(dict, "requestId");
      if (requestId.empty()) {
        return;
      }
      NetworkEntry entry;
      entry.timestampMs = NowEpochMs();
      entry.source = "cdp";
      if (dict->HasKey("type")) {
        entry.isForMainFrame = GetString(dict, "type") == "Document";
      }
      if (dict->HasKey("request") &&
          dict->GetType("request") == VTYPE_DICTIONARY) {
        CefRefPtr<CefDictionaryValue> request = dict->GetDictionary("request");
        entry.url = GetString(request, "url");
        entry.method = GetString(request, "method");
        CefRefPtr<CefDictionaryValue> headers =
            request->HasKey("headers") &&
                    request->GetType("headers") == VTYPE_DICTIONARY
                ? request->GetDictionary("headers")
                : nullptr;
        if (headers) {
          CefDictionaryValue::KeyList keys;
          headers->GetKeys(keys);
          for (const auto& key : keys) {
            if (key.empty()) {
              continue;
            }
            if (headers->HasKey(key) &&
                headers->GetType(key) == VTYPE_STRING) {
              entry.headers[key.ToString()] =
                  headers->GetString(key).ToString();
            }
          }
        }
        const std::string postData = GetString(request, "postData");
        if (!postData.empty()) {
          entry.requestBody = postData.substr(0, 4096);
        }
      }
      std::lock_guard<std::mutex> lock(shared_->mutex);
      if (shared_->cdpNetwork.size() >= kCdpNetworkEntryLimit &&
          shared_->cdpNetwork.find(requestId) == shared_->cdpNetwork.end()) {
        return;
      }
      if (shared_->cdpNetwork.find(requestId) == shared_->cdpNetwork.end()) {
        shared_->cdpOrder.push_back(requestId);
      }
      shared_->cdpNetwork[requestId] = std::move(entry);
      return;
    }
    if (name == "Network.responseReceived") {
      const std::string requestId = GetString(dict, "requestId");
      if (requestId.empty() || !dict->HasKey("response") ||
          dict->GetType("response") != VTYPE_DICTIONARY) {
        return;
      }
      CefRefPtr<CefDictionaryValue> response = dict->GetDictionary("response");
      const std::string url = GetString(response, "url");
      const int statusCode =
          response->HasKey("status") && response->GetType("status") == VTYPE_INT
              ? response->GetInt("status")
              : 0;
      std::lock_guard<std::mutex> lock(shared_->mutex);
      auto it = shared_->cdpNetwork.find(requestId);
      if (it == shared_->cdpNetwork.end()) {
        return;
      }
      if (!url.empty()) {
        it->second.url = url;
      }
      it->second.statusCode = statusCode;
      return;
    }
    if (name == "Network.loadingFinished") {
      const std::string requestId = GetString(dict, "requestId");
      if (requestId.empty()) {
        return;
      }
      {
        std::lock_guard<std::mutex> lock(shared_->mutex);
        if (shared_->cdpNetwork.find(requestId) == shared_->cdpNetwork.end()) {
          return;
        }
      }
      CefRefPtr<SessionDevToolsObserver> self(this);
      FetchResponseBody(browser, requestId, 0, self);
      return;
    }
  }

  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                              int message_id,
                              bool success,
                              const void* result,
                              size_t result_size) override {
    auto it = pending.find(message_id);
    if (it == pending.end()) {
      return;
    }
    Callback cb = std::move(it->second);
    pending.erase(it);
    CefRefPtr<CefDictionaryValue> dict;
    if (result && result_size > 0) {
      CefRefPtr<CefValue> parsed =
          CefParseJSON(result, result_size, JSON_PARSER_RFC);
      if (parsed && parsed->GetType() == VTYPE_DICTIONARY) {
        dict = parsed->GetDictionary();
      }
    }
    if (success) {
      cb(std::string(), dict);
    } else {
      std::string message = "DevTools 方法调用失败";
      if (dict) {
        std::string detail = dict->GetString("message").ToString();
        if (!detail.empty()) {
          message = detail;
        }
      }
      cb(message, nullptr);
    }
  }

  void OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) override {
    std::map<int, Callback> copy;
    copy.swap(pending);
    for (auto& entry : copy) {
      entry.second("DevTools 会话已断开", nullptr);
    }
  }

 private:
  IMPLEMENT_REFCOUNTING(SessionDevToolsObserver);
};

struct Session {
  std::string pluginId;
  bool headless = false;
  std::string title;
  std::string profileDirectory;
  std::string initialUrl;
  std::string currentUrl;
  std::string currentTitle;
  bool is_loading = false;
  bool can_go_back = false;
  bool can_go_forward = false;
  bool state_sent = false;
  std::string last_sent_url;
  std::string last_sent_title;
  bool last_sent_loading = false;
  bool last_sent_can_back = false;
  bool last_sent_can_forward = false;
  HWND hwnd = nullptr;
  bool destroying = false;
  bool openReplied = false;
  bool stdinClosedBeforeClose = false;
  int openRequestId = 0;
  CefRefPtr<CefBrowser> browser;
  CefRefPtr<CefRequestContext> context;
  CefRefPtr<SessionDevToolsObserver> devtools;
  CefRefPtr<CefRegistration> devtoolsRegistration;
  std::shared_ptr<SessionShared> shared = std::make_shared<SessionShared>();
  std::vector<InitialCookie> initialCookies;
  int nextDevToolsId = 1;
  std::string pendingCookieError;
};

std::string g_component_root;
std::map<std::string, std::shared_ptr<Session>> g_sessions;
std::map<HWND, Session*> g_window_sessions;
bool g_stdin_closed = false;
std::atomic<bool> g_quitting{false};

Session* FindSessionByWindow(HWND hwnd) {
  auto it = g_window_sessions.find(hwnd);
  return it == g_window_sessions.end() ? nullptr : it->second;
}

std::shared_ptr<Session> FindSession(const std::string& pluginId) {
  auto it = g_sessions.find(pluginId);
  if (it == g_sessions.end()) {
    return nullptr;
  }
  return it->second;
}

void EmitBrowserState(const std::shared_ptr<Session>& session,
                      bool force = false) {
  if (!session) {
    return;
  }
  if (!force && session->state_sent &&
      session->currentUrl == session->last_sent_url &&
      session->currentTitle == session->last_sent_title &&
      session->is_loading == session->last_sent_loading &&
      session->can_go_back == session->last_sent_can_back &&
      session->can_go_forward == session->last_sent_can_forward) {
    return;
  }
  session->state_sent = true;
  session->last_sent_url = session->currentUrl;
  session->last_sent_title = session->currentTitle;
  session->last_sent_loading = session->is_loading;
  session->last_sent_can_back = session->can_go_back;
  session->last_sent_can_forward = session->can_go_forward;
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetString("pluginId", CefString(session->pluginId));
  params->SetString("url", CefString(session->currentUrl));
  params->SetString("title", CefString(session->currentTitle));
  params->SetBool("isLoading", session->is_loading);
  params->SetBool("canGoBack", session->can_go_back);
  params->SetBool("canGoForward", session->can_go_forward);
  SendEvent("browserState", params);
}

void ReplyOpenSuccess(const std::shared_ptr<Session>& session) {
  if (!session || session->openReplied) {
    return;
  }
  session->openReplied = true;
  SendResultNull(session->openRequestId);
}

void MaybeQuitMessageLoop() {
  if (g_stdin_closed && g_sessions.empty() && !g_quitting.exchange(true)) {
    CefQuitMessageLoop();
  }
}

// ---------------------------------------------------------------------------
// Cookie 工具
// ---------------------------------------------------------------------------

std::string HostFromUrl(const std::string& url) {
  CefURLParts parts;
  if (!CefParseURL(CefString(url), parts)) {
    return std::string();
  }
  return CefString(&parts.host).ToString();
}

bool IsHttpsUrl(const std::string& url) {
  CefURLParts parts;
  if (!CefParseURL(CefString(url), parts)) {
    return false;
  }
  return CefString(&parts.scheme).ToString() == "https";
}

CefCookie BuildCookie(const std::string& url,
                      const std::string& name,
                      const std::string& value,
                      const std::string& path,
                      const std::string& domain) {
  CefCookie cookie;
  CefString(&cookie.name) = CefString(name);
  CefString(&cookie.value) = CefString(value);
  std::string effectivePath = path.empty() ? "/" : path;
  CefString(&cookie.path) = CefString(effectivePath);
  if (!domain.empty()) {
    CefString(&cookie.domain) = CefString(domain);
  }
  cookie.secure = IsHttpsUrl(url) ? 1 : 0;
  cookie.httponly = 0;
  cookie.has_expires = 0;
  return cookie;
}

class CookieCollector : public CefCookieVisitor {
 public:
  struct Item {
    std::string name;
    std::string value;
    std::string domain;
    std::string path;
  };
  std::vector<Item> cookies;
  int requestId = 0;
  bool responded = false;

  bool Visit(const CefCookie& cookie,
             int count,
             int total,
             bool& deleteCookie) override {
    Item item;
    item.name = CefString(&cookie.name).ToString();
    item.value = CefString(&cookie.value).ToString();
    item.domain = CefString(&cookie.domain).ToString();
    item.path = CefString(&cookie.path).ToString();
    cookies.push_back(std::move(item));
    if (total <= 0 || count + 1 >= total) {
      Respond();
    }
    return true;
  }

  void Respond() {
    if (responded) {
      return;
    }
    responded = true;
    CefRefPtr<CefListValue> list = CefListValue::Create();
    size_t index = 0;
    for (const auto& item : cookies) {
      CefRefPtr<CefDictionaryValue> entry = CefDictionaryValue::Create();
      entry->SetString("name", CefString(item.name));
      entry->SetString("value", CefString(item.value));
      if (!item.domain.empty()) {
        entry->SetString("domain", CefString(item.domain));
      }
      if (!item.path.empty()) {
        entry->SetString("path", CefString(item.path));
      }
      list->SetDictionary(index++, entry);
    }
    SendResultList(requestId, list);
  }

 private:
  IMPLEMENT_REFCOUNTING(CookieCollector);
};

class SetCookieCallbackImpl : public CefSetCookieCallback {
 public:
  explicit SetCookieCallbackImpl(std::function<void(bool)> cb)
      : cb_(std::move(cb)) {}
  void OnComplete(bool success) override {
    if (cb_) {
      cb_(success);
    }
  }

 private:
  std::function<void(bool)> cb_;
  IMPLEMENT_REFCOUNTING(SetCookieCallbackImpl);
};

class DeleteCookiesCallbackImpl : public CefDeleteCookiesCallback {
 public:
  explicit DeleteCookiesCallbackImpl(std::function<void(int)> cb)
      : cb_(std::move(cb)) {}
  void OnComplete(int num_deleted) override {
    if (cb_) {
      cb_(num_deleted);
    }
  }

 private:
  std::function<void(int)> cb_;
  IMPLEMENT_REFCOUNTING(DeleteCookiesCallbackImpl);
};

// ---------------------------------------------------------------------------
// 资源请求处理（记录网络请求 + 覆盖 User-Agent）
// ---------------------------------------------------------------------------

class SessionResourceRequestHandler : public CefResourceRequestHandler {
 public:
  explicit SessionResourceRequestHandler(std::shared_ptr<SessionShared> shared)
      : shared_(std::move(shared)) {}

  ReturnValue OnBeforeResourceLoad(CefRefPtr<CefBrowser> browser,
                                   CefRefPtr<CefFrame> frame,
                                   CefRefPtr<CefRequest> request,
                                   CefRefPtr<CefCallback> callback) override {
    if (!request) {
      return RV_CONTINUE;
    }
    std::string userAgent;
    {
      std::lock_guard<std::mutex> lock(shared_->mutex);
      userAgent = shared_->userAgent;
    }
    if (!userAgent.empty()) {
      request->SetHeaderByName(CefString("User-Agent"), CefString(userAgent),
                               true);
    }
    {
      std::lock_guard<std::mutex> lock(shared_->mutex);
      if (shared_->useCdpNetwork) {
        return RV_CONTINUE;
      }
    }

    NetworkEntry entry;
    entry.url = request->GetURL().ToString();
    entry.method = request->GetMethod().ToString();
    CefRequest::HeaderMap headerMap;
    request->GetHeaderMap(headerMap);
    for (const auto& pair : headerMap) {
      entry.headers[pair.first.ToString()] = pair.second.ToString();
    }
    CefRefPtr<CefPostData> postData = request->GetPostData();
    if (postData) {
      CefPostData::ElementVector elements;
      postData->GetElements(elements);
      std::string body;
      for (const auto& element : elements) {
        if (!element || element->GetType() != PDE_TYPE_BYTES) {
          continue;
        }
        const size_t size = element->GetBytesCount();
        if (size == 0) {
          continue;
        }
        std::vector<char> buffer(size);
        const size_t read = element->GetBytes(size, buffer.data());
        const size_t limit = 4096;
        const size_t remaining = limit > body.size() ? limit - body.size() : 0;
        body.append(buffer.data(), read > remaining ? remaining : read);
        if (body.size() >= limit) {
          break;
        }
      }
      entry.requestBody = body;
    }
    entry.timestampMs = NowEpochMs();
    entry.isForMainFrame = frame && frame->IsMain();
    entry.isRedirect = false;
    entry.source = "windowsRequest";
    {
      std::lock_guard<std::mutex> lock(shared_->mutex);
      shared_->network.push_back(std::move(entry));
    }
    return RV_CONTINUE;
  }

  void OnResourceLoadComplete(CefRefPtr<CefBrowser> browser,
                              CefRefPtr<CefFrame> frame,
                              CefRefPtr<CefRequest> request,
                              CefRefPtr<CefResponse> response,
                              URLRequestStatus status,
                              int64_t received_content_length) override {
    if (!request || !response) {
      return;
    }
    const std::string url = request->GetURL().ToString();
    const int statusCode = response->GetStatus();
    std::lock_guard<std::mutex> lock(shared_->mutex);
    if (shared_->useCdpNetwork) {
      return;
    }
    for (auto it = shared_->network.rbegin(); it != shared_->network.rend();
         ++it) {
      if (it->url == url && it->statusCode == 0) {
        it->statusCode = statusCode;
        break;
      }
    }
  }

 private:
  std::shared_ptr<SessionShared> shared_;
  IMPLEMENT_REFCOUNTING(SessionResourceRequestHandler);
};

// ---------------------------------------------------------------------------
// 会话事件处理
// ---------------------------------------------------------------------------

class SessionRequestHandler : public CefRequestHandler {
 public:
  explicit SessionRequestHandler(std::shared_ptr<SessionShared> shared)
      : shared_(std::move(shared)) {}

  CefRefPtr<CefResourceRequestHandler> GetResourceRequestHandler(
      CefRefPtr<CefBrowser> browser,
      CefRefPtr<CefFrame> frame,
      CefRefPtr<CefRequest> request,
      bool is_navigation,
      bool is_download,
      const CefString& request_initiator,
      bool& disable_default_handling) override {
    return new SessionResourceRequestHandler(shared_);
  }

 private:
  std::shared_ptr<SessionShared> shared_;
  IMPLEMENT_REFCOUNTING(SessionRequestHandler);
};

void StartInitialLoad(const std::shared_ptr<Session>& session);

class SessionLifeSpanHandler : public CefLifeSpanHandler {
 public:
  explicit SessionLifeSpanHandler(std::shared_ptr<Session> session)
      : session_(std::move(session)) {}

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    session_->browser = browser;
    auto host = browser->GetHost();
    if (session_->headless) {
      std::lock_guard<std::mutex> lock(session_->shared->mutex);
      session_->shared->useCdpNetwork = true;
    }
    session_->devtools = new SessionDevToolsObserver(session_->shared);
    session_->devtoolsRegistration =
        host->AddDevToolsMessageObserver(session_->devtools);
    if (session_->headless) {
      CefRefPtr<CefDictionaryValue> enableParams =
          CefDictionaryValue::Create();
      enableParams->SetInt("maxTotalBufferSize", 32 * 1024 * 1024);
      enableParams->SetInt("maxResourceBufferSize", 4 * 1024 * 1024);
      const int enableId = session_->shared->nextDevToolsId.fetch_add(1);
      PostUi([browser, enableId, enableParams]() {
        if (browser && browser->GetHost()) {
          browser->GetHost()->ExecuteDevToolsMethod(
              enableId, CefString("Network.enable"), enableParams);
        }
      });
    }

    if (session_->hwnd) {
      RECT rc;
      GetClientRect(session_->hwnd, &rc);
      CefWindowHandle child = host->GetWindowHandle();
      if (child) {
        SetWindowPos(child, nullptr, 0, 0, rc.right - rc.left,
                     rc.bottom - rc.top, SWP_NOZORDER | SWP_SHOWWINDOW);
      }
    } else if (session_->headless) {
      host->SetWindowlessFrameRate(30);
      host->WasResized();
    }

    if (session_->initialCookies.empty()) {
      StartInitialLoad(session_);
      return;
    }

    auto manager = session_->context->GetCookieManager(nullptr);
    if (!manager) {
      StartInitialLoad(session_);
      return;
    }
    auto self = session_;
    auto remaining = std::make_shared<int>(
        static_cast<int>(session_->initialCookies.size()));
    for (const auto& cookie : session_->initialCookies) {
      const CefCookie built =
          BuildCookie(session_->initialUrl, cookie.name, cookie.value,
                      cookie.path, cookie.domain);
      manager->SetCookie(
          CefString(session_->initialUrl), built,
          new SetCookieCallbackImpl([self, remaining](bool ok) {
            if (!ok && self->pendingCookieError.empty()) {
              self->pendingCookieError = "初始 Cookie 写入失败";
            }
            if (--(*remaining) == 0) {
              StartInitialLoad(self);
            }
          }));
    }
  }

  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    // 按 CEF 标准关闭流程：返回 false 让 CEF 向顶层窗口发送关闭通知，
    // 由窗口过程调用 TryCloseBrowser() 确认后再销毁窗口。
    return false;
  }

  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
    if (!session_) {
      return;
    }
    const std::string pluginId = session_->pluginId;
    session_->browser = nullptr;
    if (session_->hwnd) {
      HWND hwnd = session_->hwnd;
      g_window_sessions.erase(hwnd);
      session_->hwnd = nullptr;
      if (IsWindow(hwnd)) {
        DestroyWindow(hwnd);
      }
    }
    auto it = g_sessions.find(pluginId);
    if (it != g_sessions.end() && it->second == session_) {
      g_sessions.erase(it);
    }
    if (session_->devtools) {
      session_->devtools->OnDevToolsAgentDetached(browser);
      session_->devtools = nullptr;
    }
    if (!session_->openReplied) {
      session_->openReplied = true;
      SendError(session_->openRequestId, "浏览器在打开过程中销毁");
    }
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("pluginId", CefString(pluginId));
    SendEvent("sessionClosed", params);
    session_.reset();
    MaybeQuitMessageLoop();
  }

 private:
  std::shared_ptr<Session> session_;
  IMPLEMENT_REFCOUNTING(SessionLifeSpanHandler);
};

class SessionDisplayHandler : public CefDisplayHandler {
 public:
  explicit SessionDisplayHandler(std::shared_ptr<Session> session)
      : session_(std::move(session)) {}

  void OnAddressChange(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    if (!session_ || !frame || !frame->IsMain()) {
      return;
    }
    const std::string address = url.ToString();
    if (address == "about:blank" && !session_->currentUrl.empty() &&
        session_->currentUrl != "about:blank") {
      return;
    }
    session_->currentUrl = address;
    EmitBrowserState(session_);
  }

  void OnTitleChange(CefRefPtr<CefBrowser> browser,
                     const CefString& title) override {
    if (!session_) {
      return;
    }
    session_->currentTitle = title.ToString();
    EmitBrowserState(session_);
  }

 private:
  std::shared_ptr<Session> session_;
  IMPLEMENT_REFCOUNTING(SessionDisplayHandler);
};

class SessionLoadHandler : public CefLoadHandler {
 public:
  explicit SessionLoadHandler(std::shared_ptr<Session> session)
      : session_(std::move(session)) {}

  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser,
                            bool isLoading,
                            bool canGoBack,
                            bool canGoForward) override {
    if (!session_) {
      return;
    }
    session_->is_loading = isLoading;
    session_->can_go_back = canGoBack;
    session_->can_go_forward = canGoForward;
    EmitBrowserState(session_);
  }

  void OnLoadError(CefRefPtr<CefBrowser> browser,
                   CefRefPtr<CefFrame> frame,
                   ErrorCode errorCode,
                   const CefString& errorText,
                   const CefString& failedUrl) override {
    if (!session_ || !frame || !frame->IsMain()) {
      return;
    }
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("pluginId", CefString(session_->pluginId));
    params->SetString("url", failedUrl);
    params->SetInt("errorCode", static_cast<int>(errorCode));
    params->SetString("errorText", errorText);
    SendEvent("browserError", params);
  }

 private:
  std::shared_ptr<Session> session_;
  IMPLEMENT_REFCOUNTING(SessionLoadHandler);
};

/// 无头（windowless/OSR）会话的渲染回调：只提供虚拟视口矩形，不渲染到任何窗口。
class SessionRenderHandler : public CefRenderHandler {
 public:
  explicit SessionRenderHandler(std::shared_ptr<SessionShared> shared)
      : shared_(std::move(shared)) {}

  void GetViewRect(CefRefPtr<CefBrowser> browser, CefRect& rect) override {
    rect = CefRect(0, 0, shared_->viewportWidth.load(),
                   shared_->viewportHeight.load());
  }

  bool GetRootScreenRect(CefRefPtr<CefBrowser> browser,
                         CefRect& rect) override {
    GetViewRect(browser, rect);
    return true;
  }

  bool GetScreenPoint(CefRefPtr<CefBrowser> browser,
                      int viewX,
                      int viewY,
                      int& screenX,
                      int& screenY) override {
    screenX = viewX;
    screenY = viewY;
    return true;
  }

  bool GetScreenInfo(CefRefPtr<CefBrowser> browser,
                     CefScreenInfo& screen_info) override {
    screen_info.device_scale_factor = 1.0f;
    screen_info.depth = 32;
    screen_info.depth_per_component = 8;
    screen_info.is_monochrome = false;
    screen_info.rect = CefRect(0, 0, shared_->viewportWidth.load(),
                               shared_->viewportHeight.load());
    screen_info.available_rect = screen_info.rect;
    return true;
  }

  void OnPaint(CefRefPtr<CefBrowser> browser,
               PaintElementType type,
               const RectList& dirtyRects,
               const void* buffer,
               int width,
               int height) override {}

 private:
  std::shared_ptr<SessionShared> shared_;
  IMPLEMENT_REFCOUNTING(SessionRenderHandler);
};

class SessionClient : public CefClient {
 public:
  explicit SessionClient(std::shared_ptr<Session> session)
      : session_(std::move(session)) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override {
    return new SessionLifeSpanHandler(session_);
  }

  CefRefPtr<CefRequestHandler> GetRequestHandler() override {
    return new SessionRequestHandler(session_->shared);
  }

  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override {
    return new SessionDisplayHandler(session_);
  }

  CefRefPtr<CefLoadHandler> GetLoadHandler() override {
    return new SessionLoadHandler(session_);
  }

  CefRefPtr<CefRenderHandler> GetRenderHandler() override {
    return new SessionRenderHandler(session_->shared);
  }

 private:
  std::shared_ptr<Session> session_;
  IMPLEMENT_REFCOUNTING(SessionClient);
};

// ---------------------------------------------------------------------------
// 窗口过程
// ---------------------------------------------------------------------------

LRESULT CALLBACK SessionWndProc(HWND hwnd,
                                UINT message,
                                WPARAM wparam,
                                LPARAM lparam) {
  Session* session = FindSessionByWindow(hwnd);
  switch (message) {
    case WM_SIZE: {
      if (session && session->browser) {
        CefWindowHandle child = session->browser->GetHost()->GetWindowHandle();
        if (child) {
          const int width = LOWORD(lparam);
          const int height = HIWORD(lparam);
          SetWindowPos(child, nullptr, 0, 0, width, height,
                       SWP_NOZORDER | SWP_SHOWWINDOW);
        }
      }
      return 0;
    }
    case WM_SETFOCUS: {
      if (session && session->browser) {
        session->browser->GetHost()->SetFocus(true);
      }
      return 0;
    }
    case WM_CLOSE: {
      if (session && session->browser && IsWindow(hwnd)) {
        if (!session->browser->GetHost()->TryCloseBrowser()) {
          return 0;
        }
        session->destroying = true;
      }
      return DefWindowProcW(hwnd, message, wparam, lparam);
    }
    case WM_DESTROY: {
      if (session) {
        g_window_sessions.erase(hwnd);
        session->hwnd = nullptr;
      }
      return 0;
    }
    default:
      break;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

void RegisterSessionWindowClass() {
  static bool registered = false;
  if (registered) {
    return;
  }
  WNDCLASSEXW wc;
  std::memset(&wc, 0, sizeof(wc));
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = SessionWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
  wc.lpszClassName = Utf8ToWide(kWindowClassName).c_str();
  RegisterClassExW(&wc);
  registered = true;
}

HWND CreateSessionWindow(const std::string& title) {
  RegisterSessionWindowClass();
  RECT workArea;
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
  const int width = 1280;
  const int height = 860;
  const int x = workArea.left + ((workArea.right - workArea.left) - width) / 2;
  const int y = workArea.top + ((workArea.bottom - workArea.top) - height) / 2;
  const std::wstring wideTitle = Utf8ToWide(title.empty() ? "LGroup CEF" : title);
  HWND hwnd = CreateWindowExW(0, Utf8ToWide(kWindowClassName).c_str(),
                              wideTitle.c_str(),
                              WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, x, y, width,
                              height, nullptr, nullptr,
                              GetModuleHandleW(nullptr), nullptr);
  if (hwnd) {
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);
  }
  return hwnd;
}

// ---------------------------------------------------------------------------
// 会话操作
// ---------------------------------------------------------------------------

void StartInitialLoad(const std::shared_ptr<Session>& session) {
  if (!session || !session->browser) {
    return;
  }
  CefRefPtr<CefFrame> frame = session->browser->GetMainFrame();
  if (frame && !session->initialUrl.empty()) {
    frame->LoadURL(CefString(session->initialUrl));
  }
  ReplyOpenSuccess(session);
}

void CallSessionDevTools(const std::shared_ptr<Session>& session,
                         int requestId,
                         const std::string& method,
                         CefRefPtr<CefDictionaryValue> params,
                         SessionDevToolsObserver::Callback callback) {
  if (!session || !session->browser || !session->devtools) {
    SendError(requestId, "浏览器会话尚未就绪");
    return;
  }
  const int messageId = session->shared->nextDevToolsId.fetch_add(1);
  session->devtools->pending[messageId] = std::move(callback);
  const int assigned = session->browser->GetHost()->ExecuteDevToolsMethod(
      messageId, CefString(method), params);
  if (assigned == 0) {
    session->devtools->pending.erase(messageId);
    SendError(requestId, "DevTools 调用失败：" + method);
  }
}

CefRefPtr<CefValue> ExtractRemoteValue(CefRefPtr<CefDictionaryValue> resultDict) {
  if (!resultDict) {
    return nullptr;
  }
  if (!resultDict->HasKey("result")) {
    return nullptr;
  }
  CefRefPtr<CefValue> remoteValue = resultDict->GetValue("result");
  if (!remoteValue || remoteValue->GetType() != VTYPE_DICTIONARY) {
    return nullptr;
  }
  CefRefPtr<CefDictionaryValue> remote = remoteValue->GetDictionary();
  if (!remote) {
    return nullptr;
  }
  if (remote->HasKey("value")) {
    CefRefPtr<CefValue> value = remote->GetValue("value");
    if (value && value->GetType() != VTYPE_NULL) {
      return value->Copy();
    }
  }
  const std::string type = remote->GetString("type").ToString();
  if (type == "undefined" || type == "null") {
    return nullptr;
  }
  if (type == "string") {
    CefRefPtr<CefValue> str = CefValue::Create();
    str->SetString(remote->GetString("value"));
    return str;
  }
  if (remote->HasKey("description")) {
    CefRefPtr<CefValue> desc = CefValue::Create();
    desc->SetString(remote->GetString("description"));
    return desc;
  }
  return nullptr;
}

std::string ExtractExceptionMessage(CefRefPtr<CefDictionaryValue> resultDict) {
  if (!resultDict || !resultDict->HasKey("exceptionDetails")) {
    return std::string();
  }
  CefRefPtr<CefValue> detailsValue = resultDict->GetValue("exceptionDetails");
  if (!detailsValue || detailsValue->GetType() != VTYPE_DICTIONARY) {
    return std::string();
  }
  CefRefPtr<CefDictionaryValue> details = detailsValue->GetDictionary();
  if (!details) {
    return std::string();
  }
  if (details->HasKey("exception")) {
    CefRefPtr<CefValue> exValue = details->GetValue("exception");
    if (exValue && exValue->GetType() == VTYPE_DICTIONARY) {
      CefRefPtr<CefDictionaryValue> ex = exValue->GetDictionary();
      if (ex) {
        std::string desc = ex->GetString("description").ToString();
        if (!desc.empty()) {
          return desc;
        }
      }
    }
  }
  std::string text = details->GetString("text").ToString();
  if (!text.empty()) {
    return text;
  }
  return "脚本执行异常";
}

void CaptureClip(const std::shared_ptr<Session>& session,
                 int requestId,
                 double x,
                 double y,
                 double width,
                 double height) {
  if (width <= 0 || height <= 0) {
    SendResultNull(requestId);
    return;
  }
  CefRefPtr<CefDictionaryValue> clip = CefDictionaryValue::Create();
  clip->SetDouble("x", x);
  clip->SetDouble("y", y);
  clip->SetDouble("width", width);
  clip->SetDouble("height", height);
  clip->SetDouble("scale", 1.0);
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetString("format", CefString("png"));
  params->SetDictionary("clip", clip);
  params->SetBool("captureBeyondViewport", false);
  params->SetBool("fromSurface", true);
  CallSessionDevTools(
      session, requestId, "Page.captureScreenshot", params,
      [requestId](const std::string& error,
                  CefRefPtr<CefDictionaryValue> result) {
        if (!error.empty()) {
          SendError(requestId, error);
          return;
        }
        std::string data;
        if (result) {
          data = result->GetString("data").ToString();
        }
        if (data.empty()) {
          SendResultNull(requestId);
        } else {
          SendResultString(requestId, data);
        }
      });
}

void HandleEvaluateScript(const std::shared_ptr<Session>& session,
                          int requestId,
                          CefRefPtr<CefDictionaryValue> params) {
  const std::string source = GetStringParam(params, "source");
  CefRefPtr<CefDictionaryValue> devParams = CefDictionaryValue::Create();
  devParams->SetString("expression", CefString(source));
  devParams->SetBool("returnByValue", true);
  devParams->SetBool("awaitPromise", true);
  devParams->SetBool("userGesture", true);
  CallSessionDevTools(
      session, requestId, "Runtime.evaluate", devParams,
      [requestId](const std::string& error,
                  CefRefPtr<CefDictionaryValue> result) {
        if (!error.empty()) {
          SendError(requestId, error);
          return;
        }
        const std::string exception = ExtractExceptionMessage(result);
        if (!exception.empty()) {
          SendError(requestId, exception);
          return;
        }
        CefRefPtr<CefValue> value = ExtractRemoteValue(result);
        SendResultValue(requestId, value);
      });
}

void HandleCaptureRect(const std::shared_ptr<Session>& session,
                       int requestId,
                       CefRefPtr<CefDictionaryValue> params) {
  if (!params || !params->HasKey("rect")) {
    SendError(requestId, "缺少 rect 参数", -32602);
    return;
  }
  CefRefPtr<CefValue> rectValue = params->GetValue("rect");
  if (!rectValue || rectValue->GetType() != VTYPE_DICTIONARY) {
    SendError(requestId, "rect 参数格式错误", -32602);
    return;
  }
  CefRefPtr<CefDictionaryValue> rect = rectValue->GetDictionary();
  const double x = GetDoubleParam(rect, "x");
  const double y = GetDoubleParam(rect, "y");
  const double width = GetDoubleParam(rect, "width");
  const double height = GetDoubleParam(rect, "height");

  // rect 是视口坐标，CDP clip 是页面坐标，需要加上滚动偏移。
  CefRefPtr<CefDictionaryValue> devParams = CefDictionaryValue::Create();
  devParams->SetString(
      "expression",
      CefString("({x: window.scrollX, y: window.scrollY})"));
  devParams->SetBool("returnByValue", true);
  CallSessionDevTools(
      session, requestId, "Runtime.evaluate", devParams,
      [session, requestId, x, y, width, height](
          const std::string& error, CefRefPtr<CefDictionaryValue> result) {
        double scrollX = 0;
        double scrollY = 0;
        if (!error.empty()) {
          SendError(requestId, error);
          return;
        }
        CefRefPtr<CefValue> value = ExtractRemoteValue(result);
        if (value && value->GetType() == VTYPE_DICTIONARY) {
          CefRefPtr<CefDictionaryValue> offset = value->GetDictionary();
          scrollX = GetDoubleParam(offset, "x");
          scrollY = GetDoubleParam(offset, "y");
        }
        CaptureClip(session, requestId, x + scrollX, y + scrollY, width, height);
      });
}

void HandleCaptureElement(const std::shared_ptr<Session>& session,
                          int requestId,
                          CefRefPtr<CefDictionaryValue> params) {
  const std::string selector = GetStringParam(params, "selector");
  if (selector.empty()) {
    SendError(requestId, "缺少 selector 参数", -32602);
    return;
  }
  CefRefPtr<CefValue> selectorValue = CefValue::Create();
  selectorValue->SetString(CefString(selector));
  const std::string quoted =
      CefWriteJSON(selectorValue, JSON_WRITER_DEFAULT).ToString();
  const std::string script =
      "(function(){var el=document.querySelector(" + quoted +
      ");if(!el)return null;el.scrollIntoView({block:'center',inline:'center'});"
      "return new Promise(function(resolve){setTimeout(function(){"
      "var r=el.getBoundingClientRect();"
      "resolve({x:r.left+window.scrollX,y:r.top+window.scrollY,"
      "width:r.width,height:r.height});},60);});})()";
  CefRefPtr<CefDictionaryValue> devParams = CefDictionaryValue::Create();
  devParams->SetString("expression", CefString(script));
  devParams->SetBool("returnByValue", true);
  devParams->SetBool("awaitPromise", true);
  CallSessionDevTools(
      session, requestId, "Runtime.evaluate", devParams,
      [session, requestId](const std::string& error,
                           CefRefPtr<CefDictionaryValue> result) {
        if (!error.empty()) {
          SendError(requestId, error);
          return;
        }
        const std::string exception = ExtractExceptionMessage(result);
        if (!exception.empty()) {
          SendError(requestId, exception);
          return;
        }
        CefRefPtr<CefValue> value = ExtractRemoteValue(result);
        if (!value || value->GetType() != VTYPE_DICTIONARY) {
          SendResultNull(requestId);
          return;
        }
        CefRefPtr<CefDictionaryValue> rect = value->GetDictionary();
        if (!rect || !rect->HasKey("width") || !rect->HasKey("height")) {
          SendResultNull(requestId);
          return;
        }
        CaptureClip(session, requestId, GetDoubleParam(rect, "x"),
                    GetDoubleParam(rect, "y"), GetDoubleParam(rect, "width"),
                    GetDoubleParam(rect, "height"));
      });
}

void HandleCookiesGet(const std::shared_ptr<Session>& session,
                      int requestId,
                      CefRefPtr<CefDictionaryValue> params) {
  const std::string url = GetStringParam(params, "url");
  auto manager = session->context->GetCookieManager(nullptr);
  if (!manager) {
    SendError(requestId, "Cookie 管理器不可用");
    return;
  }
  CefRefPtr<CookieCollector> collector = new CookieCollector();
  collector->requestId = requestId;
  if (!manager->VisitUrlCookies(CefString(url), true, collector)) {
    SendError(requestId, "读取 Cookie 失败");
    return;
  }
  if (!collector->responded) {
    // 异步访问时如果没有匹配的 Cookie，Visit 不会被调用，延迟兜底返回空列表。
    CefPostDelayedTask(
        TID_UI,
        new FunctionTask([collector]() {
          if (!collector->responded) {
            collector->Respond();
          }
        }),
        300);
  }
}

void HandleCookiesSet(const std::shared_ptr<Session>& session,
                      int requestId,
                      CefRefPtr<CefDictionaryValue> params) {
  const std::string url = GetStringParam(params, "url");
  const std::string name = GetStringParam(params, "name");
  const std::string value = GetStringParam(params, "value");
  const std::string path = GetStringParam(params, "path", "/");
  const std::string domain = GetStringParam(params, "domain");
  if (url.empty() || name.empty()) {
    SendError(requestId, "缺少 url 或 name 参数", -32602);
    return;
  }
  auto manager = session->context->GetCookieManager(nullptr);
  if (!manager) {
    SendError(requestId, "Cookie 管理器不可用");
    return;
  }
  const CefCookie cookie = BuildCookie(url, name, value, path, domain);
  manager->SetCookie(
      CefString(url), cookie,
      new SetCookieCallbackImpl(
          [requestId](bool ok) { SendResultBool(requestId, ok); }));
}

void HandleCookiesDelete(const std::shared_ptr<Session>& session,
                         int requestId,
                         CefRefPtr<CefDictionaryValue> params) {
  const std::string url = GetStringParam(params, "url");
  const std::string name = GetStringParam(params, "name");
  auto manager = session->context->GetCookieManager(nullptr);
  if (!manager) {
    SendError(requestId, "Cookie 管理器不可用");
    return;
  }
  manager->DeleteCookies(
      CefString(url), CefString(name),
      new DeleteCookiesCallbackImpl([requestId](int num_deleted) {
        SendResultBool(requestId, num_deleted > 0);
      }));
}

void HandleCookiesClear(const std::shared_ptr<Session>& session,
                        int requestId,
                        CefRefPtr<CefDictionaryValue> params) {
  const std::string url = GetStringParam(params, "url");
  auto manager = session->context->GetCookieManager(nullptr);
  if (!manager) {
    SendError(requestId, "Cookie 管理器不可用");
    return;
  }
  manager->DeleteCookies(
      CefString(url), CefString(),
      new DeleteCookiesCallbackImpl(
          [requestId](int num_deleted) { SendResultBool(requestId, true); }));
}

void HandleTheBrowserCall(const std::shared_ptr<Session>& session,
                          int requestId,
                          const std::string& method,
                          CefRefPtr<CefDictionaryValue> params) {
  if (!session) {
    SendError(requestId, "浏览器会话不存在");
    return;
  }
  if (!session->browser) {
    SendError(requestId, "浏览器会话尚未就绪");
    return;
  }
  CefRefPtr<CefFrame> frame = session->browser->GetMainFrame();
  if (method == "evaluateScript") {
    HandleEvaluateScript(session, requestId, params);
  } else if (method == "currentUrl") {
    if (!frame) {
      SendResultNull(requestId);
    } else {
      SendResultString(requestId, frame->GetURL().ToString());
    }
  } else if (method == "navigate") {
    const std::string url = GetStringParam(params, "url");
    if (url.empty() || !frame) {
      SendError(requestId, "缺少 url 参数", -32602);
      return;
    }
    frame->LoadURL(CefString(url));
    SendResultNull(requestId);
  } else if (method == "goBack") {
    if (session->browser->CanGoBack()) {
      session->browser->GoBack();
    }
    SendResultNull(requestId);
  } else if (method == "goForward") {
    if (session->browser->CanGoForward()) {
      session->browser->GoForward();
    }
    SendResultNull(requestId);
  } else if (method == "reload") {
    session->browser->Reload();
    SendResultNull(requestId);
  } else if (method == "getUserAgent") {
    std::string ua;
    {
      std::lock_guard<std::mutex> lock(session->shared->mutex);
      ua = session->shared->userAgent;
    }
    SendResultString(requestId, ua);
  } else if (method == "setUserAgent") {
    const std::string ua = GetStringParam(params, "userAgent");
    {
      std::lock_guard<std::mutex> lock(session->shared->mutex);
      session->shared->userAgent = ua;
    }
    SendResultNull(requestId);
  } else if (method == "getCookies") {
    HandleCookiesGet(session, requestId, params);
  } else if (method == "setCookie") {
    HandleCookiesSet(session, requestId, params);
  } else if (method == "deleteCookie") {
    HandleCookiesDelete(session, requestId, params);
  } else if (method == "clearCookies") {
    HandleCookiesClear(session, requestId, params);
  } else if (method == "captureRect") {
    HandleCaptureRect(session, requestId, params);
  } else if (method == "captureElement") {
    HandleCaptureElement(session, requestId, params);
  } else if (method == "networkEntries") {
    CefRefPtr<CefListValue> list = CefListValue::Create();
    std::lock_guard<std::mutex> lock(session->shared->mutex);
    std::vector<NetworkEntry> entries;
    if (session->shared->useCdpNetwork) {
      entries.reserve(session->shared->cdpOrder.size());
      for (const auto& requestId : session->shared->cdpOrder) {
        auto it = session->shared->cdpNetwork.find(requestId);
        if (it != session->shared->cdpNetwork.end()) {
          entries.push_back(it->second);
        }
      }
    } else {
      entries = session->shared->network;
    }
    size_t index = 0;
    for (const auto& entry : entries) {
      CefRefPtr<CefDictionaryValue> item = CefDictionaryValue::Create();
      item->SetString("url", CefString(entry.url));
      item->SetString("method", CefString(entry.method));
      CefRefPtr<CefDictionaryValue> headers = CefDictionaryValue::Create();
      for (const auto& header : entry.headers) {
        headers->SetString(CefString(header.first), CefString(header.second));
      }
      item->SetDictionary("headers", headers);
      if (!entry.requestBody.empty()) {
        item->SetString("requestBody", CefString(entry.requestBody));
      }
      if (!entry.responseBody.empty()) {
        item->SetString("responseBody", CefString(entry.responseBody));
      }
      if (entry.statusCode > 0) {
        item->SetInt("statusCode", entry.statusCode);
      }
      item->SetDouble("timestampMs", static_cast<double>(entry.timestampMs));
      item->SetBool("isForMainFrame", entry.isForMainFrame);
      item->SetBool("isRedirect", entry.isRedirect);
      item->SetString("source", CefString(entry.source));
      list->SetDictionary(index++, item);
    }
    SendResultList(requestId, list);
  } else if (method == "clearNetworkEntries") {
    std::lock_guard<std::mutex> lock(session->shared->mutex);
    session->shared->network.clear();
    session->shared->cdpNetwork.clear();
    session->shared->cdpOrder.clear();
    SendResultNull(requestId);
  } else if (method == "setViewport") {
    CefRefPtr<CefDictionaryValue> viewport;
    if (params && params->HasKey("viewport") &&
        params->GetType("viewport") == VTYPE_DICTIONARY) {
      viewport = params->GetDictionary("viewport");
    } else {
      viewport = params;
    }
    int width = viewport ? GetIntParam(viewport, "width", 0) : 0;
    int height = viewport ? GetIntParam(viewport, "height", 0) : 0;
    if (width < 320 || width > 4096 || height < 240 || height > 4096) {
      SendError(requestId, "viewport 尺寸必须在 320x240 到 4096x4096 之间",
                -32602);
      return;
    }
    session->shared->viewportWidth.store(width);
    session->shared->viewportHeight.store(height);
    session->browser->GetHost()->WasResized();
    SendResultNull(requestId);
  } else {
    SendError(requestId, "未知方法: " + method, -32601);
  }
}

std::string SessionKeyOf(CefRefPtr<CefDictionaryValue> params) {
  const std::string sessionId = GetStringParam(params, "sessionId");
  if (!sessionId.empty()) {
    return sessionId;
  }
  return GetStringParam(params, "pluginId");
}

void HandleOpen(int requestId, CefRefPtr<CefDictionaryValue> params) {
  const std::string pluginId = SessionKeyOf(params);
  const std::string url = GetStringParam(params, "url");
  const std::string title = GetStringParam(params, "title", "LGroup 浏览器");
  const std::string profileDirectory = GetStringParam(params, "profileDirectory");
  const std::string mode = GetStringParam(params, "mode", "windowed");
  const bool headless = mode == "headless";
  if (mode != "windowed" && mode != "headless") {
    SendError(requestId, "mode 必须是 windowed 或 headless", -32602);
    return;
  }
  if (pluginId.empty() || url.empty()) {
    SendError(requestId, "缺少 pluginId/sessionId 或 url 参数", -32602);
    return;
  }
  if (g_sessions.find(pluginId) != g_sessions.end()) {
    SendError(requestId, "会话已存在: " + pluginId);
    return;
  }
  if (profileDirectory.empty()) {
    SendError(requestId, "缺少 profileDirectory 参数", -32602);
    return;
  }

  auto session = std::make_shared<Session>();
  session->pluginId = pluginId;
  session->headless = headless;
  session->title = title;
  session->profileDirectory = profileDirectory;
  session->initialUrl = url;
  session->currentUrl = url;
  session->currentTitle = title;
  session->is_loading = true;
  session->openRequestId = requestId;
  if (params && params->HasKey("viewport") &&
      params->GetType("viewport") == VTYPE_DICTIONARY) {
    CefRefPtr<CefDictionaryValue> viewport = params->GetDictionary("viewport");
    if (viewport) {
      const int width = GetIntParam(viewport, "width", 1280);
      const int height = GetIntParam(viewport, "height", 720);
      if (width < 320 || width > 4096 || height < 240 || height > 4096) {
        SendError(requestId, "viewport 尺寸必须在 320x240 到 4096x4096 之间",
                  -32602);
        return;
      }
      session->shared->viewportWidth.store(width);
      session->shared->viewportHeight.store(height);
    }
  }
  const std::string userAgent = GetStringParam(params, "userAgent");
  if (!userAgent.empty()) {
    session->shared->userAgent = userAgent;
  }
  if (params && params->HasKey("initialCookies")) {
    CefRefPtr<CefValue> cookiesValue = params->GetValue("initialCookies");
    if (cookiesValue && cookiesValue->GetType() == VTYPE_LIST) {
      CefRefPtr<CefListValue> cookiesList = cookiesValue->GetList();
      if (cookiesList) {
        for (size_t i = 0; i < cookiesList->GetSize(); ++i) {
          if (cookiesList->GetType(i) != VTYPE_DICTIONARY) {
            continue;
          }
          CefRefPtr<CefDictionaryValue> item = cookiesList->GetDictionary(i);
          if (!item) {
            continue;
          }
          InitialCookie cookie;
          cookie.name = GetStringParam(item, "name");
          cookie.value = GetStringParam(item, "value");
          cookie.path = GetStringParam(item, "path", "/");
          cookie.domain = GetStringParam(item, "domain");
          if (!cookie.name.empty()) {
            session->initialCookies.push_back(std::move(cookie));
          }
        }
      }
    }
  }

  HWND hwnd = nullptr;
  if (!headless) {
    hwnd = CreateSessionWindow(title);
    if (!hwnd) {
      SendError(requestId, "创建浏览器窗口失败");
      return;
    }
    session->hwnd = hwnd;
  }
  g_sessions[pluginId] = session;
  if (hwnd) {
    g_window_sessions[hwnd] = session.get();
  }

  CefRequestContextSettings contextSettings;
  CefString(&contextSettings.cache_path) = CefString(profileDirectory);
  session->context =
      CefRequestContext::CreateContext(contextSettings, nullptr);

  CefWindowInfo windowInfo;
  if (headless) {
    windowInfo.SetAsWindowless(0);
  } else {
    RECT rc;
    GetClientRect(hwnd, &rc);
    const CefRect bounds(0, 0, rc.right - rc.left, rc.bottom - rc.top);
    windowInfo.SetAsChild(hwnd, bounds);
  }

  CefBrowserSettings browserSettings;
  CefRefPtr<SessionClient> client = new SessionClient(session);
  CefBrowserHost::CreateBrowser(windowInfo, client, CefString("about:blank"),
                                browserSettings, nullptr, session->context);
}

void HandleClose(int requestId, CefRefPtr<CefDictionaryValue> params) {
  const std::string pluginId = SessionKeyOf(params);
  auto session = FindSession(pluginId);
  if (!session || !session->browser) {
    SendResultNull(requestId);
    return;
  }
  if (session->hwnd && IsWindow(session->hwnd)) {
    PostMessageW(session->hwnd, WM_CLOSE, 0, 0);
  } else {
    session->browser->GetHost()->CloseBrowser(true);
  }
  SendResultNull(requestId);
}

void HandleProbe(int requestId, CefRefPtr<CefDictionaryValue> params) {
  std::string root = GetStringParam(params, "componentRoot");
  if (root.empty()) {
    root = g_component_root;
  }
  while (!root.empty() && (root.back() == '\\' || root.back() == '/')) {
    root.pop_back();
  }
  CefRefPtr<CefDictionaryValue> result = CefDictionaryValue::Create();
  const std::string runtimeDir = root + "\\Release";
  const std::string resourcesDir = root + "\\Resources";
  const std::string libcef = runtimeDir + "\\libcef.dll";
  const bool ok = FileExists(libcef) && DirExists(resourcesDir);
  result->SetBool("available", ok);
  result->SetString("version", CefString(CefVersionShort()));
  result->SetString(
      "message",
      CefString(ok ? "CEF 宿主进程就绪"
                   : "CEF 组件目录缺少 Release/libcef.dll 或 Resources"));
  CefRefPtr<CefValue> value = CefValue::Create();
  value->SetDictionary(result);
  SendResultValue(requestId, value);
}

void HandleRequest(int requestId,
                   const std::string& method,
                   CefRefPtr<CefDictionaryValue> params) {
  if (method == "probe") {
    HandleProbe(requestId, params);
    return;
  }
  if (method == "open") {
    HandleOpen(requestId, params);
    return;
  }
  if (method == "close") {
    HandleClose(requestId, params);
    return;
  }
  const std::string pluginId = SessionKeyOf(params);
  auto session = FindSession(pluginId);
  if (!session) {
    SendError(requestId, "浏览器会话不存在: " + pluginId);
    return;
  }
  HandleTheBrowserCall(session, requestId, method, params);
}

class HostApp : public CefApp {
 public:
  HostApp() = default;

  void OnBeforeCommandLineProcessing(
      const CefString& process_type,
      CefRefPtr<CefCommandLine> command_line) override {
    if (process_type.empty() && command_line) {
      command_line->AppendSwitch("disable-gpu");
      command_line->AppendSwitch("disable-background-timer-throttling");
      command_line->AppendSwitch("disable-renderer-backgrounding");
      command_line->AppendSwitch("disable-backgrounding-occluded-windows");
    }
  }

 private:
  IMPLEMENT_REFCOUNTING(HostApp);
};

}  // namespace

int wmain(int argc, wchar_t** argv) {
  for (int i = 1; i < argc; ++i) {
    const std::wstring arg = argv[i];
    const std::wstring prefix = L"--component-root=";
    if (arg.rfind(prefix, 0) == 0) {
      g_component_root = WideToUtf8(arg.substr(prefix.size()));
    }
  }

  wchar_t exePathBuffer[MAX_PATH] = {0};
  GetModuleFileNameW(nullptr, exePathBuffer, MAX_PATH);
  const std::string exePath = WideToUtf8(exePathBuffer);

  // CEF 158 按可执行文件所在目录加载 icudtl.dat / *.pak / locales，
  // 首次启动时把组件 Resources 目录内容补齐到 exe 所在目录（已存在则跳过）。
  std::string exeDir = exePath;
  const size_t lastSlash = exeDir.find_last_of('\\');
  if (lastSlash != std::string::npos) {
    exeDir = exeDir.substr(0, lastSlash);
  }
  if (!g_component_root.empty()) {
    EnsureResourcesBesideExe(g_component_root + "\\Resources", exeDir);
  }

  CefMainArgs main_args(GetModuleHandleW(nullptr));
  CefRefPtr<HostApp> app = new HostApp();
  const int subprocessCode = CefExecuteProcess(main_args, app, nullptr);
  if (subprocessCode >= 0) {
    return subprocessCode;
  }

  CefSettings settings;
  settings.no_sandbox = true;
  settings.persist_session_cookies = true;
  settings.windowless_rendering_enabled = true;
  CefString(&settings.browser_subprocess_path) = CefString(exePath);


  if (!CefInitialize(main_args, settings, app, nullptr)) {
    return 1;
  }

  std::thread stdinThread([]() {
    std::string line;
    while (std::getline(std::cin, line)) {
      if (line.empty()) {
        continue;
      }
      PostUi([line]() {
        CefRefPtr<CefValue> root =
            CefParseJSON(CefString(line), JSON_PARSER_RFC);
        if (!root || root->GetType() != VTYPE_DICTIONARY) {
          return;
        }
        CefRefPtr<CefDictionaryValue> dict = root->GetDictionary();
        if (!dict) {
          return;
        }
        const int id = GetIntParam(dict, "id", 0);
        const std::string method = GetStringParam(dict, "method");
        CefRefPtr<CefDictionaryValue> params;
        if (dict->HasKey("params") &&
            dict->GetType("params") == VTYPE_DICTIONARY) {
          params = dict->GetDictionary("params");
        }
        HandleRequest(id, method, params);
      });
    }
    PostUi([]() {
      g_stdin_closed = true;
      std::vector<std::shared_ptr<Session>> sessions;
      for (auto& entry : g_sessions) {
        sessions.push_back(entry.second);
      }
      for (auto& session : sessions) {
        if (!session) {
          continue;
        }
        if (session->browser) {
          if (session->hwnd && IsWindow(session->hwnd)) {
            PostMessageW(session->hwnd, WM_CLOSE, 0, 0);
          } else {
            session->browser->GetHost()->CloseBrowser(true);
          }
        } else {
          if (!session->openReplied) {
            session->openReplied = true;
            SendError(session->openRequestId, "宿主机退出，浏览器尚未打开");
          }
          if (session->hwnd) {
            HWND hwnd = session->hwnd;
            g_window_sessions.erase(hwnd);
            session->hwnd = nullptr;
            DestroyWindow(hwnd);
          }
          g_sessions.erase(session->pluginId);
        }
      }
      MaybeQuitMessageLoop();
    });
  });
  stdinThread.detach();

  CefRunMessageLoop();
  CefShutdown();
  return 0;
}
