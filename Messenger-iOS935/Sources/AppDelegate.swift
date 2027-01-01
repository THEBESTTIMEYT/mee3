import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        curl_bridge_global_init()

        let notifySettings = UIUserNotificationSettings(types: [.alert, .sound, .badge], categories: nil)
        application.registerUserNotificationSettings(notifySettings)
        application.setMinimumBackgroundFetchInterval(UIApplication.backgroundFetchIntervalMinimum)

        let appWindow = UIWindow(frame: UIScreen.main.bounds)
        appWindow.backgroundColor = Theme.background

        Theme.applyGlobalAppearance()

        MatrixClient.shared.onIncomingMessages = { [weak self] messages, roomNames in
            self?.scheduleNotificationsIfNeeded(for: messages, roomNames: roomNames)
        }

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

    func applicationDidBecomeActive(_ application: UIApplication) {
        application.applicationIconBadgeNumber = 0
        if MatrixClient.shared.currentSession != nil {
            MatrixClient.shared.sync(timeoutMs: 2500) { _ in }
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        E2EEManager.shared.saveState()
        guard MatrixClient.shared.currentSession != nil else {
            return
        }
        endActiveBackgroundTask()
        backgroundTaskId = application.beginBackgroundTask(withName: "MatrixBackgroundSync") { [weak self] in
            self?.endActiveBackgroundTask()
        }
        MatrixClient.shared.sync(timeoutMs: 8000) { [weak self] _ in
            E2EEManager.shared.saveState()
            self?.endActiveBackgroundTask()
        }
    }

    func application(
        _ application: UIApplication,
        performFetchWithCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard MatrixClient.shared.currentSession != nil else {
            completionHandler(.noData)
            return
        }
        MatrixClient.shared.sync(timeoutMs: 6000) { result in
            switch result {
            case .success(let batch):
                E2EEManager.shared.saveState()
                completionHandler(batch.newIncomingMessages.isEmpty ? .noData : .newData)
            case .failure:
                completionHandler(.failed)
            }
        }
    }

    func applicationWillTerminate(_ application: UIApplication) {
        E2EEManager.shared.saveState()
        curl_bridge_global_cleanup()
    }

    private func endActiveBackgroundTask() {
        if backgroundTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskId)
            backgroundTaskId = .invalid
        }
    }

    private func scheduleNotificationsIfNeeded(for messages: [MatrixMessage], roomNames: [String: String]) {
        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState != .active else {
                return
            }
            let lastNotified = SessionStore.shared.loadLastNotifiedTimestampMs()
            var maxTs = lastNotified
            var pending = [MatrixMessage]()

            for msg in messages {
                if msg.isOutgoing {
                    continue
                }
                if msg.timestampMs > 0 && msg.timestampMs <= lastNotified {
                    continue
                }
                pending.append(msg)
                if msg.timestampMs > maxTs {
                    maxTs = msg.timestampMs
                }
            }

            if pending.isEmpty {
                return
            }

            let isRTL = SessionStore.shared.isRTLPreferred()
            let limited = Array(pending.suffix(5))
            for msg in limited {
                let note = UILocalNotification()
                let roomName = roomNames[msg.roomId] ?? msg.senderDisplayName
                note.alertTitle = roomName

                let bodyPreview: String
                switch msg.mediaKind {
                case .image:
                    bodyPreview = isRTL ? "📷 صورة جديدة" : "📷 Sent a photo"
                case .video:
                    bodyPreview = isRTL ? "🎬 فيديو جديد" : "🎬 Sent a video"
                case .audio:
                    bodyPreview = isRTL ? "🎤 رسالة صوتية" : "🎤 Sent a voice message"
                case .file:
                    bodyPreview = isRTL ? "📎 مرفق جديد" : "📎 Sent an attachment"
                case .text:
                    if msg.isDecrypted {
                        bodyPreview = msg.body
                    } else {
                        bodyPreview = isRTL ? "رسالة جديدة مشفرة" : "New encrypted message"
                    }
                }

                if msg.senderDisplayName != roomName && !msg.senderDisplayName.isEmpty {
                    note.alertBody = "\(msg.senderDisplayName): \(bodyPreview)"
                } else {
                    note.alertBody = bodyPreview
                }
                note.soundName = UILocalNotificationDefaultSoundName
                note.userInfo = ["roomId": msg.roomId]
                UIApplication.shared.presentLocalNotificationNow(note)
            }

            UIApplication.shared.applicationIconBadgeNumber += pending.count
            if maxTs > lastNotified {
                SessionStore.shared.saveLastNotifiedTimestampMs(maxTs)
            }
        }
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
