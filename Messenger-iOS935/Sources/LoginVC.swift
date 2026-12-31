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
    private let usernameLabel = UILabel()
    private let usernameField = UITextField()
    private let secretLabel = UILabel()
    private let secretField = UITextField()
    private let hintLabel = UILabel()

    private let loginButton = UIButton(type: .system)
    private let rtlButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .white)
    private let statusLabel = UILabel()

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

        configureLabel(homeserverLabel)
        configureTextField(homeserverField, placeholder: "https://matrix.beeper.com", secure: false)
        homeserverField.text = "https://matrix.beeper.com"
        homeserverField.keyboardType = .URL
        homeserverField.autocapitalizationType = .none
        homeserverField.autocorrectionType = .no

        configureLabel(usernameLabel)
        configureTextField(usernameField, placeholder: "Leave empty for Access Token (Beeper)", secure: false)
        usernameField.autocapitalizationType = .none
        usernameField.autocorrectionType = .no

        configureLabel(secretLabel)
        configureTextField(secretField, placeholder: "syt_... Access Token or Password", secure: true)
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

            homeserverLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 32.0),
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

            loginButton.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 22.0),
            loginButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            loginButton.widthAnchor.constraint(equalToConstant: 360.0),
            loginButton.heightAnchor.constraint(equalToConstant: 48.0),

            spinner.centerXAnchor.constraint(equalTo: loginButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: loginButton.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: loginButton.bottomAnchor, constant: 14.0),
            statusLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            statusLabel.widthAnchor.constraint(equalToConstant: 360.0),

            rtlButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 24.0),
            rtlButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            rtlButton.heightAnchor.constraint(equalToConstant: 40.0),
            rtlButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -36.0)
        ])

        // Compact phone width fallback
        let minPadding: CGFloat = 24.0
        if view.bounds.width < 410.0 {
            let maxW = view.bounds.width - (minPadding * 2.0)
            for sub in [homeserverLabel, homeserverField, usernameLabel, usernameField, secretLabel, secretField, hintLabel, loginButton, statusLabel] {
                for constraint in contentView.constraints {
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
        let alignment: NSTextAlignment = isRTL ? .right : .left
        let attr: UISemanticContentAttribute = isRTL ? .forceRightToLeft : .forceLeftToRight

        view.semanticContentAttribute = attr
        homeserverLabel.textAlignment = alignment
        usernameLabel.textAlignment = alignment
        secretLabel.textAlignment = alignment
        homeserverField.textAlignment = .left
        usernameField.textAlignment = alignment
        secretField.textAlignment = .left
        hintLabel.textAlignment = alignment

        if isRTL {
            titleLabel.text = "Messenger"
            subtitleLabel.text = "عميل Matrix و Beeper المشفر بالكامل لنظام iOS 9.3.5"
            homeserverLabel.text = "الخادم (Homeserver)"
            usernameLabel.text = "اسم المستخدم (اختياري)"
            secretLabel.text = "رمز الوصول (syt_...) أو كلمة المرور"
            hintLabel.text = "للدخول إلى Beeper: اترك اسم المستخدم فارغاً والصق رمز syt_... ثم اضغط تسجيل الدخول."
            loginButton.setTitle("تسجيل الدخول", for: .normal)
            rtlButton.setTitle("Switch to English (LTR)", for: .normal)
        } else {
            titleLabel.text = "Messenger"
            subtitleLabel.text = "Native E2EE Matrix & Beeper client for iOS 9.3.5"
            homeserverLabel.text = "Homeserver"
            usernameLabel.text = "Username (optional)"
            secretLabel.text = "Access Token (syt_...) or Password"
            hintLabel.text = "For Beeper: leave Username empty and paste your syt_... Access Token. Verified via /account/whoami."
            loginButton.setTitle("Sign In", for: .normal)
            rtlButton.setTitle("التبديل إلى العربية (RTL)", for: .normal)
        }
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
        if loading {
            loginButton.setTitle("", for: .normal)
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
            let isRTL = SessionStore.shared.isRTLPreferred()
            loginButton.setTitle(isRTL ? "تسجيل الدخول" : "Sign In", for: .normal)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === homeserverField {
            usernameField.becomeFirstResponder()
        } else if textField === usernameField {
            secretField.becomeFirstResponder()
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
