import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    // 钥匙串、单实例激活与外部文件通道。
    AppChannels.register(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}
