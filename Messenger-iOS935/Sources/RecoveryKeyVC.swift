import UIKit
import MobileCoreServices

final class RecoveryKeyVC: UIViewController {
    var onKeysImported: (() -> Void)?

    private let descriptionLabel = UILabel()
    private let keyTextView = UITextView()
    private let importButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .white)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        Theme.applyNavBarStyle(navigationController?.navigationBar)

        let isRTL = SessionStore.shared.isRTLPreferred()
        title = isRTL ? "استيراد مفتاح الاسترداد" : "4S Recovery Key"

        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: isRTL ? "إغلاق" : "Close",
                style: .plain,
                target: self,
                action: #selector(handleClose)
            )
        }

        setupUI(isRTL: isRTL)

        if let savedKey = SessionStore.shared.loadRecoveryKey(), !savedKey.isEmpty {
            keyTextView.text = savedKey
        }
        let cachedCount = E2EEManager.shared.cachedKeyCount()
        let trustSummary = E2EEManager.shared.deviceTrustSummary()
        if cachedCount > 0 {
            statusLabel.textColor = Theme.success
            statusLabel.text = isRTL
                ? "تم حفظ مفتاح الاسترداد · \(cachedCount) مفتاح محادثة محفوظ محلياً.\n\(trustSummary)"
                : "Recovery Key saved · \(cachedCount) Megolm room keys cached locally.\n\(trustSummary)"
        } else if let savedKey = SessionStore.shared.loadRecoveryKey(), !savedKey.isEmpty {
            statusLabel.textColor = Theme.textSecondary
            statusLabel.text = isRTL
                ? "تم استرجاع المفتاح المحفوظ. اضغط استيراد لتحديث مفاتيح التشفير.\n\(trustSummary)"
                : "Saved key restored. Tap Import & Decrypt Keys to fetch room keys.\n\(trustSummary)"
        }
    }

    private func setupUI(isRTL: Bool) {
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        descriptionLabel.font = UIFont.systemFont(ofSize: 14.5)
        descriptionLabel.textColor = Theme.textSecondary
        descriptionLabel.numberOfLines = 0
        descriptionLabel.textAlignment = isRTL ? .right : .left
        descriptionLabel.text = isRTL
            ? "الصق مفتاح استرداد Beeper المكون من 48 حرفاً (يبدأ بـ EsTD). سيتم فك تشفير نسخه m.megolm_backup.v1 محلياً باستخدام OpenSSL HKDF-SHA256."
            : "Paste your 48-character Beeper Base58 Recovery Key (starts with EsTD). Keys are derived locally using OpenSSL HKDF-SHA256 to decrypt m.megolm_backup.v1 history."
        view.addSubview(descriptionLabel)

        keyTextView.translatesAutoresizingMaskIntoConstraints = false
        keyTextView.font = UIFont(name: "Menlo", size: 14.0) ?? UIFont.systemFont(ofSize: 14.0)
        keyTextView.textColor = Theme.textPrimary
        keyTextView.backgroundColor = Theme.background
        keyTextView.layer.cornerRadius = 10.0
        keyTextView.layer.borderColor = Theme.border.cgColor
        keyTextView.layer.borderWidth = 1.0
        keyTextView.autocapitalizationType = .none
        keyTextView.autocorrectionType = .no
        keyTextView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.addSubview(keyTextView)

        importButton.translatesAutoresizingMaskIntoConstraints = false
        importButton.backgroundColor = Theme.messengerBlue
        importButton.setTitleColor(UIColor.white, for: .normal)
        importButton.setTitle(isRTL ? "استيراد وفك تشفير المفاتيح" : "Import & Decrypt Keys", for: .normal)
        importButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16.0)
        importButton.layer.cornerRadius = 10.0
        importButton.addTarget(self, action: #selector(handleImportTapped), for: .touchUpInside)
        view.addSubview(importButton)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        importButton.addSubview(spinner)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = UIFont.systemFont(ofSize: 13.5)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        view.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            descriptionLabel.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor, constant: 20.0),
            descriptionLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20.0),
            descriptionLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20.0),

            keyTextView.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 16.0),
            keyTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20.0),
            keyTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20.0),
            keyTextView.heightAnchor.constraint(equalToConstant: 96.0),

            importButton.topAnchor.constraint(equalTo: keyTextView.bottomAnchor, constant: 18.0),
            importButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20.0),
            importButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20.0),
            importButton.heightAnchor.constraint(equalToConstant: 48.0),

            spinner.centerXAnchor.constraint(equalTo: importButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: importButton.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: importButton.bottomAnchor, constant: 16.0),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20.0),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20.0)
        ])
    }

    @objc private func handleClose() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func handleImportTapped() {
        view.endEditing(true)
        let keyText = keyTextView.text ?? ""
        importButton.isEnabled = false
        importButton.setTitle("", for: .normal)
        spinner.startAnimating()
        statusLabel.textColor = Theme.textSecondary
        statusLabel.text = "Deriving 4S key with OpenSSL HKDF-SHA256..."

        E2EEManager.shared.importRecoveryKey(keyText) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            strongSelf.importButton.isEnabled = true
            strongSelf.spinner.stopAnimating()
            let isRTL = SessionStore.shared.isRTLPreferred()
            strongSelf.importButton.setTitle(
                isRTL ? "استيراد وفك تشفير المفاتيح" : "Import & Decrypt Keys",
                for: .normal
            )
            let updatedTrust = E2EEManager.shared.deviceTrustSummary()
            switch result {
            case .failure(let err):
                strongSelf.statusLabel.textColor = Theme.danger
                strongSelf.statusLabel.text = "\(err.readableMessage)\n\(updatedTrust)"
            case .success(let count):
                let totalCached = E2EEManager.shared.cachedKeyCount()
                strongSelf.statusLabel.textColor = count > 0 ? Theme.success : Theme.warning
                if count > 0 {
                    strongSelf.statusLabel.text = isRTL
                        ? "تم استيراد \(count) مفتاح بنجاح (الإجمالي: \(totalCached)).\n\(updatedTrust)"
                        : "Imported \(count) Megolm room keys successfully (\(totalCached) cached).\n\(updatedTrust)"
                    strongSelf.onKeysImported?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        if strongSelf.navigationController?.viewControllers.first === strongSelf {
                            strongSelf.dismiss(animated: true, completion: nil)
                        } else {
                            strongSelf.navigationController?.popViewController(animated: true)
                        }
                    }
                } else {
                    strongSelf.statusLabel.text = isRTL
                        ? "تم التحقق من المفتاح لكن النسخة الاحتياطية لا تحتوي مفاتيح (0). الإجمالي: \(totalCached).\n\(updatedTrust)"
                        : "Key verified, but server returned 0 backup keys. Cached keys: \(totalCached).\n\(updatedTrust)"
                }
            }
        }
    }
}

