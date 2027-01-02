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

  /// 当前前台场景的 key window 的 rootViewController（present 用）。
  private func topPresenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
      ?? scene?.windows.first?.rootViewController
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
    channel.setMethodCallHandler { [weak self] call, result in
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
      guard let presenter = self?.topPresenter() else {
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

    // v1.9.4: share a downloaded package — UIActivityViewController
    // (AirDrop / Save to Files / send to another app).
    guard let shareRegistrar = engineBridge.pluginRegistry.registrar(forPlugin: "PromptVaultShare") else { return }
    let shareChannel = FlutterMethodChannel(
      name: "prompt_vault/share",
      binaryMessenger: shareRegistrar.messenger()
    )
    shareChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "shareFile" else {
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
      guard let presenter = self?.topPresenter() else {
        result(false)
        return
      }
      let activity = UIActivityViewController(
        activityItems: [URL(fileURLWithPath: path)],
        applicationActivities: nil
      )
      if let pop = activity.popoverPresentationController {
        pop.sourceView = presenter.view
        pop.sourceRect = CGRect(
          x: presenter.view.bounds.midX,
          y: presenter.view.bounds.midY,
          width: 0,
          height: 0
        )
        pop.permittedArrowDirections = []
      }
      presenter.present(activity, animated: true) {
        result(true)
      }
    }
  }
}
