import UIKit

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, UISplitViewControllerDelegate {
    var window: UIWindow?
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var isInBackground = false
    private var jbKeepAliveTimer: Timer?
    private var isBackgroundSyncInFlight = false
    private var sipMonitorTimer: Timer?
    private var didAlertIncomingSipCall = false
    private weak var activeCallVC: LiveVoiceCallVC?
    private var cloudMonitorTicks = 0
    private var isCheckingCloudStatus = false
    private var didAlertIncomingCloudCall = false
    private weak var activeCloudCallVC: CloudBrowserVC?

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

        let rootController: UIViewController
        if let savedSession = SessionStore.shared.loadSession() {
            MatrixClient.shared.configure(with: savedSession)
            E2EEManager.shared.bootstrap(for: savedSession)
            rootController = makeSignedInRootController()
        } else {
            let loginNav = UINavigationController(rootViewController: LoginVC())
            Theme.applyNavBarStyle(loginNav.navigationBar)
            rootController = loginNav
        }

        appWindow.rootViewController = rootController
        appWindow.makeKeyAndVisible()
        self.window = appWindow
        startSipEngineIfConfigured()
        startSipMonitorTimer()
        return true
    }

    func makeSignedInRootController() -> UIViewController {
        let masterNav = UINavigationController(rootViewController: RoomListVC())
        Theme.applyNavBarStyle(masterNav.navigationBar)

        if UIDevice.current.userInterfaceIdiom == .pad {
            let firstRoom = MatrixClient.shared.cachedRooms().first ?? MatrixRoom(
                roomId: "",
                displayName: SessionStore.shared.isRTLPreferred() ? "المحادثات" : "Chats",
                hasExplicitName: false,
                lastMessagePreview: "",
                lastTimestampMs: 0,
                unreadCount: 0,
                isEncrypted: false,
                isSpace: false,
                encryptionAlgorithm: nil,
                bridgeLabel: nil,
                avatarMxcUrl: nil,
                messages: [],
                memberNames: [:],
                memberAvatars: [:],
                heroIds: []
            )
            let detailNav = UINavigationController(rootViewController: RoomTimelineVC(room: firstRoom))
            Theme.applyNavBarStyle(detailNav.navigationBar)

            let splitVC = UISplitViewController()
            splitVC.delegate = self
            splitVC.viewControllers = [masterNav, detailNav]
            splitVC.preferredDisplayMode = .allVisible
            splitVC.minimumPrimaryColumnWidth = 300.0
            splitVC.maximumPrimaryColumnWidth = 340.0
            return splitVC
        }

        return masterNav
    }

    func splitViewController(
        _ splitViewController: UISplitViewController,
        collapseSecondary secondaryViewController: UIViewController,
        onto primaryViewController: UIViewController
    ) -> Bool {
        if let nav = secondaryViewController as? UINavigationController,
           nav.topViewController is RoomTimelineVC {
            return false
        }
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        isInBackground = false
        application.clearKeepAliveTimeout()
        stopJailbreakKeepAliveTimer()
        endActiveBackgroundTask()
        application.applicationIconBadgeNumber = 0
        if MatrixClient.shared.currentSession != nil {
            MatrixClient.shared.sync(timeoutMs: 2500) { _ in }
        }
        startSipMonitorTimer()
        if SessionStore.shared.loadSipAccount() != nil {
            checkAndPresentIncomingSipCallIfNeeded()
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        isInBackground = true
        E2EEManager.shared.saveState()
        MatrixClient.shared.trimMemoryCaches(aggressive: SessionStore.shared.isLowRamModeEnabled())

        guard MatrixClient.shared.currentSession != nil,
              SessionStore.shared.isNotificationsEnabled() else {
            return
        }

        // iOS 9 VoIP keep-alive wakes app every 10 minutes automatically when UIBackgroundModes includes "voip"
        _ = application.setKeepAliveTimeout(600.0) { [weak self] in
            self?.performLightweightBackgroundSyncOnce()
        }

        endActiveBackgroundTask()
        backgroundTaskId = application.beginBackgroundTask(withName: "MatrixBackgroundSync") { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.endActiveBackgroundTask()
            if strongSelf.isInBackground && SessionStore.shared.isJailbreakAlwaysOnSyncEnabled() {
                strongSelf.startJailbreakKeepAliveTimer()
            }
        }
        runBackgroundSyncCycle()

        if SessionStore.shared.isJailbreakAlwaysOnSyncEnabled() {
            startJailbreakKeepAliveTimer()
        }
    }

    private func startJailbreakKeepAliveTimer() {
        DispatchQueue.main.async {
            self.jbKeepAliveTimer?.invalidate()
            self.jbKeepAliveTimer = Timer.scheduledTimer(
                timeInterval: 8.0,
                target: self,
                selector: #selector(self.handleJailbreakTimerTick),
                userInfo: nil,
                repeats: true
            )
        }
    }

    private func stopJailbreakKeepAliveTimer() {
        jbKeepAliveTimer?.invalidate()
        jbKeepAliveTimer = nil
    }

    @objc private func handleJailbreakTimerTick() {
        guard isInBackground,
              SessionStore.shared.isNotificationsEnabled(),
              SessionStore.shared.isJailbreakAlwaysOnSyncEnabled(),
              MatrixClient.shared.currentSession != nil else {
            stopJailbreakKeepAliveTimer()
            return
        }
        performLightweightBackgroundSyncOnce()
    }

    private func performLightweightBackgroundSyncOnce() {
        if isBackgroundSyncInFlight || MatrixClient.shared.currentSession == nil {
            return
        }
        isBackgroundSyncInFlight = true
        MatrixClient.shared.sync(timeoutMs: 20000, lightweight: true) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isBackgroundSyncInFlight = false
            if SessionStore.shared.isLowRamModeEnabled() {
                MatrixClient.shared.trimMemoryCaches(aggressive: true)
            }
            if strongSelf.isInBackground &&
                SessionStore.shared.isNotificationsEnabled() &&
                SessionStore.shared.isJailbreakAlwaysOnSyncEnabled() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    if strongSelf.isInBackground {
                        strongSelf.performLightweightBackgroundSyncOnce()
                    }
                }
            }
        }
    }

    private func runBackgroundSyncCycle() {
        guard isInBackground,
              backgroundTaskId != .invalid,
              UIApplication.shared.backgroundTimeRemaining > 35.0,
              MatrixClient.shared.currentSession != nil else {
            E2EEManager.shared.saveState()
            endActiveBackgroundTask()
            if isInBackground && SessionStore.shared.isJailbreakAlwaysOnSyncEnabled() {
                startJailbreakKeepAliveTimer()
            }
            return
        }
        if isBackgroundSyncInFlight {
            return
        }
        isBackgroundSyncInFlight = true
        MatrixClient.shared.sync(timeoutMs: 20000, lightweight: true) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isBackgroundSyncInFlight = false
            if SessionStore.shared.isLowRamModeEnabled() {
                MatrixClient.shared.trimMemoryCaches(aggressive: true)
            }
            if strongSelf.isInBackground && UIApplication.shared.backgroundTimeRemaining > 35.0 {
                strongSelf.runBackgroundSyncCycle()
            } else {
                E2EEManager.shared.saveState()
                strongSelf.endActiveBackgroundTask()
                if strongSelf.isInBackground && SessionStore.shared.isJailbreakAlwaysOnSyncEnabled() {
                    strongSelf.startJailbreakKeepAliveTimer()
                }
            }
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
        MatrixClient.shared.sync(timeoutMs: 7000, lightweight: true) { result in
            E2EEManager.shared.saveState()
            MatrixClient.shared.trimMemoryCaches(aggressive: SessionStore.shared.isLowRamModeEnabled())
            switch result {
            case .success(let batch):
                completionHandler(batch.newIncomingMessages.isEmpty ? .noData : .newData)
            case .failure:
                completionHandler(.failed)
            }
        }
    }

    func application(_ application: UIApplication, didReceive notification: UILocalNotification) {
        guard application.applicationState != .active,
              let info = notification.userInfo else {
            return
        }
        if info["sipIncoming"] as? String == "1" {
            presentIncomingSipCallUI()
            return
        }
        if info["cloudIncoming"] as? String == "1" {
            let caller = (info["callerName"] as? String) ?? "Messenger Call"
            presentIncomingCloudCallUI(callerName: caller)
            return
        }
        guard let targetRoomId = info["roomId"] as? String,
              !targetRoomId.isEmpty,
              let targetRoom = MatrixClient.shared.room(for: targetRoomId) else {
            return
        }
        if let split = window?.rootViewController as? UISplitViewController {
            let detailNav = UINavigationController(rootViewController: RoomTimelineVC(room: targetRoom))
            Theme.applyNavBarStyle(detailNav.navigationBar)
            split.showDetailViewController(detailNav, sender: self)
        } else if let nav = window?.rootViewController as? UINavigationController {
            nav.pushViewController(RoomTimelineVC(room: targetRoom), animated: true)
        }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        MatrixClient.shared.trimMemoryCaches(aggressive: true)
    }

    func applicationWillTerminate(_ application: UIApplication) {
        isInBackground = false
        stopJailbreakKeepAliveTimer()
        sipMonitorTimer?.invalidate()
        sipMonitorTimer = nil
        sip_engine_stop()
        E2EEManager.shared.saveState()
        curl_bridge_global_cleanup()
    }

    func startSipEngineIfConfigured() {
        if let acc = SessionStore.shared.loadSipAccount() {
            sip_engine_configure(acc.username, acc.password, acc.domain, acc.proxy, 5060)
        } else {
            sip_engine_stop()
        }
    }

    func refreshCallMonitorTimer() {
        startSipMonitorTimer()
    }

    private func startSipMonitorTimer() {
        sipMonitorTimer?.invalidate()
        sipMonitorTimer = nil
        let hasSip = (SessionStore.shared.loadSipAccount() != nil)
        let hasCloud = !(SessionStore.shared.loadCloudBrowserURL() ?? "").isEmpty
        guard hasSip || hasCloud else {
            return
        }
        cloudMonitorTicks = 0
        sipMonitorTimer = Timer.scheduledTimer(
            timeInterval: 2.0,
            target: self,
            selector: #selector(handleSipMonitorTick),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func handleSipMonitorTick() {
        if SessionStore.shared.loadSipAccount() != nil {
            checkAndPresentIncomingSipCallIfNeeded()
        }
        cloudMonitorTicks += 1
        if cloudMonitorTicks >= 3 {
            cloudMonitorTicks = 0
            checkIncomingCloudBrowserCallIfNeeded()
        }
    }

    private func checkIncomingCloudBrowserCallIfNeeded() {
        guard let cbUrl = SessionStore.shared.loadCloudBrowserURL(),
              !cbUrl.isEmpty,
              activeCloudCallVC == nil,
              !isCheckingCloudStatus else {
            return
        }
        if var top = window?.rootViewController {
            while let presented = top.presentedViewController {
                top = presented
            }
            if top is CloudBrowserVC {
                return
            }
        }
        isCheckingCloudStatus = true
        let cbTok = SessionStore.shared.loadCloudBrowserToken()
        MatrixClient.shared.fetchCloudBrowserStatus(baseURL: cbUrl, token: cbTok) { [weak self] ok, status, callerName, _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isCheckingCloudStatus = false
            if ok && status == "incoming_call" {
                if !strongSelf.didAlertIncomingCloudCall {
                    strongSelf.didAlertIncomingCloudCall = true
                    let label = callerName.isEmpty ? "Messenger Call" : callerName
                    if UIApplication.shared.applicationState != .active {
                        let isRTL = SessionStore.shared.isRTLPreferred()
                        let note = UILocalNotification()
                        note.alertTitle = isRTL ? "مكالمة ماسنجر واردة" : "Incoming Messenger Call"
                        note.alertBody = label
                        note.soundName = UILocalNotificationDefaultSoundName
                        note.userInfo = ["cloudIncoming": "1", "callerName": label]
                        UIApplication.shared.presentLocalNotificationNow(note)
                    } else {
                        strongSelf.presentIncomingCloudCallUI(callerName: label)
                    }
                }
            } else {
                strongSelf.didAlertIncomingCloudCall = false
            }
        }
    }

    private func presentIncomingCloudCallUI(callerName: String) {
        if activeCloudCallVC != nil {
            return
        }
        guard var top = window?.rootViewController else {
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        if top is CloudBrowserVC {
            return
        }
        let vc = CloudBrowserVC(roomName: callerName, initialUid: nil, callMode: "audio", isIncomingCall: true)
        vc.modalPresentationStyle = .fullScreen
        activeCloudCallVC = vc
        top.present(vc, animated: true, completion: nil)
    }

    private func checkAndPresentIncomingSipCallIfNeeded() {
        var st = SipCallStatus()
        sip_engine_get_status(&st)
        if st.call_state == 3 {
            if !didAlertIncomingSipCall {
                didAlertIncomingSipCall = true
                let rawRemote = withUnsafePointer(to: &st.remote_uri) { ptr -> String in
                    return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                        return String(cString: $0)
                    }
                }
                let cleaned = rawRemote.replacingOccurrences(of: "sip:", with: "")
                let callerLabel = cleaned.isEmpty ? "Unknown" : cleaned
                if UIApplication.shared.applicationState != .active {
                    let isRTL = SessionStore.shared.isRTLPreferred()
                    let note = UILocalNotification()
                    note.alertTitle = isRTL ? "مكالمة صوتية واردة" : "Incoming Voice Call"
                    note.alertBody = callerLabel
                    note.soundName = UILocalNotificationDefaultSoundName
                    note.userInfo = ["sipIncoming": "1"]
                    UIApplication.shared.presentLocalNotificationNow(note)
                } else {
                    presentIncomingSipCallUI(callerLabel: callerLabel)
                }
            }
        } else {
            didAlertIncomingSipCall = false
        }
    }

    private func presentIncomingSipCallUI(callerLabel: String? = nil) {
        if activeCallVC != nil {
            return
        }
        var label = callerLabel ?? ""
        if label.isEmpty {
            var st = SipCallStatus()
            sip_engine_get_status(&st)
            if st.call_state != 3 && st.call_state != 4 {
                return
            }
            let rawRemote = withUnsafePointer(to: &st.remote_uri) { ptr -> String in
                return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                    return String(cString: $0)
                }
            }
            label = rawRemote.replacingOccurrences(of: "sip:", with: "")
        }
        guard var top = window?.rootViewController else {
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        let vc = LiveVoiceCallVC(displayName: label.isEmpty ? "Voice Call" : label, targetUri: label, isIncoming: true)
        vc.modalPresentationStyle = .fullScreen
        activeCallVC = vc
        top.present(vc, animated: true, completion: nil)
    }

    private func endActiveBackgroundTask() {
        if backgroundTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskId)
            backgroundTaskId = .invalid
        }
    }

    private func scheduleNotificationsIfNeeded(for messages: [MatrixMessage], roomNames: [String: String]) {
        guard SessionStore.shared.isNotificationsEnabled() else {
            return
        }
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

                let hasCleanSender = !msg.senderDisplayName.isEmpty && !msg.senderDisplayName.hasPrefix("@")
                if hasCleanSender && msg.senderDisplayName != roomName {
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
        let targetController: UIViewController
        if viewController is RoomListVC {
            targetController = makeSignedInRootController()
        } else {
            let navController = UINavigationController(rootViewController: viewController)
            Theme.applyNavBarStyle(navController.navigationBar)
            targetController = navController
        }
        UIView.transition(
            with: currentWindow,
            duration: 0.22,
            options: .transitionCrossDissolve,
            animations: {
                currentWindow.rootViewController = targetController
            },
            completion: nil
        )
    }
}
