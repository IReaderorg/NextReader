import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private var shield: UIView?

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    deliver(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    deliver(URLContexts)
  }

  private func deliver(_ contexts: Set<UIOpenURLContext>) {
    guard contexts.count == 1, let url = contexts.first?.url else { return }
    (UIApplication.shared.delegate as? AppDelegate)?.open(url)
  }

  // iOS offers no public equivalent of Android FLAG_SECURE. Cover the app
  // switcher snapshot without promising screenshot prevention.
  override func sceneDidEnterBackground(_ scene: UIScene) {
    if shield == nil, let window = (scene as? UIWindowScene)?.windows.first(where: { $0.isKeyWindow }) {
      let cover = UIView(frame: window.bounds)
      cover.backgroundColor = .systemBackground
      cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      window.addSubview(cover)
      shield = cover
    }
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    shield?.removeFromSuperview()
    shield = nil
  }
}
