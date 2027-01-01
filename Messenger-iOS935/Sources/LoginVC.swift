import UIKit

final class LoginVC: UIViewController, UITextFieldDelegate {
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let logoBadge = UIView()
    private let logoGlyph = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private let modeSegmented = UISegmentedControl(items: ["Beeper Email", "Token / Password"])
    private let homeserverLabel = UILabel()
    private let homeserverField = UITextField()
    private let usernameLabel = UILabel()
    private let usernameField = UITextField()
    private let secretLabel = UILabel()
    private let secretField = UITextField()
    private let hintLabel = UILabel()

    private let loginButton = UIButton(type: .system)
    private let resendButton = UIButton(type: .system)
    private let rtlButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .white)
    private let statusLabel = UILabel()

    private var pendingBeeperRequestId: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        navigationController?.setNavigationBarHidden(true, animated: false)
        setupUI()
        applyLocalization()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        logoBadge.translatesAutoresizingMaskIntoConstraints = false
        logoBadge.backgroundColor = Theme.messengerBlue
        logoBadge.layer.cornerRadius = 24.0
        contentView.addSubview(logoBadge)

        logoGlyph.translatesAutoresizingMaskIntoConstraints = false
        logoGlyph.text = "M"
        logoGlyph.font = UIFont.boldSystemFont(ofSize: 34.0)
        logoGlyph.textColor = UIColor.white
        logoGlyph.textAlignment = .center
        logoBadge.addSubview(logoGlyph)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.boldSystemFont(ofSize: 28.0)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.textAlignment = .center
        contentView.addSubview(titleLabel)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = UIFont.systemFont(ofSize: 15.0)
        subtitleLabel.textColor = Theme.textSecondary
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        contentView.addSubview(subtitleLabel)

        modeSegmented.translatesAutoresizingMaskIntoConstraints = false
        modeSegmented.selectedSegmentIndex = 0
        modeSegmented.tintColor = Theme.messengerBlue
        modeSegmented.addTarget(self, action: #selector(handleModeChanged), for: .valueChanged)
        contentView.addSubview(modeSegmented)

        configureLabel(homeserverLabel)
        configureTextField(homeserverField, placeholder: "https://matrix.beeper.com", secure: false)
        homeserverField.text = "https://matrix.beeper.com"
        homeserverField.keyboardType = .URL
        homeserverField.autocapitalizationType = .none
        homeserverField.autocorrectionType = .no

        configureLabel(usernameLabel)
        configureTextField(usernameField, placeholder: "email@example.com", secure: false)
        usernameField.autocapitalizationType = .none
        usernameField.autocorrectionType = .no
        usernameField.addTarget(self, action: #selector(handleEmailFieldChanged), for: .editingChanged)

        configureLabel(secretLabel)
        configureTextField(secretField, placeholder: "6-digit code", secure: false)
        secretField.autocapitalizationType = .none
        secretField.autocorrectionType = .no
        secretField.returnKeyType = .go

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = UIFont.systemFont(ofSize: 12.5)
        hintLabel.textColor = Theme.textSecondary
        hintLabel.numberOfLines = 0
        contentView.addSubview(hintLabel)

        loginButton.translatesAutoresizingMaskIntoConstraints = false
        loginButton.backgroundColor = Theme.messengerBlue
        loginButton.setTitleColor(UIColor.white, for: .normal)
        loginButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16.0)
        loginButton.layer.cornerRadius = 10.0
        loginButton.addTarget(self, action: #selector(handleLoginTapped), for: .touchUpInside)
        contentView.addSubview(loginButton)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        loginButton.addSubview(spinner)

        resendButton.translatesAutoresizingMaskIntoConstraints = false
        resendButton.setTitleColor(Theme.messengerBlue, for: .normal)
        resendButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
        resendButton.addTarget(self, action: #selector(handleResendCode), for: .touchUpInside)
        resendButton.isHidden = true
        contentView.addSubview(resendButton)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = UIFont.systemFont(ofSize: 13.0)
        statusLabel.textColor = Theme.danger
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        contentView.addSubview(statusLabel)

        rtlButton.translatesAutoresizingMaskIntoConstraints = false
        rtlButton.setTitleColor(Theme.messengerBlue, for: .normal)
        rtlButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .medium)
        rtlButton.addTarget(self, action: #selector(handleToggleRTL), for: .touchUpInside)
        contentView.addSubview(rtlButton)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomLayoutGuide.topAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            logoBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 48.0),
            logoBadge.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            logoBadge.widthAnchor.constraint(equalToConstant: 72.0),
            logoBadge.heightAnchor.constraint(equalToConstant: 72.0),

            logoGlyph.centerXAnchor.constraint(equalTo: logoBadge.centerXAnchor),
            logoGlyph.centerYAnchor.constraint(equalTo: logoBadge.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: logoBadge.bottomAnchor, constant: 18.0),
            titleLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 420.0),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8.0),
            subtitleLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 380.0),

            modeSegmented.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 24.0),
            modeSegmented.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            modeSegmented.widthAnchor.constraint(equalToConstant: 360.0),
            modeSegmented.heightAnchor.constraint(equalToConstant: 34.0),

            homeserverLabel.topAnchor.constraint(equalTo: modeSegmented.bottomAnchor, constant: 20.0),
            homeserverLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            homeserverLabel.widthAnchor.constraint(equalToConstant: 360.0),

            homeserverField.topAnchor.constraint(equalTo: homeserverLabel.bottomAnchor, constant: 6.0),
            homeserverField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            homeserverField.widthAnchor.constraint(equalToConstant: 360.0),
            homeserverField.heightAnchor.constraint(equalToConstant: 44.0),

            usernameLabel.topAnchor.constraint(equalTo: homeserverField.bottomAnchor, constant: 16.0),
            usernameLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            usernameLabel.widthAnchor.constraint(equalToConstant: 360.0),

            usernameField.topAnchor.constraint(equalTo: usernameLabel.bottomAnchor, constant: 6.0),
            usernameField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            usernameField.widthAnchor.constraint(equalToConstant: 360.0),
            usernameField.heightAnchor.constraint(equalToConstant: 44.0),

            secretLabel.topAnchor.constraint(equalTo: usernameField.bottomAnchor, constant: 16.0),
            secretLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            secretLabel.widthAnchor.constraint(equalToConstant: 360.0),

            secretField.topAnchor.constraint(equalTo: secretLabel.bottomAnchor, constant: 6.0),
            secretField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            secretField.widthAnchor.constraint(equalToConstant: 360.0),
            secretField.heightAnchor.constraint(equalToConstant: 44.0),

            hintLabel.topAnchor.constraint(equalTo: secretField.bottomAnchor, constant: 8.0),
            hintLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            hintLabel.widthAnchor.constraint(equalToConstant: 360.0),

            loginButton.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 20.0),
            loginButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            loginButton.widthAnchor.constraint(equalToConstant: 360.0),
            loginButton.heightAnchor.constraint(equalToConstant: 48.0),

            spinner.centerXAnchor.constraint(equalTo: loginButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: loginButton.centerYAnchor),

            resendButton.topAnchor.constraint(equalTo: loginButton.bottomAnchor, constant: 8.0),
            resendButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            resendButton.heightAnchor.constraint(equalToConstant: 32.0),

            statusLabel.topAnchor.constraint(equalTo: resendButton.bottomAnchor, constant: 8.0),
            statusLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            statusLabel.widthAnchor.constraint(equalToConstant: 360.0),

            rtlButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 20.0),
            rtlButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            rtlButton.heightAnchor.constraint(equalToConstant: 40.0),
            rtlButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -36.0)
        ])

        // Compact phone width fallback
        let minPadding: CGFloat = 24.0
        if view.bounds.width < 410.0 {
            let maxW = view.bounds.width - (minPadding * 2.0)
            for sub in [modeSegmented, homeserverLabel, homeserverField, usernameLabel, usernameField, secretLabel, secretField, hintLabel, loginButton, statusLabel] {
                for constraint in sub.constraints {
                    if constraint.firstItem as? UIView === sub && constraint.firstAttribute == .width {
                        constraint.constant = maxW
                    }
                }
            }
        }
    }

    private func configureLabel(_ label: UILabel) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = UIFont.systemFont(ofSize: 13.0, weight: .semibold)
        label.textColor = Theme.textPrimary
        contentView.addSubview(label)
    }

    private func configureTextField(_ field: UITextField, placeholder: String, secure: Bool) {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholder = placeholder
        field.isSecureTextEntry = secure
        field.font = UIFont.systemFont(ofSize: 15.0)
        field.textColor = Theme.textPrimary
        field.backgroundColor = Theme.background
        field.layer.cornerRadius = 8.0
        field.layer.borderColor = Theme.border.cgColor
        field.layer.borderWidth = 1.0
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 44))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 44))
        field.rightViewMode = .always
        field.delegate = self
        contentView.addSubview(field)
    }

    private func applyLocalization() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let isEmailMode = (modeSegmented.selectedSegmentIndex == 0)
        let alignment: NSTextAlignment = isRTL ? .right : .left
        let attr: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight

        view.semanticContentAttribute = attr
        homeserverLabel.textAlignment = alignment
        usernameLabel.textAlignment = alignment
        secretLabel.textAlignment = alignment
        homeserverField.textAlignment = .left
        usernameField.textAlignment = isEmailMode ? .left : alignment
        secretField.textAlignment = .left
        hintLabel.textAlignment = alignment

        if isRTL {
            modeSegmented.setTitle("بريد Beeper (جهاز جديد)", forSegmentAt: 0)
            modeSegmented.setTitle("رمز syt_ / كلمة مرور", forSegmentAt: 1)
            titleLabel.text = "Messenger"
            subtitleLabel.text = "عميل Matrix و Beeper المشفر بالكامل لنظام iOS 9.3.5"
            homeserverLabel.text = "الخادم (Homeserver)"
            rtlButton.setTitle("Switch to English (LTR)", for: .normal)
            resendButton.setTitle("إعادة إرسال الرمز", for: .normal)

            if isEmailMode {
                usernameLabel.text = "البريد الإلكتروني في Beeper"
                usernameField.placeholder = "example@gmail.com"
                usernameField.keyboardType = .emailAddress
                secretLabel.text = "رمز التحقق المرسل للبريد"
                secretField.placeholder = "أدخل الرمز المكون من 6 أرقام بعد وصوله"
                secretField.isSecureTextEntry = false
                secretField.keyboardType = .numbersAndPunctuation
                let hasReq = (pendingBeeperRequestId != nil)
                secretField.isEnabled = hasReq
                secretField.alpha = hasReq ? 1.0 : 0.55
                resendButton.isHidden = !hasReq
                hintLabel.text = "ينشئ هذا الخيار جلسة وجهازاً مستقلاً للآيباد عبر بريدك دون التعارض مع تطبيق Beeper على الكمبيوتر."
                loginButton.setTitle(hasReq ? "تأكيد الرمز وتسجيل الدخول" : "إرسال رمز التحقق للبريد", for: .normal)
            } else {
                usernameLabel.text = "اسم المستخدم (اختياري)"
                usernameField.placeholder = "اتركه فارغاً لاستخدام رمز syt_..."
                usernameField.keyboardType = .default
                secretLabel.text = "رمز الوصول (syt_...) أو كلمة المرور"
                secretField.placeholder = "syt_... أو كلمة المرور"
                secretField.isSecureTextEntry = true
                secretField.keyboardType = .default
                secretField.isEnabled = true
                secretField.alpha = 1.0
                resendButton.isHidden = true
                hintLabel.text = "ملاحظة: لا تستخدم نفس رمز syt_ الخاص بالكمبيوتر حتى لا تتعارض مفاتيح التشفير بين الجهازين."
                loginButton.setTitle("تسجيل الدخول", for: .normal)
            }
        } else {
            modeSegmented.setTitle("Beeper Email (New Device)", forSegmentAt: 0)
            modeSegmented.setTitle("Token / Password", forSegmentAt: 1)
            titleLabel.text = "Messenger"
            subtitleLabel.text = "Native E2EE Matrix & Beeper client for iOS 9.3.5"
            homeserverLabel.text = "Homeserver"
            rtlButton.setTitle("التبديل إلى العربية (RTL)", for: .normal)
            resendButton.setTitle("Resend code", for: .normal)

            if isEmailMode {
                usernameLabel.text = "Beeper Email"
                usernameField.placeholder = "example@gmail.com"
                usernameField.keyboardType = .emailAddress
                secretLabel.text = "Email Verification Code"
                secretField.placeholder = "Enter 6-digit code after sending"
                secretField.isSecureTextEntry = false
                secretField.keyboardType = .numbersAndPunctuation
                let hasReq = (pendingBeeperRequestId != nil)
                secretField.isEnabled = hasReq
                secretField.alpha = hasReq ? 1.0 : 0.55
                resendButton.isHidden = !hasReq
                hintLabel.text = "Signs in via Beeper email code and creates an independent device ID for your iPad so it never conflicts with Beeper Desktop."
                loginButton.setTitle(hasReq ? "Verify Code & Sign In" : "Send Verification Code", for: .normal)
            } else {
                usernameLabel.text = "Username (optional)"
                usernameField.placeholder = "Leave empty for Access Token (Beeper)"
                usernameField.keyboardType = .default
                secretLabel.text = "Access Token (syt_...) or Password"
                secretField.placeholder = "syt_... Access Token or Password"
                secretField.isSecureTextEntry = true
                secretField.keyboardType = .default
                secretField.isEnabled = true
                secretField.alpha = 1.0
                resendButton.isHidden = true
                hintLabel.text = "Avoid reusing Beeper Desktop's syt_ token directly — use Beeper Email mode to give this iPad its own device ID."
                loginButton.setTitle("Sign In", for: .normal)
            }
        }
    }

    @objc private func handleModeChanged() {
        pendingBeeperRequestId = nil
        secretField.text = ""
        statusLabel.text = ""
        applyLocalization()
    }

    @objc private func handleEmailFieldChanged() {
        if modeSegmented.selectedSegmentIndex == 0 && pendingBeeperRequestId != nil {
            pendingBeeperRequestId = nil
            secretField.text = ""
            applyLocalization()
        }
    }

    @objc private func handleResendCode() {
        pendingBeeperRequestId = nil
        secretField.text = ""
        applyLocalization()
        handleLoginTapped()
    }

    @objc private func handleToggleRTL() {
        let next = !SessionStore.shared.isRTLPreferred()
        SessionStore.shared.setRTLPreferred(next)
        Theme.applyGlobalAppearance()
        applyLocalization()
    }

    @objc private func handleLoginTapped() {
        view.endEditing(true)
        let homeserver = SafeURL.normalizeHomeserver(homeserverField.text ?? "")
        let username = (usernameField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let secret = (secretField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let isRTL = SessionStore.shared.isRTLPreferred()

        if modeSegmented.selectedSegmentIndex == 0 {
            if let activeReqId = pendingBeeperRequestId {
                if secret.isEmpty {
                    statusLabel.textColor = Theme.danger
                    statusLabel.text = isRTL
                        ? "أدخل رمز التحقق المرسل إلى بريدك."
                        : "Enter the verification code sent to your email."
                    return
                }
                setLoading(true)
                statusLabel.textColor = Theme.textSecondary
                statusLabel.text = isRTL
                    ? "جارٍ التحقق من الرمز وإنشاء جهاز مستقل للآيباد..."
                    : "Verifying code & creating dedicated iPad session..."
                MatrixClient.shared.completeBeeperEmailLogin(homeserver: homeserver, requestId: activeReqId, code: secret) { [weak self] result in
                    self?.handleAuthResult(result)
                }
            } else {
                if username.isEmpty || !username.contains("@") {
                    statusLabel.textColor = Theme.danger
                    statusLabel.text = isRTL
                        ? "أدخل بريدك الإلكتروني المسجل في Beeper أولاً."
                        : "Enter your Beeper email address first."
                    return
                }
                setLoading(true)
                statusLabel.textColor = Theme.textSecondary
                statusLabel.text = isRTL
                    ? "جارٍ إرسال رمز التحقق إلى بريدك..."
                    : "Sending verification code to your email..."
                MatrixClient.shared.requestBeeperEmailCode(email: username) { [weak self] reqResult in
                    guard let strongSelf = self else {
                        return
                    }
                    strongSelf.setLoading(false)
                    switch reqResult {
                    case .failure(let err):
                        strongSelf.statusLabel.textColor = Theme.danger
                        strongSelf.statusLabel.text = err.readableMessage
                    case .success(let reqId):
                        strongSelf.pendingBeeperRequestId = reqId
                        strongSelf.applyLocalization()
                        strongSelf.statusLabel.textColor = Theme.success
                        strongSelf.statusLabel.text = isRTL
                            ? "تم إرسال رمز التحقق إلى \(username). أدخله في الحقل أعلاه ثم اضغط تأكيد."
                            : "Verification code sent to \(username). Enter it above and tap Verify."
                        strongSelf.secretField.becomeFirstResponder()
                    }
                }
            }
            return
        }

        if secret.isEmpty {
            statusLabel.textColor = Theme.danger
            statusLabel.text = "Please paste a Beeper Access Token (syt_...) or enter a password."
            return
        }

        setLoading(true)
        statusLabel.textColor = Theme.textSecondary

        // Direct Access Token mode when username is empty OR token starts with syt_
        if username.isEmpty || secret.hasPrefix("syt_") {
            statusLabel.text = "Verifying token via /_matrix/client/v3/account/whoami..."
            MatrixClient.shared.loginWithAccessToken(homeserver: homeserver, accessToken: secret) { [weak self] result in
                self?.handleAuthResult(result)
            }
        } else {
            statusLabel.text = "Signing in via /_matrix/client/v3/login..."
            MatrixClient.shared.loginWithPassword(homeserver: homeserver, username: username, password: secret) { [weak self] result in
                self?.handleAuthResult(result)
            }
        }
    }

    private func handleAuthResult(_ result: Result<MatrixSession, MatrixClientError>) {
        setLoading(false)
        switch result {
        case .failure(let err):
            statusLabel.textColor = Theme.danger
            statusLabel.text = err.readableMessage
        case .success:
            statusLabel.text = ""
            if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
                appDelegate.switchRoot(to: RoomListVC())
            }
        }
    }

    private func setLoading(_ loading: Bool) {
        loginButton.isEnabled = !loading
        loginButton.alpha = loading ? 0.72 : 1.0
        modeSegmented.isEnabled = !loading
        resendButton.isEnabled = !loading
        if loading {
            loginButton.setTitle("", for: .normal)
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
            applyLocalization()
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === homeserverField {
            usernameField.becomeFirstResponder()
        } else if textField === usernameField {
            if modeSegmented.selectedSegmentIndex == 0 && pendingBeeperRequestId == nil {
                handleLoginTapped()
            } else {
                secretField.becomeFirstResponder()
            }
        } else {
            handleLoginTapped()
        }
        return true
    }

    @objc private func keyboardWillChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let endFrameVal = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else {
            return
        }
        let endFrame = view.convert(endFrameVal.cgRectValue, from: nil)
        let overlap = max(0.0, view.bounds.height - endFrame.origin.y)
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: overlap, right: 0)
        scrollView.scrollIndicatorInsets = scrollView.contentInset
    }
}
