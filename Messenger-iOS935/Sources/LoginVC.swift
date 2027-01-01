import UIKit

final class LoginVC: UIViewController, UITextFieldDelegate {
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private let logoBadge = UIView()
    private let logoGlyph = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private let homeserverLabel = UILabel()
    private let homeserverField = UITextField()
    private let emailLabel = UILabel()
    private let emailField = UITextField()
    private let codeLabel = UILabel()
    private let codeField = UITextField()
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
        logoBadge.backgroundColor = UIColor(red: 139.0 / 255.0, green: 51.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
        logoBadge.layer.cornerRadius = 24.0
        contentView.addSubview(logoBadge)

        logoGlyph.translatesAutoresizingMaskIntoConstraints = false
        logoGlyph.text = "⚡"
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

        configureLabel(homeserverLabel)
        configureTextField(homeserverField, placeholder: "https://matrix.beeper.com")
        homeserverField.text = "https://matrix.beeper.com"
        homeserverField.keyboardType = .URL
        homeserverField.autocapitalizationType = .none
        homeserverField.autocorrectionType = .no

        configureLabel(emailLabel)
        configureTextField(emailField, placeholder: "example@gmail.com")
        emailField.keyboardType = .emailAddress
        emailField.autocapitalizationType = .none
        emailField.autocorrectionType = .no
        emailField.addTarget(self, action: #selector(handleEmailFieldChanged), for: .editingChanged)

        configureLabel(codeLabel)
        configureTextField(codeField, placeholder: "6-digit code")
        codeField.keyboardType = .numbersAndPunctuation
        codeField.autocapitalizationType = .none
        codeField.autocorrectionType = .no
        codeField.returnKeyType = .go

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

            logoBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 54.0),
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

            homeserverLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 28.0),
            homeserverLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            homeserverLabel.widthAnchor.constraint(equalToConstant: 360.0),

            homeserverField.topAnchor.constraint(equalTo: homeserverLabel.bottomAnchor, constant: 6.0),
            homeserverField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            homeserverField.widthAnchor.constraint(equalToConstant: 360.0),
            homeserverField.heightAnchor.constraint(equalToConstant: 44.0),

            emailLabel.topAnchor.constraint(equalTo: homeserverField.bottomAnchor, constant: 16.0),
            emailLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            emailLabel.widthAnchor.constraint(equalToConstant: 360.0),

            emailField.topAnchor.constraint(equalTo: emailLabel.bottomAnchor, constant: 6.0),
            emailField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            emailField.widthAnchor.constraint(equalToConstant: 360.0),
            emailField.heightAnchor.constraint(equalToConstant: 44.0),

            codeLabel.topAnchor.constraint(equalTo: emailField.bottomAnchor, constant: 16.0),
            codeLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            codeLabel.widthAnchor.constraint(equalToConstant: 360.0),

            codeField.topAnchor.constraint(equalTo: codeLabel.bottomAnchor, constant: 6.0),
            codeField.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            codeField.widthAnchor.constraint(equalToConstant: 360.0),
            codeField.heightAnchor.constraint(equalToConstant: 44.0),

            hintLabel.topAnchor.constraint(equalTo: codeField.bottomAnchor, constant: 8.0),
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

