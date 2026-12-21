import Cocoa
import FlutterMacOS
import Security

@main
class AppDelegate: FlutterAppDelegate {
  /// 持有后台活动声明期间 App Nap 不会节流定时器，分身的 WebSocket 心跳才稳定。
  private static var backgroundActivity: NSObjectProtocol?

  override func applicationDidFinishLaunching(_ aNotification: Notification) {
    super.applicationDidFinishLaunching(aNotification)
    // 隐藏到菜单栏后 AppKit 可能把 App 判为空闲自动终止；显式关闭。
    ProcessInfo.processInfo.disableAutomaticTermination("DoBuilder Agent 后台常驻")
    if Self.backgroundActivity == nil {
      Self.backgroundActivity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated],
        reason: "DoBuilder Agent 后台接单"
      )
    }
  }

  /// 关闭窗口后继续驻留菜单栏；真正退出走托盘菜单或 Cmd+Q。
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// 从 Finder / Dock 重新打开时，让运行中的实例把主窗口拉回前台。
  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    AppChannels.lifecycle?.invokeMethod("activate", arguments: nil)
    return true
  }

  /// 「用 DoBuilder 打开」传入的文件：转交给运行中的 Dart 侧处理。
  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter { $0.isFileURL }.map { $0.path }
    guard !paths.isEmpty else { return }
    AppChannels.deliverFiles(paths)
  }
}

/// 原生通道：钥匙串主密钥、窗口激活、外部文件。
///
/// 放在 AppDelegate.swift 里是为了不额外改 Xcode 工程文件。
enum AppChannels {
  private static let secretChannelName = "dobuilder/secret"
  private static let instanceChannelName = "dobuilder/instance"
  private static let lifecycleChannelName = "dobuilder/lifecycle"
  private static let filesChannelName = "dobuilder/files"

  private static let keychainService = "com.dobuilder.app"
  private static let keychainAccount = "secret-master-key"

  private static var filesChannel: FlutterMethodChannel?
  private static var pendingPaths: [String] = []

  static var lifecycle: FlutterMethodChannel?

  static func register(messenger: FlutterBinaryMessenger) {
    lifecycle = FlutterMethodChannel(
      name: lifecycleChannelName,
      binaryMessenger: messenger
    )

    let files = FlutterMethodChannel(name: filesChannelName, binaryMessenger: messenger)
    filesChannel = files
    files.setMethodCallHandler { call, result in
      if call.method == "ready" {
        result(nil)
        flushPendingPaths()
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let instance = FlutterMethodChannel(name: instanceChannelName, binaryMessenger: messenger)
    instance.setMethodCallHandler { call, result in
      switch call.method {
      case "activateRunningApp":
        result(activateRunningApp())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let secret = FlutterMethodChannel(name: secretChannelName, binaryMessenger: messenger)
    secret.setMethodCallHandler { call, result in
      switch call.method {
      case "readMasterKey":
        // 钥匙串条目 ACL 不认当前签名时，SecItemCopyMatching 会一直阻塞在调用线程
        // 等待系统授权弹窗。留在主线程会把 Flutter 卡死（窗口空白，Dart 侧的
        // 超时定时器也发不出来），所以查询放后台队列，结果再回主线程交付。
        // 先把 App 拉到前台，避免授权弹窗被别的窗口盖住、用户误以为程序没反应。
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.global(qos: .userInitiated).async {
          let data = readMasterKey()
          DispatchQueue.main.async {
            if let data = data {
              result(FlutterStandardTypedData(bytes: data))
            } else {
              result(nil)
            }
          }
        }
      case "keychainItemExists":
        DispatchQueue.global(qos: .userInitiated).async {
          let exists = keychainItemExists()
          DispatchQueue.main.async { result(exists) }
        }
      case "writeMasterKey":
        guard let data = (call.arguments as? FlutterStandardTypedData)?.data else {
          result(FlutterError(code: "bad-args", message: "缺少主密钥数据", details: nil))
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let saved = writeMasterKey(data)
          DispatchQueue.main.async { result(saved) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func deliverFiles(_ paths: [String]) {
    guard let channel = filesChannel else {
      pendingPaths.append(contentsOf: paths)
      return
    }
    channel.invokeMethod("openFiles", arguments: paths)
  }

  private static func flushPendingPaths() {
    guard !pendingPaths.isEmpty else { return }
    let paths = pendingPaths
    pendingPaths.removeAll()
    filesChannel?.invokeMethod("openFiles", arguments: paths)
  }

  /// 激活另一个同 bundle 的运行实例；没有别的实例时返回 false。
  private static func activateRunningApp() -> Bool {
    guard let bundleId = Bundle.main.bundleIdentifier else { return false }
    let current = ProcessInfo.processInfo.processIdentifier
    let other = NSRunningApplication
      .runningApplications(withBundleIdentifier: bundleId)
      .first { $0.processIdentifier != current }
    guard let target = other else { return false }
    return target.activate(options: [.activateIgnoringOtherApps])
  }

  private static func keychainQuery() -> [String: Any] {
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: keychainAccount,
    ]
  }

  private static func readMasterKey() -> Data? {
    var query = keychainQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
      return nil
    }
    return item as? Data
  }

  /// 只判断条目是否存在，不读取数据。
  ///
  /// 读不到数据和条目不存在是两回事：换签名后系统弹窗未点允许、ACL 变化时，
  /// 读取会失败但条目仍在。Dart 侧据此拒绝生成新密钥覆盖，避免旧密文永久锁死。
  /// 查询本身出错时保守返回 true（按存在处理）。
  private static func keychainItemExists() -> Bool {
    let status = SecItemCopyMatching(keychainQuery() as CFDictionary, nil)
    switch status {
    case errSecSuccess:
      return true
    case errSecItemNotFound:
      return false
    default:
      return true
    }
  }

  private static func writeMasterKey(_ data: Data) -> Bool {
    SecItemDelete(keychainQuery() as CFDictionary)
    var attributes = keychainQuery()
    attributes[kSecValueData as String] = data
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
  }
}
