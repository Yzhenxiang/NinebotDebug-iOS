import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)
        window.backgroundColor = UIColor(rgb: 0x030406)

        let splash = SplashViewController()
        let navigation = UINavigationController(rootViewController: splash)
        navigation.isNavigationBarHidden = true

        splash.onFinish = { [weak self] in
            guard let self, let window = self.window else { return }

            let handshake = VehicleHandshakeViewController()

            UIView.transition(
                with: window,
                duration: 0.32,
                options: .transitionCrossDissolve,
                animations: { [weak navigation] in
                    navigation?.setViewControllers([handshake], animated: false)
                }
            )
        }

        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
    }
}
