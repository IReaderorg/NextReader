import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var links: FlutterMethodChannel?
  private var pending: String?
  private var listening = false
  private var speech: SpeechBridge?
  private var folders: FolderBridge?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    speech = SpeechBridge(messenger: messenger)
    folders = FolderBridge(messenger: messenger)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "OmniraSourceSession") {
      registrar.register(SessionFactory(messenger: messenger), withId: "dev.omnira.app/source_webview")
    }

    listening = false
    links = FlutterMethodChannel(name: "dev.omnira.app/deep_links", binaryMessenger: messenger)
    links?.setMethodCallHandler { [weak self] call, result in
      guard call.method == "initialDeepLink" else { return result(FlutterMethodNotImplemented) }
      self?.listening = true
      let value = self?.pending
      self?.pending = nil
      result(value)
    }
    FlutterMethodChannel(name: "dev.omnira.app/share", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "shareText" else { return result(FlutterMethodNotImplemented) }
        guard let controller = Self.presenter, let text = call.arguments as? String,
              !text.isEmpty, text.utf8.count <= 1_048_576 else { return result(false) }
        let share = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
          let bounds = controller.view.bounds
          popover.sourceView = controller.view
          popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
          popover.permittedArrowDirections = []
        }
        controller.present(share, animated: true) { result(true) }
      }
    FlutterMethodChannel(name: "dev.omnira.app/display", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "keepScreenOn", let enabled = call.arguments as? Bool else {
          return result(FlutterMethodNotImplemented)
        }
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(true)
      }
  }

  static var presenter: UIViewController? {
    guard let scene = UIApplication.shared.connectedScenes.first(where: {
      $0.activationState == .foregroundActive
    }) as? UIWindowScene, let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController,
        root.presentedViewController == nil else { return nil }
    return root
  }

  func open(_ url: URL) {
    guard url.scheme?.lowercased() == "omnira", url.user == nil, url.password == nil,
          url.absoluteString.utf8.count <= 8192 else { return }
    // The Dart owner validates destinations after onboarding and the privacy gate.
    // Discard OAuth credentials instead of caching them in a launch argument.
    let value = url.host?.lowercased() == "oauth" ? "omnira://oauth?error=unsupported" : url.absoluteString
    if listening {
      links?.invokeMethod("onDeepLink", arguments: value)
    } else {
      pending = value
    }
  }
}
