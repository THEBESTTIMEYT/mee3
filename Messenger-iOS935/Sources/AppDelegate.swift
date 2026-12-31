import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        curl_bridge_global_init()

        let appWindow = UIWindow(frame: UIScreen.main.bounds)
        appWindow.backgroundColor = Theme.background

        Theme.applyGlobalAppearance()

        let rootVC: UIViewController
        if let savedSession = SessionStore.shared.loadSession() {
            MatrixClient.shared.configure(with: savedSession)
            E2EEManager.shared.bootstrap(for: savedSession)
            rootVC = RoomListVC()
        } else {
            rootVC = LoginVC()
        }

        let navController = UINavigationController(rootViewController: rootVC)
        navController.navigationBar.isTranslucent = false
        navController.navigationBar.barTintColor = Theme.surface
        navController.navigationBar.tintColor = Theme.messengerBlue
        navController.navigationBar.titleTextAttributes = [
            NSAttributedString.Key.foregroundColor: Theme.textPrimary,
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 17.0)
        ]

        appWindow.rootViewController = navController
        appWindow.makeKeyAndVisible()
        self.window = appWindow
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        E2EEManager.shared.saveState()
        curl_bridge_global_cleanup()
    }

    func switchRoot(to viewController: UIViewController) {
        guard let currentWindow = self.window else {
            return
        }
        let navController = UINavigationController(rootViewController: viewController)
        navController.navigationBar.isTranslucent = false
        navController.navigationBar.barTintColor = Theme.surface
        navController.navigationBar.tintColor = Theme.messengerBlue
        navController.navigationBar.titleTextAttributes = [
            NSAttributedString.Key.foregroundColor: Theme.textPrimary,
            NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 17.0)
        ]
        UIView.transition(
            with: currentWindow,
            duration: 0.22,
            options: .transitionCrossDissolve,
            animations: {
                currentWindow.rootViewController = navController
            },
            completion: nil
        )
    }
}
