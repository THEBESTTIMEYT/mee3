import UIKit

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

        let isRTL = SessionStore.shared.isRTLPreferred()
        title = isRTL ? "استيراد مفتاح الاسترداد" : "4S Recovery Key"

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: isRTL ? "إغلاق" : "Close",
            style: .plain,
            target: self,
            action: #selector(handleClose)
        )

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
                        strongSelf.dismiss(animated: true, completion: nil)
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