        let minPadding: CGFloat = 24.0
        if view.bounds.width < 410.0 {
            let maxW = view.bounds.width - (minPadding * 2.0)
            for sub in [homeserverLabel, homeserverField, emailLabel, emailField, codeLabel, codeField, hintLabel, loginButton, statusLabel] {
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

    private func configureTextField(_ field: UITextField, placeholder: String) {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.placeholder = placeholder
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
        let alignment: NSTextAlignment = isRTL ? .right : .left
        let attr: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight

        view.semanticContentAttribute = attr
        homeserverLabel.textAlignment = alignment
        emailLabel.textAlignment = alignment
        codeLabel.textAlignment = alignment
        homeserverField.textAlignment = .left
        emailField.textAlignment = .left
        codeField.textAlignment = .left
        hintLabel.textAlignment = alignment

        let hasReq = (pendingBeeperRequestId != nil)
        codeField.isEnabled = hasReq
        codeField.alpha = hasReq ? 1.0 : 0.55
        resendButton.isHidden = !hasReq

        if isRTL {
            titleLabel.text = "Messenger"
            subtitleLabel.text = "تسجيل الدخول الآمن عبر بريد Beeper المشفر بالكامل"
            homeserverLabel.text = "الخادم (Homeserver)"
            emailLabel.text = "البريد الإلكتروني في Beeper"
            emailField.placeholder = "example@gmail.com"
            codeLabel.text = "رمز التحقق المرسل للبريد"
            codeField.placeholder = "أدخل الرمز المكون من 6 أرقام بعد وصوله"
            hintLabel.text = "ينشئ تسجيل الدخول عبر البريد جلسة وجهازاً مستقلاً للآيباد دون أي تعارض مع الكمبيوتر."
            loginButton.setTitle(hasReq ? "تأكيد الرمز وتسجيل الدخول" : "إرسال رمز التحقق للبريد", for: .normal)
            resendButton.setTitle("إعادة إرسال الرمز", for: .normal)
            rtlButton.setTitle("Switch to English (LTR)", for: .normal)
        } else {
            titleLabel.text = "Messenger"
            subtitleLabel.text = "Sign in securely with your Beeper Email"
            homeserverLabel.text = "Homeserver"
            emailLabel.text = "Beeper Email"
            emailField.placeholder = "example@gmail.com"
            codeLabel.text = "Email Verification Code"
            codeField.placeholder = "Enter 6-digit code after sending"
            hintLabel.text = "Creates an independent encrypted device session for this iPad with zero conflicts with Beeper Desktop."
            loginButton.setTitle(hasReq ? "Verify Code & Sign In" : "Send Verification Code", for: .normal)
            resendButton.setTitle("Resend code", for: .normal)
            rtlButton.setTitle("التبديل إلى العربية (RTL)", for: .normal)
        }
    }

    @objc private func handleEmailFieldChanged() {
        if pendingBeeperRequestId != nil {
            pendingBeeperRequestId = nil
            codeField.text = ""
            applyLocalization()
        }
    }

    @objc private func handleResendCode() {
        pendingBeeperRequestId = nil
        codeField.text = ""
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
        let email = (emailField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let code = (codeField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let isRTL = SessionStore.shared.isRTLPreferred()

        if let activeReqId = pendingBeeperRequestId {
            if code.isEmpty {
                statusLabel.textColor = Theme.danger
                statusLabel.text = isRTL
                    ? "أدخل رمز التحقق المرسل إلى بريدك."
                    : "Enter the verification code sent to your email."
                return
            }
            setLoading(true)
            statusLabel.textColor = Theme.textSecondary
            statusLabel.text = isRTL
                ? "جارٍ التحقق من الرمز وإنشاء جلسة الآيباد..."
                : "Verifying code & creating dedicated iPad session..."
            MatrixClient.shared.completeBeeperEmailLogin(homeserver: homeserver, requestId: activeReqId, code: code) { [weak self] result in
                self?.handleAuthResult(result)
            }
        } else {
            if email.isEmpty || !email.contains("@") {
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
            MatrixClient.shared.requestBeeperEmailCode(email: email) { [weak self] reqResult in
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
                        ? "تم إرسال رمز التحقق إلى \(email). أدخله في الحقل أعلاه ثم اضغط تأكيد."
                        : "Verification code sent to \(email). Enter it above and tap Verify."
                    strongSelf.codeField.becomeFirstResponder()
                }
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
            emailField.becomeFirstResponder()
        } else if textField === emailField {
            if pendingBeeperRequestId == nil {
                handleLoginTapped()
            } else {
                codeField.becomeFirstResponder()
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
