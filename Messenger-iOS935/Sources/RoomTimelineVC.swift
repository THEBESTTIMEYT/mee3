import UIKit

final class RoomTimelineVC: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    private var room: MatrixRoom
    private let tableView = UITableView(frame: .zero, style: .plain)

    // Composer bar is ALWAYS VISIBLE AND ENABLED — including in E2EE rooms!
    // Never gate this behind isReadOnly.
    private let composerBar = UIView()
    private let composerDivider = UIView()
    private let encryptionLabel = UILabel()
    private let messageField = UITextField()
    private let sendButton = UIButton(type: .system)
    private var composerBottomConstraint: NSLayoutConstraint?

    private var refreshTimer: Timer?
    private var isSyncing = false

    init(room: MatrixRoom) {
        self.room = room
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        title = room.displayName

        let retryItem = UIBarButtonItem(
            title: SessionStore.shared.isRTLPreferred() ? "فك التشفير" : "Decrypt",
            style: .plain,
            target: self,
            action: #selector(handleRetryDecrypt)
        )
        navigationItem.rightBarButtonItem = retryItem

        setupTimeline()
        setupComposer()
        scrollToBottom(animated: false)
        loadRoomDetailsAndHistory()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshFromCache()
        pollSyncAndRefresh()
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 3.0,
            target: self,
            selector: #selector(pollSyncAndRefresh),
            userInfo: nil,
            repeats: true
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupTimeline() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.backgroundColor = Theme.surface
        tableView.estimatedRowHeight = 64.0
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(MessageBubbleCell.self, forCellReuseIdentifier: "BubbleCell")
        view.addSubview(tableView)
    }

    private func setupComposer() {
        composerBar.translatesAutoresizingMaskIntoConstraints = false
        composerBar.backgroundColor = Theme.surface
        composerBar.isHidden = false
        composerBar.isUserInteractionEnabled = true
        view.addSubview(composerBar)

        composerDivider.translatesAutoresizingMaskIntoConstraints = false
        composerDivider.backgroundColor = Theme.border
        composerBar.addSubview(composerDivider)

        encryptionLabel.translatesAutoresizingMaskIntoConstraints = false
        encryptionLabel.font = UIFont.systemFont(ofSize: 11.0)
        encryptionLabel.numberOfLines = 2
        encryptionLabel.textColor = room.isEncrypted ? Theme.success : Theme.textSecondary
        encryptionLabel.text = room.isEncrypted
            ? E2EEManager.shared.deviceTrustSummary()
            : "Unencrypted Matrix room"
        composerBar.addSubview(encryptionLabel)

        messageField.translatesAutoresizingMaskIntoConstraints = false
        messageField.isEnabled = true
        messageField.isHidden = false
        messageField.font = UIFont.systemFont(ofSize: 15.0)
        messageField.textColor = Theme.textPrimary
        messageField.backgroundColor = Theme.incomingBubble
        messageField.layer.cornerRadius = 19.0
        messageField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 38))
        messageField.leftViewMode = .always
        messageField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 38))
        messageField.rightViewMode = .always
        messageField.returnKeyType = .send
        messageField.delegate = self

        let isRTL = SessionStore.shared.isRTLPreferred()
        messageField.placeholder = isRTL ? "اكتب رسالة..." : "Message..."
        messageField.textAlignment = isRTL ? .right : .left
        composerBar.addSubview(messageField)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.isEnabled = true
        sendButton.setTitle(isRTL ? "إرسال" : "Send", for: .normal)
        sendButton.setTitleColor(UIColor.white, for: .normal)
        sendButton.backgroundColor = Theme.messengerBlue
        sendButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 15.0)
        sendButton.layer.cornerRadius = 19.0
        sendButton.addTarget(self, action: #selector(handleSendTapped), for: .touchUpInside)
        composerBar.addSubview(sendButton)

        let bottomConstraint = composerBar.bottomAnchor.constraint(equalTo: bottomLayoutGuide.topAnchor)
        self.composerBottomConstraint = bottomConstraint

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: composerBar.topAnchor),

            composerBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composerBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomConstraint,

            composerDivider.topAnchor.constraint(equalTo: composerBar.topAnchor),
            composerDivider.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor),
            composerDivider.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor),
            composerDivider.heightAnchor.constraint(equalToConstant: 1.0),

            encryptionLabel.topAnchor.constraint(equalTo: composerDivider.bottomAnchor, constant: 6.0),
            encryptionLabel.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 16.0),
            encryptionLabel.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -16.0),

            messageField.topAnchor.constraint(equalTo: encryptionLabel.bottomAnchor, constant: 6.0),
            messageField.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 12.0),
            messageField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8.0),
            messageField.heightAnchor.constraint(equalToConstant: 38.0),
            messageField.bottomAnchor.constraint(equalTo: composerBar.bottomAnchor, constant: -10.0),

            sendButton.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -12.0),
            sendButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 72.0),
            sendButton.heightAnchor.constraint(equalToConstant: 38.0)
        ])
    }

    private func loadRoomDetailsAndHistory() {
        let rid = room.roomId
        if room.displayName.hasPrefix("!") || room.avatarMxcUrl == nil {
            MatrixClient.shared.fetchRoomMetadataRaw(roomId: rid) { [weak self] updated in
                guard let strongSelf = self, let validRoom = updated else {
                    return
                }
                strongSelf.room.displayName = validRoom.displayName
                strongSelf.room.isEncrypted = validRoom.isEncrypted
                strongSelf.room.avatarMxcUrl = validRoom.avatarMxcUrl
                strongSelf.title = validRoom.displayName
                strongSelf.encryptionLabel.textColor = validRoom.isEncrypted ? Theme.success : Theme.textSecondary
                strongSelf.encryptionLabel.text = validRoom.isEncrypted
                    ? E2EEManager.shared.deviceTrustSummary()
                    : "Unencrypted Matrix room"
            }
        }
        MatrixClient.shared.fetchRoomMessages(roomId: rid, limit: 40) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            if case .success(let updatedRoom) = result {
                let wasEmpty = strongSelf.room.messages.isEmpty
                strongSelf.room = updatedRoom
                strongSelf.title = updatedRoom.displayName
                strongSelf.tableView.reloadData()
                if wasEmpty || !updatedRoom.messages.isEmpty {
                    strongSelf.scrollToBottom(animated: !wasEmpty)
                }
            }
        }
    }

    @objc private func pollSyncAndRefresh() {
        refreshFromCache()
        if isSyncing {
            return
        }
        isSyncing = true
        MatrixClient.shared.sync(timeoutMs: 2500) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isSyncing = false
            strongSelf.refreshFromCache()
        }
    }

    @objc private func refreshFromCache() {
        if let updated = MatrixClient.shared.room(for: room.roomId) {
            let oldCount = room.messages.count
            // Preserve local optimistic bubbles until their server eventId arrives in the cache.
            let localOnly = room.messages.filter { msg in
                return msg.eventId.hasPrefix("local_")
            }
            room = updated
            if !localOnly.isEmpty {
                for localMsg in localOnly {
                    let alreadyPresent = room.messages.contains { existing in
                        return existing.eventId == localMsg.eventId ||
                            (existing.isOutgoing && existing.body == localMsg.body && abs(existing.timestampMs - localMsg.timestampMs) < 30000)
                    }
                    if !alreadyPresent {
                        room.messages.append(localMsg)
                    }
                }
                room.messages.sort { lhs, rhs in
                    return lhs.timestampMs < rhs.timestampMs
                }
            }
            title = room.displayName
            if room.isEncrypted {
                let summary = E2EEManager.shared.deviceTrustSummary()
                if !(encryptionLabel.text?.hasPrefix("Encrypting") ?? false) {
                    encryptionLabel.text = summary
                    encryptionLabel.textColor = summary.contains("err") || summary.contains("fail") ? Theme.warning : Theme.success
                }
            }
            tableView.reloadData()
            if room.messages.count > oldCount {
                scrollToBottom(animated: true)
            }
        }
    }

    @objc private func handleRetryDecrypt() {
        let updatedMessages = MatrixClient.shared.retryDecryptMessages(in: room.roomId)
        room.messages = updatedMessages
        tableView.reloadData()
        loadRoomDetailsAndHistory()
    }

    @objc private func handleSendTapped() {
        let rawText = (messageField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if rawText.isEmpty {
            return
        }
        messageField.text = ""
        sendButton.isEnabled = false
        sendButton.alpha = 0.6

        let myUserId = MatrixClient.shared.currentSession?.userId ?? "me"
        let tempId = "local_\(Int64(Date().timeIntervalSince1970 * 1000.0))"
        let optimistic = MatrixMessage(
            eventId: tempId,
            roomId: room.roomId,
            sender: myUserId,
            senderDisplayName: "You",
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000.0),
            body: rawText,
            isEncrypted: room.isEncrypted,
            isDecrypted: true,
            decryptionError: nil,
            isOutgoing: true,
            sendState: .sending,
            rawEvent: nil
        )
        room.messages.append(optimistic)
        MatrixClient.shared.appendLocalMessage(optimistic)
        tableView.reloadData()
        scrollToBottom(animated: true)

        if room.isEncrypted {
            encryptionLabel.textColor = Theme.messengerBlue
            encryptionLabel.text = "Encrypting with Megolm & sharing keys via Olm..."
        }

        MatrixClient.shared.sendMessage(roomId: room.roomId, body: rawText, isEncrypted: room.isEncrypted) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            strongSelf.sendButton.isEnabled = true
            strongSelf.sendButton.alpha = 1.0

            switch result {
            case .success(let eventId):
                strongSelf.markLocalMessage(tempId: tempId, state: .sent, realEventId: eventId)
                MatrixClient.shared.updateLocalMessageEventId(roomId: strongSelf.room.roomId, localTempId: tempId, realEventId: eventId, state: .sent)
                let summary = E2EEManager.shared.deviceTrustSummary()
                strongSelf.encryptionLabel.textColor = strongSelf.room.isEncrypted
                    ? ((summary.contains("err") || summary.contains("fail")) ? Theme.warning : Theme.success)
                    : Theme.textSecondary
                strongSelf.encryptionLabel.text = strongSelf.room.isEncrypted ? summary : "Unencrypted Matrix room"
            case .failure(let err):
                strongSelf.markLocalMessage(tempId: tempId, state: .failed, realEventId: nil, failureReason: err.readableMessage)
                MatrixClient.shared.updateLocalMessageEventId(
                    roomId: strongSelf.room.roomId,
                    localTempId: tempId,
                    realEventId: tempId,
                    state: .failed,
                    failureReason: err.readableMessage
                )
                strongSelf.encryptionLabel.textColor = Theme.danger
                strongSelf.encryptionLabel.text = err.readableMessage
            }
        }
    }

    private func markLocalMessage(tempId: String, state: MessageSendState, realEventId: String?, failureReason: String? = nil) {
        var idx = 0
        while idx < room.messages.count {
            if room.messages[idx].eventId == tempId {
                let old = room.messages[idx]
                room.messages[idx] = MatrixMessage(
                    eventId: realEventId ?? old.eventId,
                    roomId: old.roomId,
                    sender: old.sender,
                    senderDisplayName: old.senderDisplayName,
                    timestampMs: old.timestampMs,
                    body: old.body,
                    isEncrypted: old.isEncrypted,
                    isDecrypted: old.isDecrypted,
                    decryptionError: failureReason ?? old.decryptionError,
                    isOutgoing: old.isOutgoing,
                    sendState: state,
                    rawEvent: old.rawEvent
                )
                break
            }
            idx += 1
        }
        tableView.reloadData()
    }

    private func scrollToBottom(animated: Bool) {
        if room.messages.isEmpty {
            return
        }
        let lastRow = IndexPath(row: room.messages.count - 1, section: 0)
        tableView.scrollToRow(at: lastRow, at: .bottom, animated: animated)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        handleSendTapped()
        return true
    }

    @objc private func handleKeyboardFrame(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let endFrameVal = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue,
              let duration = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else {
            return
        }
        let endFrame = view.convert(endFrameVal.cgRectValue, from: nil)
        let overlap = max(0.0, view.bounds.height - endFrame.origin.y)
        composerBottomConstraint?.constant = -overlap
        UIView.animate(withDuration: duration) {
            self.view.layoutIfNeeded()
        }
        scrollToBottom(animated: false)
    }

    // MARK: - UITableViewDataSource
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return room.messages.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BubbleCell", for: indexPath) as? MessageBubbleCell else {
            return UITableViewCell()
        }
        cell.configure(with: room.messages[indexPath.row])
        return cell
    }
}