final class SettingsVC: UITableViewController, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var onAppearanceChanged: (() -> Void)?
    var onKeysImported: (() -> Void)?
    private var autoDeployCancelled = false
    private weak var autoDeployWaitAlert: UIAlertController?

    init() {
        super.init(style: .grouped)
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(style: .grouped)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyTheme()
        let isRTL = SessionStore.shared.isRTLPreferred()
        title = isRTL ? "الإعدادات" : "Settings"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: isRTL ? "إغلاق" : "Done",
            style: .done,
            target: self,
            action: #selector(handleClose)
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyTheme()
        tableView.reloadData()
    }

    private func applyTheme() {
        Theme.applyNavBarStyle(navigationController?.navigationBar)
        tableView.backgroundColor = Theme.background
        tableView.separatorColor = Theme.border
        view.backgroundColor = Theme.background
    }

    @objc private func handleClose() {
        dismiss(animated: true, completion: nil)
    }

    // MARK: - Table Data Source
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 4
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let isRTL = SessionStore.shared.isRTLPreferred()
        switch section {
        case 0: return isRTL ? "الحساب والتشفير" : "Account & Encryption"
        case 1: return isRTL ? "مظهر الماسنجر" : "Messenger Appearance"
        case 2: return isRTL ? "الإشعارات وتحسين الرام" : "Notifications & Performance"
        case 3: return isRTL ? "الجلسة" : "Session"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 3
        case 1: return 6
        case 2: return 10
        case 3: return 1
        default: return 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.backgroundColor = Theme.surface
        cell.textLabel?.textColor = Theme.textPrimary
        cell.detailTextLabel?.textColor = Theme.textSecondary
        cell.textLabel?.font = UIFont.systemFont(ofSize: 15.0)
        cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 13.5)

        let isRTL = SessionStore.shared.isRTLPreferred()

        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            cell.textLabel?.text = isRTL ? "معرّف الحساب" : "Account"
            cell.detailTextLabel?.text = MatrixClient.shared.currentSession?.userId ?? "-"
            cell.selectionStyle = .none
        case (0, 1):
            cell.textLabel?.text = isRTL ? "حالة التشفير" : "E2EE Status"
            cell.detailTextLabel?.text = E2EEManager.shared.deviceTrustSummary()
            cell.selectionStyle = .none
        case (0, 2):
            cell.textLabel?.text = isRTL ? "مفتاح الاسترداد 4S" : "4S Recovery Key"
            let count = E2EEManager.shared.cachedKeyCount()
            cell.detailTextLabel?.text = isRTL ? "\(count) مفتاح" : "\(count) keys"
            cell.accessoryType = .disclosureIndicator

        case (1, 0):
            cell.textLabel?.text = isRTL ? "الوضع الداكن (Dark Mode)" : "Dark Mode"
            let sw = UISwitch()
            sw.isOn = SessionStore.shared.isDarkModeEnabled()
            sw.onTintColor = Theme.messengerBlue
            sw.addTarget(self, action: #selector(handleDarkModeSwitch(_:)), for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none
        case (1, 1):
            cell.textLabel?.text = isRTL ? "لون المحادثة" : "Chat Theme Color"
            let colorNamesRTL = ["أزرق كلاسيكي", "بنفسجي ماسنجر", "وردي", "أخضر", "برتقالي"]
            let colorNamesLTR = ["Classic Blue", "Messenger Purple", "Berry Pink", "Emerald", "Orange"]
            let idx = max(0, min(4, SessionStore.shared.chatAccentIndex()))
            cell.detailTextLabel?.text = isRTL ? colorNamesRTL[idx] : colorNamesLTR[idx]
            cell.detailTextLabel?.textColor = Theme.messengerBlue
            cell.accessoryType = .disclosureIndicator
        case (1, 2):
            cell.textLabel?.text = isRTL ? "اختيار خلفية للمحادثات" : "Choose Chat Wallpaper"
            let hasWp = SessionStore.shared.loadWallpaperData() != nil
            cell.detailTextLabel?.text = hasWp ? (isRTL ? "مفعّلة" : "Custom") : (isRTL ? "افتراضي" : "Default")
            cell.accessoryType = .disclosureIndicator
        case (1, 3):
            cell.textLabel?.text = isRTL ? "إزالة الخلفية" : "Reset Wallpaper"
            cell.textLabel?.textColor = Theme.danger
        case (1, 4):
            cell.textLabel?.text = isRTL ? "لغة التطبيق" : "Language"
            cell.detailTextLabel?.text = isRTL ? "العربية (RTL)" : "English (LTR)"
            cell.accessoryType = .disclosureIndicator
        case (1, 5):
            cell.textLabel?.text = isRTL ? "تفاصيل التشفير بالرسائل" : "Show E2EE Message Tag"
            let sw = UISwitch()
            sw.isOn = SessionStore.shared.showDetailedE2EEFooter()
            sw.onTintColor = Theme.messengerBlue
            sw.addTarget(self, action: #selector(handleE2EEFooterSwitch(_:)), for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none

        case (2, 0):
            cell.textLabel?.text = isRTL ? "حالة إذن الإشعارات" : "Notification Permission"
            let settings = UIApplication.shared.currentUserNotificationSettings
            let allowed = (settings?.types.isEmpty == false)
            cell.detailTextLabel?.text = allowed ? (isRTL ? "مفعّلة" : "Allowed") : (isRTL ? "معطلة بالإعدادات" : "Disabled")
            cell.detailTextLabel?.textColor = allowed ? Theme.success : Theme.danger
            cell.selectionStyle = .none
        case (2, 1):
            cell.textLabel?.text = isRTL ? "إشعارات الخلفية" : "Background Notifications"
            let sw = UISwitch()
            sw.isOn = SessionStore.shared.isNotificationsEnabled()
            sw.onTintColor = Theme.messengerBlue
            sw.addTarget(self, action: #selector(handleNotificationsSwitch(_:)), for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none
        case (2, 2):
            cell.textLabel?.text = isRTL ? "مزامنة الجيلبريك المستمرة 24/7" : "Jailbreak Always-On Sync (24/7)"
            let sw = UISwitch()
            sw.isOn = SessionStore.shared.isJailbreakAlwaysOnSyncEnabled()
            sw.onTintColor = Theme.messengerBlue
            sw.addTarget(self, action: #selector(handleJailbreakSyncSwitch(_:)), for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none
        case (2, 3):
            cell.textLabel?.text = isRTL ? "اختبار إشعار (بعد 4 ثوانٍ)" : "Send Test Notification (4s)"
            cell.textLabel?.textColor = Theme.messengerBlue
        case (2, 4):
            cell.textLabel?.text = isRTL ? "متصفح سحابي لمكالمات ماسنجر" : "Cloud Browser (Messenger Calls)"
            if let cbUrl = SessionStore.shared.loadCloudBrowserURL() {
                cell.detailTextLabel?.text = cbUrl.replacingOccurrences(of: "https://", with: "")
                cell.detailTextLabel?.textColor = Theme.success
            } else {
                cell.detailTextLabel?.text = isRTL ? "غير مضبوط (مجاني)" : "Not Set (Free)"
                cell.detailTextLabel?.textColor = Theme.textSecondary
            }
            cell.accessoryType = .disclosureIndicator
        case (2, 5):
            cell.textLabel?.text = isRTL ? "مكالمات صوتية مباشرة (بدون رقم)" : "Direct Voice Calls (SIP / No Phone#)"
            if let acc = SessionStore.shared.loadSipAccount() {
                var st = SipCallStatus()
                sip_engine_get_status(&st)
                if st.reg_state == 2 {
                    cell.detailTextLabel?.text = isRTL ? "متصل ✅ \(acc.username)" : "Online ✅ \(acc.username)"
                    cell.detailTextLabel?.textColor = Theme.success
                } else if st.reg_state == 3 {
                    cell.detailTextLabel?.text = isRTL ? "خطأ اتصال" : "Error"
                    cell.detailTextLabel?.textColor = Theme.danger
                } else {
                    cell.detailTextLabel?.text = isRTL ? "جارٍ الاتصال..." : "Connecting..."
                    cell.detailTextLabel?.textColor = Theme.warning
                }
            } else {
                cell.detailTextLabel?.text = isRTL ? "غير مفعّل" : "Not Set"
                cell.detailTextLabel?.textColor = Theme.textSecondary
            }
            cell.accessoryType = .disclosureIndicator
        case (2, 6):
            cell.textLabel?.text = isRTL ? "جسر المكالمات مع الكمبيوتر" : "PC Call Bridge (IP)"
            let savedHost = SessionStore.shared.loadPCCallBridgeHost()
            cell.detailTextLabel?.text = savedHost ?? (isRTL ? "غير مضبوط" : "Not Set")
            cell.detailTextLabel?.textColor = savedHost != nil ? Theme.success : Theme.textSecondary
            cell.accessoryType = .disclosureIndicator
        case (2, 7):
            cell.textLabel?.text = isRTL ? "دليل إشعارات الجيلبريك والمكالمات" : "Jailbreak 24/7 & Calls Guide"
            cell.textLabel?.textColor = Theme.messengerBlue
            cell.accessoryType = .disclosureIndicator
        case (2, 8):
            cell.textLabel?.text = isRTL ? "توفير الرام في الخلفية" : "Low-RAM Background Mode"
            let sw = UISwitch()
            sw.isOn = SessionStore.shared.isLowRamModeEnabled()
            sw.onTintColor = Theme.messengerBlue
            sw.addTarget(self, action: #selector(handleLowRamSwitch(_:)), for: .valueChanged)
            cell.accessoryView = sw
            cell.selectionStyle = .none
        case (2, 9):
            cell.textLabel?.text = isRTL ? "تنظيف الذاكرة المؤقتة الآن" : "Clear Cache & Free RAM"
            cell.textLabel?.textColor = Theme.messengerBlue

        case (3, 0):
            cell.textLabel?.text = isRTL ? "تسجيل الخروج" : "Log Out"
            cell.textLabel?.textColor = Theme.danger
            cell.textLabel?.textAlignment = .center
        default:
            break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let isRTL = SessionStore.shared.isRTLPreferred()

        switch (indexPath.section, indexPath.row) {
        case (0, 2):
            let recoveryVC = RecoveryKeyVC()
            recoveryVC.onKeysImported = { [weak self] in
                self?.onKeysImported?()
            }
            navigationController?.pushViewController(recoveryVC, animated: true)

        case (1, 1):
            let sheet = UIAlertController(title: isRTL ? "لون المحادثة" : "Chat Theme Color", message: nil, preferredStyle: .actionSheet)
            let names = isRTL
                ? ["أزرق كلاسيكي", "بنفسجي ماسنجر", "وردي", "أخضر", "برتقالي"]
                : ["Classic Blue", "Messenger Purple", "Berry Pink", "Emerald", "Orange"]
            for (idx, label) in names.enumerated() {
                sheet.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                    SessionStore.shared.setChatAccentIndex(idx)
                    Theme.applyGlobalAppearance()
                    self?.applyTheme()
                    self?.tableView.reloadData()
                    self?.onAppearanceChanged?()
                })
            }
            sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
            if let popover = sheet.popoverPresentationController,
               let cell = tableView.cellForRow(at: indexPath) {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            }
            present(sheet, animated: true, completion: nil)

        case (1, 2):
            guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) else {
                return
            }
            let picker = UIImagePickerController()
            picker.sourceType = .photoLibrary
            picker.mediaTypes = [kUTTypeImage as String]
            picker.delegate = self
            picker.modalPresentationStyle = .popover
            if let popover = picker.popoverPresentationController,
               let cell = tableView.cellForRow(at: indexPath) {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            }
            present(picker, animated: true, completion: nil)

        case (1, 3):
            SessionStore.shared.clearWallpaper()
            tableView.reloadData()
            onAppearanceChanged?()

        case (1, 4):
            let next = !SessionStore.shared.isRTLPreferred()
            SessionStore.shared.setRTLPreferred(next)
            Theme.applyGlobalAppearance()
            title = next ? "الإعدادات" : "Settings"
            navigationItem.leftBarButtonItem?.title = next ? "إغلاق" : "Done"
            tableView.reloadData()
            onAppearanceChanged?()

        case (2, 3):
            let notifySettings = UIUserNotificationSettings(types: [.alert, .sound, .badge], categories: nil)
            UIApplication.shared.registerUserNotificationSettings(notifySettings)
            let testNote = UILocalNotification()
            testNote.fireDate = Date(timeIntervalSinceNow: 4.0)
            testNote.alertTitle = "Messenger"
            testNote.alertBody = isRTL ? "تجربة الإشعارات: التنبيهات تعمل بنجاح!" : "Test Notification: Alerts are working!"
            testNote.soundName = UILocalNotificationDefaultSoundName
            UIApplication.shared.scheduleLocalNotification(testNote)

            let alert = UIAlertController(
                title: isRTL ? "تمت جدولة الإشعار" : "Notification Scheduled",
                message: isRTL ? "اخرج من التطبيق للشاشة الرئيسية خلال 4 ثوانٍ لرؤية الإشعار." : "Press the Home button now — a test banner will appear in 4 seconds.",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
            present(alert, animated: true, completion: nil)

        case (2, 4):
            presentCloudBrowserConfigMenu(isRTL: isRTL)

        case (2, 5):
            presentDirectSipConfigMenu(isRTL: isRTL)

        case (2, 6):
            let currentHost = SessionStore.shared.loadPCCallBridgeHost() ?? ""
            let sheet = UIAlertController(
                title: isRTL ? "جسر المكالمات مع الكمبيوتر" : "PC Call Bridge",
                message: isRTL
                    ? "عند الضغط على 📞 أو 📹 في أي محادثة، يفتح الكمبيوتر محادثة ماسنجر تلقائياً وينقلك لـ Remote Desktop بالصوت والميكروفون."
                    : "Tap Call or Video in any chat to auto-open that Messenger thread on your PC and launch Remote Desktop with 2-way mic & speaker.",
                preferredStyle: .alert
            )
            sheet.addAction(UIAlertAction(title: isRTL ? "تعيين عنوان الكمبيوتر (IP)" : "Set PC IP Address", style: .default) { [weak self] _ in
                let prompt = UIAlertController(
                    title: isRTL ? "عنوان الكمبيوتر (IP:8765)" : "PC Bridge IP",
                    message: isRTL ? "مثال: 192.168.1.15" : "Example: 192.168.1.15",
                    preferredStyle: .alert
                )
                prompt.addTextField { tf in
                    tf.placeholder = "192.168.1.15:8765"
                    tf.text = currentHost
                    tf.keyboardType = .URL
                    tf.autocapitalizationType = .none
                    tf.autocorrectionType = .no
                }
                prompt.addAction(UIAlertAction(title: isRTL ? "حفظ" : "Save", style: .default) { _ in
                    let val = prompt.textFields?.first?.text ?? ""
                    SessionStore.shared.savePCCallBridgeHost(val)
                    self?.tableView.reloadData()
                })
                prompt.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
                self?.present(prompt, animated: true, completion: nil)
            })
            sheet.addAction(UIAlertAction(title: isRTL ? "نسخ سكريبت PowerShell" : "Copy PC PowerShell Script", style: .default) { [weak self] _ in
                UIPasteboard.general.string = SessionStore.shared.pcCallBridgePowerShellScript()
                let copied = UIAlertController(
                    title: isRTL ? "تم النسخ" : "Copied",
                    message: isRTL ? "الصق السكريبت في PowerShell على ويندوز وشغّله." : "Paste and run in Windows PowerShell.",
                    preferredStyle: .alert
                )
                copied.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                self?.present(copied, animated: true, completion: nil)
            })
            if !currentHost.isEmpty {
                sheet.addAction(UIAlertAction(title: isRTL ? "اختبار الاتصال الآن" : "Test PC Connection", style: .default) { [weak self] _ in
                    MatrixClient.shared.triggerPCCallBridge(
                        rawHost: currentHost,
                        recipientUid: nil,
                        roomName: "",
                        isVideo: false,
                        isPingOnly: true
                    ) { result in
                        let statusAlert: UIAlertController
                        switch result {
                        case .success:
                            statusAlert = UIAlertController(
                                title: isRTL ? "متصل بنجاح" : "Connected",
                                message: isRTL ? "جسر المكالمات على الكمبيوتر يعمل بنجاح!" : "PC Call Bridge responded OK!",
                                preferredStyle: .alert
                            )
                        case .failure(let err):
                            statusAlert = UIAlertController(
                                title: isRTL ? "فشل الاتصال" : "Connection Failed",
                                message: err.readableMessage,
                                preferredStyle: .alert
                            )
                        }
                        statusAlert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                        self?.present(statusAlert, animated: true, completion: nil)
                    }
                })
            }
            sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
            present(sheet, animated: true, completion: nil)

        case (2, 7):
            let guideTitle = isRTL ? "إشعارات الجيلبريك 24/7 والمكالمات" : "Jailbreak 24/7 & Calls Guide"
            let guideBody = isRTL
                ? "1) الإشعارات الفورية 24/7:\nثبّت من Cydia أداة Watchdog Lite (BigBoss) أو Dissident، واختر Messenger وفعّل Foreground.\n\n2) مكالمات ماسنجر التلقائية (بدون كمبيوتر وبدون رقم):\nمن الإعدادات -> متصفح سحابي لمكالمات ماسنجر -> اختر 'إنشاء السحابة تلقائياً بضغطة واحدة' والصق توكن Hugging Face فقط! التطبيق ينشئ السحابة ويرفع الملفات ويضبط الرابط تلقائياً.\n\n3) بديل SIP المباشر: استخدم sip2sip.info مع Linphone."
                : "1) Instant 24/7 Notifications:\nInstall Watchdog Lite from Cydia, select Messenger, and set Foreground.\n\n2) Automatic Messenger Calls (No PC):\nSettings -> Cloud Browser -> tap 'One-Tap Auto-Deploy (HF Token)' and paste a Hugging Face Write Token. The app creates and configures the Docker Space automatically."
            let alert = UIAlertController(title: guideTitle, message: guideBody, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: isRTL ? "فهمت" : "Got It", style: .default, handler: nil))
            present(alert, animated: true, completion: nil)

        case (2, 9):
            let freed = MatrixClient.shared.clearTempMediaCache()
            MatrixClient.shared.trimMemoryCaches(aggressive: true)
            let alert = UIAlertController(
                title: isRTL ? "تم تحسين الذاكرة" : "Cache Cleared",
                message: isRTL ? "تم تفريغ الذاكرة المؤقتة وتحرير \(freed)." : "Cleared temporary media cache (\(freed) freed).",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
            present(alert, animated: true, completion: nil)

        case (3, 0):
            dismiss(animated: true) {
                MatrixClient.shared.logout()
                if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
                    appDelegate.switchRoot(to: LoginVC())
                }
            }
        default:
            break
        }
    }

    private func presentDirectSipConfigMenu(isRTL: Bool) {
        let existing = SessionStore.shared.loadSipAccount()
        var st = SipCallStatus()
        sip_engine_get_status(&st)
        let statusStr = withUnsafePointer(to: &st.status_text) { ptr -> String in
            return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                return String(cString: $0)
            }
        }
        let body = isRTL
            ? "مكالمات صوتية حقيقية بدون كمبيوتر وبدون رقم هاتف!\nسجّل مجاناً بالإيميل فقط على sip2sip.info (أو iptel.org)، وأصدقاؤك على أندرويد يستخدمون تطبيق Linphone مجاناً بنفس الطريقة.\n\(statusStr.isEmpty ? "" : "\nالحالة: \(statusStr)")"
            : "Real voice calls with NO PC and NO phone number!\nSign up free with email only at sip2sip.info (or iptel.org). Android friends install free Linphone from Google Play.\n\(statusStr.isEmpty ? "" : "\nStatus: \(statusStr)")"

        let menu = UIAlertController(
            title: isRTL ? "المكالمات المباشرة (SIP VoIP)" : "Direct Voice Calls (SIP)",
            message: body,
            preferredStyle: .alert
        )

        menu.addAction(UIAlertAction(title: isRTL ? "إدخال / تعديل حساب SIP" : "Enter / Edit SIP Account", style: .default) { [weak self] _ in
            let form = UIAlertController(
                title: isRTL ? "بيانات حساب SIP" : "SIP Account Credentials",
                message: isRTL ? "مثال: username على sip2sip.info" : "Example: username on sip2sip.info",
                preferredStyle: .alert
            )
            form.addTextField { tf in
                tf.placeholder = isRTL ? "اسم المستخدم (بدون @)" : "Username (without @)"
                tf.text = existing?.username ?? ""
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            }
            form.addTextField { tf in
                tf.placeholder = isRTL ? "كلمة المرور" : "Password"
                tf.text = existing?.password ?? ""
                tf.isSecureTextEntry = true
            }
            form.addTextField { tf in
                tf.placeholder = "sip2sip.info"
                tf.text = existing?.domain ?? "sip2sip.info"
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            }
            form.addAction(UIAlertAction(title: isRTL ? "حفظ واتصال" : "Save & Connect", style: .default) { _ in
                let user = form.textFields?[0].text ?? ""
                let pass = form.textFields?[1].text ?? ""
                let dom = form.textFields?[2].text ?? "sip2sip.info"
                SessionStore.shared.saveSipAccount(username: user, password: pass, domain: dom, proxy: "")
                if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
                    appDelegate.startSipEngineIfConfigured()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.tableView.reloadData()
                }
            })
            form.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
            self?.present(form, animated: true, completion: nil)
        })

        if existing != nil {
            menu.addAction(UIAlertAction(title: isRTL ? "الاتصال بعنوان SIP الآن" : "Dial SIP Address Now", style: .default) { [weak self] _ in
                let dial = UIAlertController(
                    title: isRTL ? "اتصال صوتي مباشر" : "Dial SIP Address",
                    message: isRTL ? "اكتب اسم مستخدم صديقك (مثال: ahmed@sip2sip.info)" : "Enter friend's SIP URI (e.g. ahmed@sip2sip.info)",
                    preferredStyle: .alert
                )
                dial.addTextField { tf in
                    tf.placeholder = "friend@sip2sip.info"
                    tf.autocapitalizationType = .none
                    tf.autocorrectionType = .no
                    tf.keyboardType = .emailAddress
                }
                dial.addAction(UIAlertAction(title: isRTL ? "اتصال" : "Call", style: .default) { _ in
                    let target = (dial.textFields?.first?.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                    guard !target.isEmpty else {
                        return
                    }
                    let callVC = LiveVoiceCallVC(displayName: target, targetUri: target, isIncoming: false)
                    callVC.modalPresentationStyle = .fullScreen
                    self?.present(callVC, animated: true, completion: nil)
                })
                dial.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
                self?.present(dial, animated: true, completion: nil)
            })

            menu.addAction(UIAlertAction(title: isRTL ? "إزالة حساب SIP" : "Disconnect SIP Account", style: .destructive) { [weak self] _ in
                SessionStore.shared.clearSipAccount()
                sip_engine_stop()
                self?.tableView.reloadData()
            })
        }

        menu.addAction(UIAlertAction(title: isRTL ? "فتح موقع التسجيل المجاني" : "Open Free sip2sip.info Signup", style: .default) { _ in
            if let url = URL(string: "https://mdns.sipthor.net/register_sip_account.phtml") {
                _ = UIApplication.shared.openURL(url)
            }
        })
        menu.addAction(UIAlertAction(title: isRTL ? "إغلاق" : "Close", style: .cancel, handler: nil))
        present(menu, animated: true, completion: nil)
    }

    private func presentCloudBrowserConfigMenu(isRTL: Bool) {
        let existingUrl = SessionStore.shared.loadCloudBrowserURL() ?? ""
        let existingTok = SessionStore.shared.loadCloudBrowserToken()
        let desc = isRTL
            ? "تشغيل تلقائي كامل بدون كمبيوتر! أنشئ سحابة مجانية بضغطة واحدة عبر توكن Hugging Face وسيتكفل التطبيق برفع السيرفر وحفظ الرابط وتجهيز الاتصال التلقائي."
            : "Fully automatic setup with NO PC! Paste a free Hugging Face Write Token once and the app will create the Space, upload the call bridge, and configure everything automatically."

        let menu = UIAlertController(
            title: isRTL ? "المتصفح السحابي التلقائي" : "Auto Cloud Browser",
            message: desc,
            preferredStyle: .alert
        )

        menu.addAction(UIAlertAction(title: isRTL ? "إنشاء السحابة تلقائياً بضغطة واحدة 🚀" : "One-Tap Auto-Deploy (HF Token) 🚀", style: .default) { [weak self] _ in
            self?.presentAutoDeployPrompt(isRTL: isRTL)
        })

        if !existingUrl.isEmpty {
            menu.addAction(UIAlertAction(title: isRTL ? "فتح المتصفح السحابي الآن (تسجيل دخول / اتصال)" : "Open Cloud Browser Now", style: .default) { [weak self] _ in
                let vc = CloudBrowserVC(roomName: "Messenger Cloud", initialUid: nil)
                vc.modalPresentationStyle = .fullScreen
                self?.present(vc, animated: true, completion: nil)
            })
            menu.addAction(UIAlertAction(title: isRTL ? "اختبار اتصال السيرفر السحابي" : "Test Cloud Connection", style: .default) { [weak self] _ in
                MatrixClient.shared.checkCloudBrowserHealth(baseURL: existingUrl, token: existingTok) { ok, info in
                    let res = UIAlertController(
                        title: ok ? (isRTL ? "متصل بنجاح ✅" : "Connected ✅") : (isRTL ? "السيرفر قيد التشغيل أو البناء" : "Server Building / Offline"),
                        message: info,
                        preferredStyle: .alert
                    )
                    res.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                    self?.present(res, animated: true, completion: nil)
                }
            })
        }

        menu.addAction(UIAlertAction(title: isRTL ? "إدخال / تعديل الرابط يدوياً" : "Enter Cloud URL Manually", style: .default) { [weak self] _ in
            let form = UIAlertController(
                title: isRTL ? "رابط المتصفح السحابي" : "Cloud Browser URL",
                message: isRTL ? "مثال: https://user-messenger.hf.space" : "Example: https://user-messenger.hf.space",
                preferredStyle: .alert
            )
            form.addTextField { tf in
                tf.placeholder = "https://name-space.hf.space"
                tf.text = existingUrl
                tf.keyboardType = .URL
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            }
            form.addTextField { tf in
                tf.placeholder = isRTL ? "رمز الحماية (اختياري)" : "Bridge Token (optional)"
                tf.text = existingTok
                tf.autocapitalizationType = .none
                tf.autocorrectionType = .no
            }
            form.addAction(UIAlertAction(title: isRTL ? "حفظ" : "Save", style: .default) { _ in
                let u = form.textFields?[0].text ?? ""
                let t = form.textFields?[1].text ?? ""
                SessionStore.shared.saveCloudBrowserURL(u, token: t)
                self?.tableView.reloadData()
            })
            form.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
            self?.present(form, animated: true, completion: nil)
        })

        menu.addAction(UIAlertAction(title: isRTL ? "إغلاق" : "Close", style: .cancel, handler: nil))
        present(menu, animated: true, completion: nil)
    }

    private func presentAutoDeployPrompt(isRTL: Bool) {
        let prompt = UIAlertController(
            title: isRTL ? "النشر التلقائي على Hugging Face" : "Auto-Deploy to Hugging Face",
            message: isRTL
                ? "أنشئ توكن مجاني بصلاحية Write (يبدأ بـ hf_) والصقه هنا، وسيتم بناء وتشغيل السحابة تلقائياً بالكامل بدون رفع أي ملفات يدوياً."
                : "Create a free Write token (starts with hf_) and paste it here. The app will automatically build and configure your private Cloud Browser.",
            preferredStyle: .alert
        )
        prompt.addTextField { tf in
            tf.placeholder = "hf_xxxxxxxxxxxxxxxxxxxxxxxx"
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.isSecureTextEntry = true
        }
        prompt.addAction(UIAlertAction(title: isRTL ? "إنشاء وتشغيل تلقائي 🚀" : "Auto-Deploy Now 🚀", style: .default) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let hfTok = (prompt.textFields?.first?.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard !hfTok.isEmpty else {
                return
            }
            let progressAlert = UIAlertController(
                title: isRTL ? "جاري النشر التلقائي..." : "Auto-Deploying...",
                message: isRTL ? "جاري إنشاء السحابة ورفع ملفات الاتصال عبر OpenSSL 3..." : "Creating Space and uploading Cloud Browser files...",
                preferredStyle: .alert
            )
            strongSelf.present(progressAlert, animated: true, completion: nil)

            MatrixClient.shared.autoDeployHuggingFaceSpace(hfToken: hfTok) { [weak self] result in
                progressAlert.dismiss(animated: true) {
                    guard let innerSelf = self else {
                        return
                    }
                    innerSelf.tableView.reloadData()
                    switch result {
                    case .success(let deployed):
                        innerSelf.waitForSpaceReadyAndOpen(spaceUrl: deployed.spaceUrl, bridgeToken: deployed.bridgeToken, isRTL: isRTL)
                    case .failure(let err):
                        let errAlert = UIAlertController(
                            title: isRTL ? "تعذر النشر التلقائي" : "Auto-Deploy Failed",
                            message: err.readableMessage,
                            preferredStyle: .alert
                        )
                        errAlert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                        innerSelf.present(errAlert, animated: true, completion: nil)
                    }
                }
            }
        })
        prompt.addAction(UIAlertAction(title: isRTL ? "الحصول على توكن Write 🌐" : "Get Free Write Token 🌐", style: .default) { _ in
            if let url = URL(string: "https://huggingface.co/settings/tokens/new?tokenType=write") {
                _ = UIApplication.shared.openURL(url)
            }
        })
        prompt.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(prompt, animated: true, completion: nil)
    }

    private func waitForSpaceReadyAndOpen(spaceUrl: String, bridgeToken: String, isRTL: Bool) {
        autoDeployCancelled = false
        let waitAlert = UIAlertController(
            title: isRTL ? "تم الرفع بنجاح ✅" : "Space Created ✅",
            message: isRTL
                ? "تم حفظ الرابط:\n\(spaceUrl)\n\nيتم الآن تشغيل الخادم السحابي لأول مرة (حوالي دقيقتين). سيتابع التطبيق الفحص التلقائي ويفتح شاشة الدخول فور الجاهزية..."
                : "Saved URL:\n\(spaceUrl)\n\nFirst-time container startup takes ~2 minutes. Checking automatically and opening once ready...",
            preferredStyle: .alert
        )
        waitAlert.addAction(UIAlertAction(title: isRTL ? "فتح الآن بدون انتظار" : "Open Now", style: .default) { [weak self] _ in
            self?.autoDeployCancelled = true
            let vc = CloudBrowserVC(roomName: "Messenger Cloud", initialUid: nil)
            vc.modalPresentationStyle = .fullScreen
            self?.present(vc, animated: true, completion: nil)
        })
        waitAlert.addAction(UIAlertAction(title: isRTL ? "إخفاء والمتابعة بالخلفية" : "Hide", style: .cancel) { [weak self] _ in
            self?.autoDeployCancelled = true
        })
        autoDeployWaitAlert = waitAlert
        present(waitAlert, animated: true, completion: nil)
        pollCloudSpaceReady(spaceUrl: spaceUrl, bridgeToken: bridgeToken, isRTL: isRTL, attempt: 1)
    }

    private func pollCloudSpaceReady(spaceUrl: String, bridgeToken: String, isRTL: Bool, attempt: Int) {
        if autoDeployCancelled || attempt > 30 {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            guard let strongSelf = self, !strongSelf.autoDeployCancelled else {
                return
            }
            MatrixClient.shared.checkCloudBrowserHealth(baseURL: spaceUrl, token: bridgeToken) { [weak strongSelf] ok, _ in
                guard let innerSelf = strongSelf, !innerSelf.autoDeployCancelled else {
                    return
                }
                if ok {
                    innerSelf.autoDeployCancelled = true
                    if let waitAlert = innerSelf.autoDeployWaitAlert {
                        waitAlert.dismiss(animated: true) {
                            let vc = CloudBrowserVC(roomName: "Messenger Cloud", initialUid: nil)
                            vc.modalPresentationStyle = .fullScreen
                            innerSelf.present(vc, animated: true, completion: nil)
                        }
                    } else {
                        let vc = CloudBrowserVC(roomName: "Messenger Cloud", initialUid: nil)
                        vc.modalPresentationStyle = .fullScreen
                        innerSelf.present(vc, animated: true, completion: nil)
                    }
                } else {
                    innerSelf.autoDeployWaitAlert?.message = isRTL
                        ? "تم حفظ الرابط:\n\(spaceUrl)\n\nجاري تجهيز المتصفح السحابي... (فحص #\(attempt + 1))"
                        : "Saved URL:\n\(spaceUrl)\n\nBuilding cloud container... (check #\(attempt + 1))"
                    innerSelf.pollCloudSpaceReady(spaceUrl: spaceUrl, bridgeToken: bridgeToken, isRTL: isRTL, attempt: attempt + 1)
                }
            }
        }
    }

    @objc private func handleDarkModeSwitch(_ sender: UISwitch) {
        SessionStore.shared.setDarkModeEnabled(sender.isOn)
        Theme.applyGlobalAppearance()
        applyTheme()
        tableView.reloadData()
        onAppearanceChanged?()
    }

    @objc private func handleE2EEFooterSwitch(_ sender: UISwitch) {
        SessionStore.shared.setShowDetailedE2EEFooter(sender.isOn)
        onAppearanceChanged?()
    }

    @objc private func handleNotificationsSwitch(_ sender: UISwitch) {
        SessionStore.shared.setNotificationsEnabled(sender.isOn)
    }

    @objc private func handleJailbreakSyncSwitch(_ sender: UISwitch) {
        SessionStore.shared.setJailbreakAlwaysOnSyncEnabled(sender.isOn)
    }

    @objc private func handleLowRamSwitch(_ sender: UISwitch) {
        SessionStore.shared.setLowRamModeEnabled(sender.isOn)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true, completion: nil)
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true, completion: nil)
        guard let picked = info[.originalImage] as? UIImage else {
            return
        }
        let size = picked.size
        let longest = max(size.width, size.height)
        var finalImg = picked
        if longest > 1800.0 && longest > 0 {
            let scale = 1800.0 / longest
            let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
            UIGraphicsBeginImageContextWithOptions(targetSize, false, 1.0)
            picked.draw(in: CGRect(origin: .zero, size: targetSize))
            if let scaled = UIGraphicsGetImageFromCurrentImageContext() {
                finalImg = scaled
            }
            UIGraphicsEndImageContext()
        }
        if let jpegData = finalImg.jpegData(compressionQuality: 0.82) {
            SessionStore.shared.saveWallpaperData(jpegData)
            tableView.reloadData()
            onAppearanceChanged?()
        }
    }
}
