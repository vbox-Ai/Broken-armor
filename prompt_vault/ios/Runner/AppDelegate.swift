import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // v1.9.3: prompt export — hand a zip to the system "Save to Files" document picker.
    // registrar(forPlugin:) returns an optional (any FlutterPluginRegistrar)? -> unwrap first.
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PromptVaultExport") else { return }
    let channel = FlutterMethodChannel(
      name: "prompt_vault/export",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "saveFile" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard
        let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        FileManager.default.fileExists(atPath: path)
      else {
        result(false)
        return
      }
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
      let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
        ?? scene?.windows.first?.rootViewController
      guard let presenter = root else {
        result(false)
        return
      }
      let picker = UIDocumentPickerViewController(
        forExporting: [URL(fileURLWithPath: path)],
        asCopy: true
      )
      presenter.present(picker, animated: true) {
        result(true)
      }
    }
  }
}