private final class MessageBubbleCell: UITableViewCell {
    private let bubbleView = UIView()
    private let senderLabel = UILabel()
    private let bodyLabel = UILabel()
    private let metaLabel = UILabel()
    private var leadingBubbleConstraint: NSLayoutConstraint?
    private var trailingBubbleConstraint: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        setup()
    }

    private func setup() {
        backgroundColor = Theme.surface
        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.layer.cornerRadius = 16.0
        contentView.addSubview(bubbleView)

        senderLabel.translatesAutoresizingMaskIntoConstraints = false
        senderLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
        senderLabel.textColor = Theme.textSecondary
        bubbleView.addSubview(senderLabel)

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = UIFont.systemFont(ofSize: 15.0)
        bodyLabel.numberOfLines = 0
        bubbleView.addSubview(bodyLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = UIFont.systemFont(ofSize: 10.5)
        bubbleView.addSubview(metaLabel)

        let lead = bubbleView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14.0)
        let trail = bubbleView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14.0)
        self.leadingBubbleConstraint = lead
        self.trailingBubbleConstraint = trail

        NSLayoutConstraint.activate([
            bubbleView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5.0),
            bubbleView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5.0),
            bubbleView.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.76),

            senderLabel.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 8.0),
            senderLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            senderLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            bodyLabel.topAnchor.constraint(equalTo: senderLabel.bottomAnchor, constant: 2.0),
            bodyLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            bodyLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            metaLabel.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 3.0),
            metaLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            metaLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),
            metaLabel.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -7.0)
        ])
    }

    func configure(with message: MatrixMessage) {
        let isRTL = TextDirectionHelper.containsArabic(message.body) || SessionStore.shared.isRTLPreferred()
        bodyLabel.text = message.body
        bodyLabel.textAlignment = isRTL ? .right : .left
        senderLabel.textAlignment = isRTL ? .right : .left

        if message.isOutgoing {
            bubbleView.backgroundColor = message.sendState == .failed ? Theme.danger : Theme.messengerBlue
            senderLabel.text = "You"
            senderLabel.textColor = UIColor(white: 1.0, alpha: 0.78)
            bodyLabel.textColor = UIColor.white
            metaLabel.textColor = UIColor(white: 1.0, alpha: 0.8)
            leadingBubbleConstraint?.isActive = false
            trailingBubbleConstraint?.isActive = true
            metaLabel.textAlignment = .right
        } else {
            bubbleView.backgroundColor = Theme.incomingBubble
            senderLabel.text = message.senderDisplayName
            senderLabel.textColor = Theme.textSecondary
            bodyLabel.textColor = message.isDecrypted ? Theme.textPrimary : Theme.warning
            metaLabel.textColor = Theme.textSecondary
            trailingBubbleConstraint?.isActive = false
            leadingBubbleConstraint?.isActive = true
            metaLabel.textAlignment = .left
        }

        var parts = [Theme.formatTime(timestampMs: message.timestampMs)]
        if message.isEncrypted {
            parts.append(message.isDecrypted ? "Encrypted" : "Key Missing")
        }
        if message.isOutgoing {
            switch message.sendState {
            case .sending: parts.append("Sending...")
            case .sent: parts.append("Sent")
            case .failed:
                if let errText = message.decryptionError, !errText.isEmpty {
                    parts.append("Failed: \(errText)")
                } else {
                    parts.append("Failed")
                }
            }
        }
        metaLabel.text = parts.joined(separator: " · ")
    }
}
