import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // The editor needs room for a preview and a timeline.
    self.title = "ClipForge"
    self.minSize = NSSize(width: 960, height: 600)
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Choosing a folder to save into, with the "New Folder" button (the
    // file_picker plugin's folder window has none). lib/ui/publish_service.dart
    FlutterMethodChannel(
      name: "clipforge/folder", binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "chooseFolder" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      panel.canCreateDirectories = true
      panel.message = (call.arguments as? [String: Any])?["title"] as? String ?? ""
      panel.prompt = "Choose"
      panel.beginSheetModal(for: self) { response in
        result(response == .OK ? panel.url?.path : nil)
      }
    }

    super.awakeFromNib()
  }
}
