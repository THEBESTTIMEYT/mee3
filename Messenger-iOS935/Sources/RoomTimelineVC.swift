import UIKit
import AVFoundation
import AVKit
import CoreMedia
import MobileCoreServices

final class RoomTimelineVC: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, AVAudioRecorderDelegate, AVAudioPlayerDelegate, UIDocumentInteractionControllerDelegate {
    private enum PickerPurpose {
        case attachment
        case wallpaper
    }

    private var room: MatrixRoom
    private let wallpaperImageView = UIImageView()
    private let wallpaperOverlayView = UIView()
    private let tableView = UITableView(frame: .zero, style: .plain)

    // Composer bar is ALWAYS VISIBLE AND ENABLED — including in E2EE rooms!
    // Never gate this behind isReadOnly.
    private let composerBar = UIView()
    private let composerDivider = UIView()
    private let encryptionLabel = UILabel()
    private let attachButton = UIButton(type: .system)
    private let messageField = UITextField()
    private let voiceButton = UIButton(type: .system)
    private let sendButton = UIButton(type: .system)

    private let recordingBar = UIView()
    private let recordingStatusLabel = UILabel()
    private let cancelRecordingButton = UIButton(type: .system)
    private let sendRecordingButton = UIButton(type: .system)

    private var composerBottomConstraint: NSLayoutConstraint?
    private var moreBarButton: UIBarButtonItem?

    private var refreshTimer: Timer?
    private var isSyncing = false

    private var pickerPurpose: PickerPurpose = .attachment
    private var audioRecorder: AVAudioRecorder?
    private var recordingFileURL: URL?
    private var recordingStartTime: Date?
    private var recordingTimer: Timer?

    private var audioPlayer: AVAudioPlayer?
    private var playingEventId: String?
    private var localPreviewImages: [String: UIImage] = [:]
    private var documentController: UIDocumentInteractionController?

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

        let isRTL = SessionStore.shared.isRTLPreferred()
        let retryItem = UIBarButtonItem(
            title: isRTL ? "فك التشفير" : "Decrypt",
            style: .plain,
            target: self,
            action: #selector(handleRetryDecrypt)
        )
        let moreItem = UIBarButtonItem(
            title: isRTL ? "خيارات" : "More",
            style: .plain,
            target: self,
            action: #selector(handleMoreTapped)
        )
        self.moreBarButton = moreItem
        navigationItem.rightBarButtonItems = [moreItem, retryItem]

        setupWallpaper()
        setupTimeline()
        setupComposer()
        applyWallpaper()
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
        applyWallpaper()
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
        stopAudioPlayback()
        cancelActiveRecording(deleteFile: true)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        recordingTimer?.invalidate()
    }

    private func setupWallpaper() {
        wallpaperImageView.translatesAutoresizingMaskIntoConstraints = false
        wallpaperImageView.contentMode = .scaleAspectFill
        wallpaperImageView.clipsToBounds = true
        wallpaperImageView.isHidden = true
        view.addSubview(wallpaperImageView)

        wallpaperOverlayView.translatesAutoresizingMaskIntoConstraints = false
        wallpaperOverlayView.backgroundColor = UIColor(white: 1.0, alpha: 0.18)
        wallpaperOverlayView.isHidden = true
        view.addSubview(wallpaperOverlayView)

        NSLayoutConstraint.activate([
            wallpaperImageView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            wallpaperImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wallpaperImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wallpaperImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            wallpaperOverlayView.topAnchor.constraint(equalTo: wallpaperImageView.topAnchor),
            wallpaperOverlayView.leadingAnchor.constraint(equalTo: wallpaperImageView.leadingAnchor),
            wallpaperOverlayView.trailingAnchor.constraint(equalTo: wallpaperImageView.trailingAnchor),
            wallpaperOverlayView.bottomAnchor.constraint(equalTo: wallpaperImageView.bottomAnchor)
        ])
    }

    private func applyWallpaper() {
        if let data = SessionStore.shared.loadWallpaperData(),
           let img = UIImage(data: data) {
            wallpaperImageView.image = img
            wallpaperImageView.isHidden = false
            wallpaperOverlayView.isHidden = false
            tableView.backgroundColor = UIColor.clear
        } else {
            wallpaperImageView.image = nil
            wallpaperImageView.isHidden = true
            wallpaperOverlayView.isHidden = true
            tableView.backgroundColor = Theme.surface
        }
    }

    private func setupTimeline() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.backgroundColor = Theme.surface
        tableView.estimatedRowHeight = 76.0
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(MessageBubbleCell.self, forCellReuseIdentifier: "BubbleCell")
        view.addSubview(tableView)
    }

    private func setupComposer() {
        let isRTL = SessionStore.shared.isRTLPreferred()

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

        attachButton.translatesAutoresizingMaskIntoConstraints = false
        attachButton.setTitle("+", for: .normal)
        attachButton.setTitleColor(Theme.messengerBlue, for: .normal)
        attachButton.backgroundColor = Theme.incomingBubble
        attachButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 22.0)
        attachButton.layer.cornerRadius = 18.0
        attachButton.addTarget(self, action: #selector(handleAttachTapped), for: .touchUpInside)
        composerBar.addSubview(attachButton)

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
        messageField.placeholder = isRTL ? "اكتب رسالة..." : "Message..."
        messageField.textAlignment = isRTL ? .right : .left
        composerBar.addSubview(messageField)

        voiceButton.translatesAutoresizingMaskIntoConstraints = false
        voiceButton.setTitle("🎤", for: .normal)
        voiceButton.backgroundColor = Theme.incomingBubble
        voiceButton.titleLabel?.font = UIFont.systemFont(ofSize: 17.0)
        voiceButton.layer.cornerRadius = 18.0
        voiceButton.addTarget(self, action: #selector(handleVoiceButtonTapped), for: .touchUpInside)
        composerBar.addSubview(voiceButton)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.isEnabled = true
        sendButton.setTitle(isRTL ? "إرسال" : "Send", for: .normal)
        sendButton.setTitleColor(UIColor.white, for: .normal)
        sendButton.backgroundColor = Theme.messengerBlue
        sendButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 14.5)
        sendButton.layer.cornerRadius = 18.0
        sendButton.addTarget(self, action: #selector(handleSendTapped), for: .touchUpInside)
        composerBar.addSubview(sendButton)

        // Recording overlay bar (shown only while recording a voice message)
        recordingBar.translatesAutoresizingMaskIntoConstraints = false
        recordingBar.backgroundColor = UIColor(red: 254.0 / 255.0, green: 242.0 / 255.0, blue: 242.0 / 255.0, alpha: 1.0)
        recordingBar.layer.cornerRadius = 18.0
        recordingBar.layer.borderColor = Theme.danger.cgColor
        recordingBar.layer.borderWidth = 1.0
        recordingBar.isHidden = true
        composerBar.addSubview(recordingBar)

        cancelRecordingButton.translatesAutoresizingMaskIntoConstraints = false
        cancelRecordingButton.setTitle(isRTL ? "إلغاء" : "Cancel", for: .normal)
        cancelRecordingButton.setTitleColor(Theme.danger, for: .normal)
        cancelRecordingButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        cancelRecordingButton.addTarget(self, action: #selector(handleCancelRecordingTapped), for: .touchUpInside)
        recordingBar.addSubview(cancelRecordingButton)

        recordingStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        recordingStatusLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 14.0, weight: .semibold)
        recordingStatusLabel.textColor = Theme.danger
        recordingStatusLabel.textAlignment = .center
        recordingBar.addSubview(recordingStatusLabel)

        sendRecordingButton.translatesAutoresizingMaskIntoConstraints = false
        sendRecordingButton.setTitle(isRTL ? "إرسال الصوت" : "Send Voice", for: .normal)
        sendRecordingButton.setTitleColor(UIColor.white, for: .normal)
        sendRecordingButton.backgroundColor = Theme.messengerBlue
        sendRecordingButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.0)
        sendRecordingButton.layer.cornerRadius = 14.0
        sendRecordingButton.addTarget(self, action: #selector(handleSendRecordingTapped), for: .touchUpInside)
        recordingBar.addSubview(sendRecordingButton)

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
            encryptionLabel.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 14.0),
            encryptionLabel.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -14.0),

            attachButton.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 10.0),
            attachButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            attachButton.widthAnchor.constraint(equalToConstant: 36.0),
            attachButton.heightAnchor.constraint(equalToConstant: 36.0),

            messageField.topAnchor.constraint(equalTo: encryptionLabel.bottomAnchor, constant: 6.0),
            messageField.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: 6.0),
            messageField.trailingAnchor.constraint(equalTo: voiceButton.leadingAnchor, constant: -6.0),
            messageField.heightAnchor.constraint(equalToConstant: 38.0),
            messageField.bottomAnchor.constraint(equalTo: composerBar.bottomAnchor, constant: -10.0),

            voiceButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -6.0),
            voiceButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            voiceButton.widthAnchor.constraint(equalToConstant: 36.0),
            voiceButton.heightAnchor.constraint(equalToConstant: 36.0),

            sendButton.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -10.0),
            sendButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 64.0),
            sendButton.heightAnchor.constraint(equalToConstant: 36.0),

            recordingBar.topAnchor.constraint(equalTo: messageField.topAnchor),
            recordingBar.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 10.0),
            recordingBar.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -10.0),
            recordingBar.bottomAnchor.constraint(equalTo: messageField.bottomAnchor),

            cancelRecordingButton.leadingAnchor.constraint(equalTo: recordingBar.leadingAnchor, constant: 12.0),
            cancelRecordingButton.centerYAnchor.constraint(equalTo: recordingBar.centerYAnchor),

            sendRecordingButton.trailingAnchor.constraint(equalTo: recordingBar.trailingAnchor, constant: -6.0),
            sendRecordingButton.centerYAnchor.constraint(equalTo: recordingBar.centerYAnchor),
            sendRecordingButton.heightAnchor.constraint(equalToConstant: 28.0),
            sendRecordingButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 86.0),

            recordingStatusLabel.leadingAnchor.constraint(equalTo: cancelRecordingButton.trailingAnchor, constant: 8.0),
            recordingStatusLabel.trailingAnchor.constraint(equalTo: sendRecordingButton.leadingAnchor, constant: -8.0),
            recordingStatusLabel.centerYAnchor.constraint(equalTo: recordingBar.centerYAnchor)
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
            let localOnly = room.messages.filter { msg in
                return msg.eventId.hasPrefix("local_")
            }
            room = updated
            if !localOnly.isEmpty {
                for localMsg in localOnly {
                    let alreadyPresent = room.messages.contains { existing in
                        return existing.eventId == localMsg.eventId ||
                            (existing.isOutgoing &&
                             existing.mediaKind == localMsg.mediaKind &&
                             existing.body == localMsg.body &&
                             abs(existing.timestampMs - localMsg.timestampMs) < 120000)
                    }
                    if !alreadyPresent {
                        room.messages.append(localMsg)
                    }
                }
                let indexed = room.messages.enumerated().map { ($0.offset, $0.element) }
                room.messages = indexed.sorted { lhs, rhs in
                    if lhs.1.timestampMs != rhs.1.timestampMs {
                        return lhs.1.timestampMs < rhs.1.timestampMs
                    }
                    return lhs.0 < rhs.0
                }.map { $0.1 }
            }
            title = room.displayName
            if room.isEncrypted {
                let summary = E2EEManager.shared.deviceTrustSummary()
                let curText = encryptionLabel.text ?? ""
                if !curText.hasPrefix("Encrypting") && !curText.hasPrefix("Uploading") {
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

    @objc private func handleMoreTapped() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let isPinned = SessionStore.shared.isRoomPinned(room.roomId)
        let sheet = UIAlertController(title: room.displayName, message: nil, preferredStyle: .actionSheet)

        sheet.addAction(UIAlertAction(
            title: isPinned
                ? (isRTL ? "إلغاء تثبيت المحادثة" : "Unpin Chat")
                : (isRTL ? "تثبيت المحادثة بالأعلى" : "Pin Chat"),
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            SessionStore.shared.togglePinRoom(strongSelf.room.roomId)
        })

        sheet.addAction(UIAlertAction(
            title: isRTL ? "تغيير صورة الخلفية" : "Choose Chat Wallpaper",
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pickerPurpose = .wallpaper
            strongSelf.presentPhotoLibrary(includeVideo: false, anchorBarItem: strongSelf.moreBarButton, anchorView: nil)
        })

        if SessionStore.shared.loadWallpaperData() != nil {
            sheet.addAction(UIAlertAction(
                title: isRTL ? "إزالة الخلفية" : "Remove Wallpaper",
                style: .destructive
            ) { [weak self] _ in
                SessionStore.shared.clearWallpaper()
                self?.applyWallpaper()
            })
        }

        sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = moreBarButton
        }
        present(sheet, animated: true, completion: nil)
    }

    // MARK: - Text Sending
    @objc private func handleSendTapped() {
        let rawText = (messageField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if rawText.isEmpty {
            return
        }
        messageField.text = ""
        sendButton.isEnabled = false
        sendButton.alpha = 0.6

        let myUserId = MatrixClient.shared.currentSession?.userId ?? "me"
        let nowMs = MatrixClient.shared.currentServerAdjustedTimestampMs()
        let tempId = "local_\(nowMs)_\(Int.random(in: 10...99))"
        let optimistic = MatrixMessage(
            eventId: tempId,
            roomId: room.roomId,
            sender: myUserId,
            senderDisplayName: "You",
            timestampMs: nowMs,
            body: rawText,
            isEncrypted: room.isEncrypted,
            isDecrypted: true,
            decryptionError: nil,
            isOutgoing: true,
            sendState: .sending,
            rawEvent: nil,
            mediaKind: .text,
            mediaUrl: nil,
            mediaMimeType: nil,
            mediaFileInfo: nil,
            mediaDurationMs: 0,
            mediaFileName: nil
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
                strongSelf.restoreEncryptionStatusLabel()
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

    private func restoreEncryptionStatusLabel() {
        let summary = E2EEManager.shared.deviceTrustSummary()
        encryptionLabel.textColor = room.isEncrypted
            ? ((summary.contains("err") || summary.contains("fail")) ? Theme.warning : Theme.success)
            : Theme.textSecondary
        encryptionLabel.text = room.isEncrypted ? summary : "Unencrypted Matrix room"
    }

    private func markLocalMessage(tempId: String, state: MessageSendState, realEventId: String?, failureReason: String? = nil) {
        var idx = 0
        while idx < room.messages.count {
            if room.messages[idx].eventId == tempId {
                let old = room.messages[idx]
                if let newId = realEventId, let cachedThumb = localPreviewImages[tempId] {
                    localPreviewImages[newId] = cachedThumb
                }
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
                    rawEvent: old.rawEvent,
                    mediaKind: old.mediaKind,
                    mediaUrl: old.mediaUrl,
                    mediaMimeType: old.mediaMimeType,
                    mediaFileInfo: old.mediaFileInfo,
                    mediaDurationMs: old.mediaDurationMs,
                    mediaFileName: old.mediaFileName
                )
                break
            }
            idx += 1
        }
        tableView.reloadData()
    }

    // MARK: - Media Attachments (Photo / Video)
    @objc private func handleAttachTapped() {
        view.endEditing(true)
        let isRTL = SessionStore.shared.isRTLPreferred()
        let sheet = UIAlertController(
            title: isRTL ? "إرفاق وسائط" : "Send Media",
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(
            title: isRTL ? "مكتبة الصور والفيديو" : "Photo & Video Library",
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pickerPurpose = .attachment
            strongSelf.presentPhotoLibrary(includeVideo: true, anchorBarItem: nil, anchorView: strongSelf.attachButton)
        })

        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            sheet.addAction(UIAlertAction(
                title: isRTL ? "التقاط صورة أو فيديو بالكاميرا" : "Camera",
                style: .default
            ) { [weak self] _ in
                guard let strongSelf = self else {
                    return
                }
                strongSelf.pickerPurpose = .attachment
                strongSelf.presentCamera()
            })
        }

        sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = attachButton
            popover.sourceRect = attachButton.bounds
        }
        present(sheet, animated: true, completion: nil)
    }

    private func presentPhotoLibrary(includeVideo: Bool, anchorBarItem: UIBarButtonItem?, anchorView: UIView?) {
        guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) else {
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.mediaTypes = includeVideo
            ? [kUTTypeImage as String, kUTTypeMovie as String]
            : [kUTTypeImage as String]
        picker.delegate = self
        picker.modalPresentationStyle = .popover
        if let popover = picker.popoverPresentationController {
            if let item = anchorBarItem {
                popover.barButtonItem = item
            } else if let viewAnchor = anchorView {
                popover.sourceView = viewAnchor
                popover.sourceRect = viewAnchor.bounds
            }
        }
        present(picker, animated: true, completion: nil)
    }

    private func presentCamera() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [kUTTypeImage as String, kUTTypeMovie as String]
        picker.videoQuality = .typeMedium
        picker.delegate = self
        present(picker, animated: true, completion: nil)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true, completion: nil)
    }

    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true, completion: nil)

        if pickerPurpose == .wallpaper {
            if let pickedImg = info[.originalImage] as? UIImage {
                let scaled = resizeImageIfNeeded(pickedImg, maxDimension: 1800.0)
                if let jpegData = scaled.jpegData(compressionQuality: 0.82) {
                    SessionStore.shared.saveWallpaperData(jpegData)
                    applyWallpaper()
                }
            }
            return
        }

        if let mediaType = info[.mediaType] as? String, mediaType == (kUTTypeMovie as String) {
            if let videoURL = info[.mediaURL] as? URL {
                exportAndSendVideo(at: videoURL)
            }
            return
        }

        if let pickedImg = info[.originalImage] as? UIImage {
            let scaled = resizeImageIfNeeded(pickedImg, maxDimension: 1600.0)
            guard let jpegData = scaled.jpegData(compressionQuality: 0.78) else {
                return
            }
            uploadAndSendMedia(
                data: jpegData,
                kind: .image,
                msgtype: "m.image",
                mimeType: "image/jpeg",
                fileName: "photo.jpg",
                durationMs: 0,
                previewImage: scaled,
                infoDict: [
                    "mimetype": "image/jpeg",
                    "size": jpegData.count,
                    "w": Int(scaled.size.width),
                    "h": Int(scaled.size.height)
                ],
                extraContent: nil
            )
        }
    }

    private func resizeImageIfNeeded(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        if longest <= maxDimension || longest <= 0 {
            return image
        }
        let scale = maxDimension / longest
        let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        UIGraphicsBeginImageContextWithOptions(targetSize, false, 1.0)
        image.draw(in: CGRect(origin: .zero, size: targetSize))
        let scaled = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return scaled ?? image
    }

    private func exportAndSendVideo(at sourceURL: URL) {
        let asset = AVURLAsset(url: sourceURL)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let durationMs = durationSec.isFinite && durationSec > 0 ? Int(durationSec * 1000.0) : 0

        let outURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vid_\(Int64(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: outURL)

        let isRTL = SessionStore.shared.isRTLPreferred()
        encryptionLabel.textColor = Theme.messengerBlue
        encryptionLabel.text = isRTL ? "Uploading video: Preparing..." : "Uploading video: Preparing..."

        if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) {
            exporter.outputURL = outURL
            exporter.outputFileType = .mp4
            exporter.shouldOptimizeForNetworkUse = true
            exporter.exportAsynchronously { [weak self] in
                DispatchQueue.main.async {
                    guard let strongSelf = self else {
                        return
                    }
                    let finalURL = (exporter.status == .completed) ? outURL : sourceURL
                    if let videoData = try? Data(contentsOf: finalURL) {
                        strongSelf.uploadAndSendMedia(
                            data: videoData,
                            kind: .video,
                            msgtype: "m.video",
                            mimeType: "video/mp4",
                            fileName: "video.mp4",
                            durationMs: durationMs,
                            previewImage: nil,
                            infoDict: [
                                "mimetype": "video/mp4",
                                "size": videoData.count,
                                "duration": durationMs
                            ],
                            extraContent: nil
                        )
                    } else {
                        strongSelf.restoreEncryptionStatusLabel()
                    }
                    try? FileManager.default.removeItem(at: outURL)
                }
            }
        } else if let rawVideo = try? Data(contentsOf: sourceURL) {
            uploadAndSendMedia(
                data: rawVideo,
                kind: .video,
                msgtype: "m.video",
                mimeType: "video/mp4",
                fileName: "video.mp4",
                durationMs: durationMs,
                previewImage: nil,
                infoDict: [
                    "mimetype": "video/mp4",
                    "size": rawVideo.count,
                    "duration": durationMs
                ],
                extraContent: nil
            )
        }
    }

    // MARK: - Voice Recording (AVAudioRecorder)
    @objc private func handleVoiceButtonTapped() {
        view.endEditing(true)
        stopAudioPlayback()
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let strongSelf = self else {
                    return
                }
                if !granted {
                    let isRTL = SessionStore.shared.isRTLPreferred()
                    let alert = UIAlertController(
                        title: isRTL ? "إذن الميكروفون مطلوب" : "Microphone Permission Needed",
                        message: isRTL ? "اسمح للتطبيق بالوصول للميكروفون من الإعدادات لتسجيل الرسائل الصوتية." : "Please enable Microphone access in Settings to send voice notes.",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                    strongSelf.present(alert, animated: true, completion: nil)
                    return
                }
                strongSelf.startVoiceRecording()
            }
        }
    }

    private func startVoiceRecording() {
        cancelActiveRecording(deleteFile: true)
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, withOptions: .defaultToSpeaker)
            try audioSession.setActive(true)

            let fileURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("voice_\(Int64(Date().timeIntervalSince1970)).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 22050.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
            ]
            let recorder = try AVAudioRecorder(url: fileURL, settings: settings)
            recorder.delegate = self
            recorder.prepareToRecord()
            if recorder.record() {
                self.audioRecorder = recorder
                self.recordingFileURL = fileURL
                self.recordingStartTime = Date()
                self.recordingBar.isHidden = false
                updateRecordingTimerLabel()
                recordingTimer = Timer.scheduledTimer(
                    timeInterval: 0.5,
                    target: self,
                    selector: #selector(updateRecordingTimerLabel),
                    userInfo: nil,
                    repeats: true
                )
            }
        } catch {
            restoreEncryptionStatusLabel()
        }
    }

    @objc private func updateRecordingTimerLabel() {
        let elapsed = Int(Date().timeIntervalSince(recordingStartTime ?? Date()))
        let mins = elapsed / 60
        let secs = elapsed % 60
        let isRTL = SessionStore.shared.isRTLPreferred()
        recordingStatusLabel.text = isRTL
            ? String(format: "● %d:%02d تسجيل صوتي", mins, secs)
            : String(format: "● %d:%02d Recording", mins, secs)
    }

    @objc private func handleCancelRecordingTapped() {
        cancelActiveRecording(deleteFile: true)
    }

    @objc private func handleSendRecordingTapped() {
        guard let fileURL = recordingFileURL,
              let start = recordingStartTime else {
            cancelActiveRecording(deleteFile: true)
            return
        }
        let durationMs = max(500, Int(Date().timeIntervalSince(start) * 1000.0))
        cancelActiveRecording(deleteFile: false)

        guard let audioData = try? Data(contentsOf: fileURL), !audioData.isEmpty else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        try? FileManager.default.removeItem(at: fileURL)

        uploadAndSendMedia(
            data: audioData,
            kind: .audio,
            msgtype: "m.audio",
            mimeType: "audio/mp4",
            fileName: "voice-message.m4a",
            durationMs: durationMs,
            previewImage: nil,
            infoDict: [
                "mimetype": "audio/mp4",
                "size": audioData.count,
                "duration": durationMs
            ],
            extraContent: ["org.matrix.msc3245.voice": [String: Any]()]
        )
    }

    private func cancelActiveRecording(deleteFile: Bool) {
        recordingTimer?.invalidate()
        recordingTimer = nil
        audioRecorder?.stop()
        audioRecorder = nil
        recordingBar.isHidden = true
        if deleteFile, let url = recordingFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if deleteFile {
            recordingFileURL = nil
        }
        recordingStartTime = nil
    }

    private func uploadAndSendMedia(
        data: Data,
        kind: MessageMediaKind,
        msgtype: String,
        mimeType: String,
        fileName: String,
        durationMs: Int,
        previewImage: UIImage?,
        infoDict: [String: Any],
        extraContent: [String: Any]?
    ) {
        let myUserId = MatrixClient.shared.currentSession?.userId ?? "me"
        let nowMs = MatrixClient.shared.currentServerAdjustedTimestampMs()
        let tempId = "local_\(nowMs)_\(Int.random(in: 10...99))"
        if let thumb = previewImage {
            localPreviewImages[tempId] = thumb
        }

        let displayBody: String
        switch kind {
        case .image: displayBody = "📷 Photo"
        case .video: displayBody = "🎬 Video"
        case .audio: displayBody = "🎤 Voice message"
        case .file: displayBody = "📎 \(fileName)"
        case .text: displayBody = fileName
        }

        let optimistic = MatrixMessage(
            eventId: tempId,
            roomId: room.roomId,
            sender: myUserId,
            senderDisplayName: "You",
            timestampMs: nowMs,
            body: displayBody,
            isEncrypted: room.isEncrypted,
            isDecrypted: true,
            decryptionError: nil,
            isOutgoing: true,
            sendState: .sending,
            rawEvent: nil,
            mediaKind: kind,
            mediaUrl: nil,
            mediaMimeType: mimeType,
            mediaFileInfo: nil,
            mediaDurationMs: durationMs,
            mediaFileName: fileName
        )
        room.messages.append(optimistic)
        MatrixClient.shared.appendLocalMessage(optimistic)
        tableView.reloadData()
        scrollToBottom(animated: true)

        encryptionLabel.textColor = Theme.messengerBlue
        encryptionLabel.text = room.isEncrypted
            ? "Encrypting & uploading attachment..."
            : "Uploading attachment..."

        MatrixClient.shared.uploadMediaData(
            data,
            mimeType: mimeType,
            fileName: fileName,
            isEncrypted: room.isEncrypted
        ) { [weak self] uploadResult in
            guard let strongSelf = self else {
                return
            }
            switch uploadResult {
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
            case .success(let uploaded):
                MatrixClient.shared.sendMediaMessage(
                    roomId: strongSelf.room.roomId,
                    msgtype: msgtype,
                    body: fileName,
                    mxcUrl: uploaded.mxcUrl,
                    encryptedFile: uploaded.encryptedFile,
                    info: infoDict,
                    isEncrypted: strongSelf.room.isEncrypted,
                    extraContent: extraContent
                ) { [weak self] sendResult in
                    guard let innerSelf = self else {
                        return
                    }
                    switch sendResult {
                    case .success(let eventId):
                        innerSelf.markLocalMessage(tempId: tempId, state: .sent, realEventId: eventId)
                        MatrixClient.shared.updateLocalMessageEventId(
                            roomId: innerSelf.room.roomId,
                            localTempId: tempId,
                            realEventId: eventId,
                            state: .sent
                        )
                        innerSelf.restoreEncryptionStatusLabel()
                    case .failure(let err):
                        innerSelf.markLocalMessage(tempId: tempId, state: .failed, realEventId: nil, failureReason: err.readableMessage)
                        MatrixClient.shared.updateLocalMessageEventId(
                            roomId: innerSelf.room.roomId,
                            localTempId: tempId,
                            realEventId: tempId,
                            state: .failed,
                            failureReason: err.readableMessage
                        )
                        innerSelf.encryptionLabel.textColor = Theme.danger
                        innerSelf.encryptionLabel.text = err.readableMessage
                    }
                }
            }
        }
    }

    // MARK: - Playing / Viewing Received Media
    private func handleMediaTapped(for message: MatrixMessage) {
        if message.mediaKind == .image, let localThumb = localPreviewImages[message.eventId] {
            let viewer = ImagePreviewVC(image: localThumb, titleText: room.displayName)
            let nav = UINavigationController(rootViewController: viewer)
            present(nav, animated: true, completion: nil)
            return
        }

        if message.mediaKind == .audio && playingEventId == message.eventId {
            stopAudioPlayback()
            return
        }

        guard let mxcUrl = message.mediaUrl, !mxcUrl.isEmpty else {
            return
        }

        let isRTL = SessionStore.shared.isRTLPreferred()
        encryptionLabel.textColor = Theme.messengerBlue
        encryptionLabel.text = isRTL ? "Uploading/Loading..." : "Downloading & decrypting media..."

        MatrixClient.shared.downloadAndDecryptMedia(
            mxcUrl: mxcUrl,
            encryptedFileInfo: message.mediaFileInfo
        ) { [weak self] data in
            guard let strongSelf = self else {
                return
            }
            strongSelf.restoreEncryptionStatusLabel()
            guard let mediaBytes = data, !mediaBytes.isEmpty else {
                let alert = UIAlertController(
                    title: isRTL ? "تعذر تحميل الوسائط" : "Media Unavailable",
                    message: isRTL ? "تعذر تنزيل الملف أو فك تشفيره." : "Could not download or decrypt this attachment.",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                strongSelf.present(alert, animated: true, completion: nil)
                return
            }

            switch message.mediaKind {
            case .image:
                if let img = UIImage(data: mediaBytes) {
                    let viewer = ImagePreviewVC(image: img, titleText: strongSelf.room.displayName)
                    let nav = UINavigationController(rootViewController: viewer)
                    strongSelf.present(nav, animated: true, completion: nil)
                }
            case .video:
                strongSelf.playVideoData(mediaBytes, eventId: message.eventId)
            case .audio:
                strongSelf.playAudioData(mediaBytes, eventId: message.eventId)
            case .file:
                strongSelf.openDocumentData(mediaBytes, fileName: message.mediaFileName ?? "attachment.bin")
            case .text:
                break
            }
        }
    }

    private func playVideoData(_ data: Data, eventId: String) {
        let safeId = eventId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        let videoURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("play_\(safeId).mp4")
        do {
            try data.write(to: videoURL, options: .atomic)
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            try? AVAudioSession.sharedInstance().setActive(true)
            let player = AVPlayer(url: videoURL)
            let playerVC = AVPlayerViewController()
            playerVC.player = player
            present(playerVC, animated: true) {
                player.play()
            }
        } catch {
            return
        }
    }

    private func playAudioData(_ data: Data, eventId: String) {
        stopAudioPlayback()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            if player.play() {
                self.audioPlayer = player
                self.playingEventId = eventId
                tableView.reloadData()
            }
        } catch {
            playingEventId = nil
        }
    }

    private func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        if playingEventId != nil {
            playingEventId = nil
            tableView.reloadData()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playingEventId = nil
        audioPlayer = nil
        tableView.reloadData()
    }

    private func openDocumentData(_ data: Data, fileName: String) {
        let sanitized = fileName.replacingOccurrences(of: "/", with: "_")
        let fileURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(sanitized)
        do {
            try data.write(to: fileURL, options: .atomic)
            let controller = UIDocumentInteractionController(url: fileURL)
            controller.delegate = self
            self.documentController = controller
            if !controller.presentPreview(animated: true) {
                controller.presentOptionsMenu(from: view.bounds, in: view, animated: true)
            }
        } catch {
            return
        }
    }

    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        return self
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
        let msg = room.messages[indexPath.row]
        let isPlayingAudio = (playingEventId == msg.eventId)
        let localImage = localPreviewImages[msg.eventId]
        cell.configure(with: msg, localImage: localImage, isPlayingAudio: isPlayingAudio)
        cell.onMediaTap = { [weak self] in
            self?.handleMediaTapped(for: msg)
        }
        return cell
    }
}

private final class ImagePreviewVC: UIViewController, UIScrollViewDelegate {
    private let previewImage: UIImage
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()

    init(image: UIImage, titleText: String) {
        self.previewImage = image
        super.init(nibName: nil, bundle: nil)
        self.title = titleText
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black
        let isRTL = SessionStore.shared.isRTLPreferred()

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: isRTL ? "إغلاق" : "Close",
            style: .done,
            target: self,
            action: #selector(handleClose)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: isRTL ? "حفظ" : "Save",
            style: .plain,
            target: self,
            action: #selector(handleSavePhoto)
        )

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        view.addSubview(scrollView)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = previewImage
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomLayoutGuide.topAnchor),

            imageView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.heightAnchor)
        ])
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        return imageView
    }

    @objc private func handleClose() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func handleSavePhoto() {
        UIImageWriteToSavedPhotosAlbum(previewImage, nil, nil, nil)
        let isRTL = SessionStore.shared.isRTLPreferred()
        let alert = UIAlertController(
            title: isRTL ? "تم الحفظ" : "Saved",
            message: isRTL ? "تم حفظ الصورة في ألبوم الكاميرا." : "Image saved to your Photo Library.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
        present(alert, animated: true, completion: nil)
    }
}

private final class MessageBubbleCell: UITableViewCell {
    private let bubbleView = UIView()
    private let senderLabel = UILabel()
    private let mediaImageView = UIImageView()
    private let mediaCardButton = UIButton(type: .system)
    private let bodyLabel = UILabel()
    private let metaLabel = UILabel()

    private var leadingBubbleConstraint: NSLayoutConstraint?
    private var trailingBubbleConstraint: NSLayoutConstraint?
    private var mediaImageHeightConstraint: NSLayoutConstraint?
    private var mediaImageWidthConstraint: NSLayoutConstraint?
    private var mediaCardHeightConstraint: NSLayoutConstraint?
    private var mediaCardWidthConstraint: NSLayoutConstraint?
    private var currentEventId: String?

    var onMediaTap: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        setup()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentEventId = nil
        mediaImageView.image = nil
        mediaImageView.isHidden = true
        mediaCardButton.isHidden = true
        onMediaTap = nil
    }

    private func setup() {
        backgroundColor = UIColor.clear
        contentView.backgroundColor = UIColor.clear

        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.layer.cornerRadius = 16.0
        contentView.addSubview(bubbleView)

        senderLabel.translatesAutoresizingMaskIntoConstraints = false
        senderLabel.font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)
        senderLabel.textColor = Theme.textSecondary
        bubbleView.addSubview(senderLabel)

        mediaImageView.translatesAutoresizingMaskIntoConstraints = false
        mediaImageView.contentMode = .scaleAspectFill
        mediaImageView.clipsToBounds = true
        mediaImageView.layer.cornerRadius = 10.0
        mediaImageView.backgroundColor = UIColor(white: 0.9, alpha: 0.5)
        mediaImageView.isUserInteractionEnabled = true
        mediaImageView.isHidden = true
        let tapImg = UITapGestureRecognizer(target: self, action: #selector(handleMediaTapAction))
        mediaImageView.addGestureRecognizer(tapImg)
        bubbleView.addSubview(mediaImageView)

        mediaCardButton.translatesAutoresizingMaskIntoConstraints = false
        mediaCardButton.layer.cornerRadius = 10.0
        mediaCardButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
        mediaCardButton.titleLabel?.lineBreakMode = .byTruncatingTail
        mediaCardButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        mediaCardButton.isHidden = true
        mediaCardButton.addTarget(self, action: #selector(handleMediaTapAction), for: .touchUpInside)
        bubbleView.addSubview(mediaCardButton)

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

        let imgH = mediaImageView.heightAnchor.constraint(equalToConstant: 0.0)
        imgH.priority = UILayoutPriority(750)
        let imgW = mediaImageView.widthAnchor.constraint(equalToConstant: 220.0)
        imgW.priority = UILayoutPriority(750)
        self.mediaImageHeightConstraint = imgH
        self.mediaImageWidthConstraint = imgW

        let cardH = mediaCardButton.heightAnchor.constraint(equalToConstant: 0.0)
        cardH.priority = UILayoutPriority(750)
        let cardW = mediaCardButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 0.0)
        self.mediaCardHeightConstraint = cardH
        self.mediaCardWidthConstraint = cardW

        NSLayoutConstraint.activate([
            bubbleView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5.0),
            bubbleView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5.0),
            bubbleView.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.78),

            senderLabel.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 8.0),
            senderLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            senderLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            mediaImageView.topAnchor.constraint(equalTo: senderLabel.bottomAnchor, constant: 4.0),
            mediaImageView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 10.0),
            mediaImageView.trailingAnchor.constraint(lessThanOrEqualTo: bubbleView.trailingAnchor, constant: -10.0),
            imgH,
            imgW,

            mediaCardButton.topAnchor.constraint(equalTo: mediaImageView.bottomAnchor, constant: 2.0),
            mediaCardButton.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 10.0),
            mediaCardButton.trailingAnchor.constraint(lessThanOrEqualTo: bubbleView.trailingAnchor, constant: -10.0),
            cardH,
            cardW,

            bodyLabel.topAnchor.constraint(equalTo: mediaCardButton.bottomAnchor, constant: 2.0),
            bodyLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            bodyLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            metaLabel.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 3.0),
            metaLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            metaLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),
            metaLabel.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -7.0)
        ])
    }

    @objc private func handleMediaTapAction() {
        onMediaTap?()
    }

    func configure(with message: MatrixMessage, localImage: UIImage? = nil, isPlayingAudio: Bool = false) {
        currentEventId = message.eventId
        let isRTLPref = SessionStore.shared.isRTLPreferred()
        let isRTL = TextDirectionHelper.containsArabic(message.body) || isRTLPref

        mediaImageView.isHidden = true
        mediaImageView.image = nil
        mediaImageHeightConstraint?.constant = 0.0
        mediaImageWidthConstraint?.constant = 0.0
        mediaCardButton.isHidden = true
        mediaCardHeightConstraint?.constant = 0.0
        mediaCardWidthConstraint?.constant = 0.0

        var shownBody = message.body
        if message.mediaKind == .image && message.isDecrypted {
            mediaImageView.isHidden = false
            mediaImageHeightConstraint?.constant = 172.0
            mediaImageWidthConstraint?.constant = 220.0
            if shownBody == "📷 Photo" || shownBody.hasSuffix(".jpg") || shownBody.hasSuffix(".png") || shownBody.hasSuffix(".jpeg") {
                shownBody = ""
            }
            if let localImg = localImage {
                mediaImageView.image = localImg
            } else if let mxc = message.mediaUrl, !mxc.isEmpty {
                let capturedId = message.eventId
                MatrixClient.shared.downloadAndDecryptMedia(
                    mxcUrl: mxc,
                    encryptedFileInfo: message.mediaFileInfo
                ) { [weak self] data in
                    guard let strongSelf = self, strongSelf.currentEventId == capturedId else {
                        return
                    }
                    if let imgBytes = data, let decoded = UIImage(data: imgBytes) {
                        strongSelf.mediaImageView.image = decoded
                    }
                }
            }
        } else if (message.mediaKind == .video || message.mediaKind == .audio || message.mediaKind == .file) && message.isDecrypted {
            mediaCardButton.isHidden = false
            mediaCardHeightConstraint?.constant = 42.0
            mediaCardWidthConstraint?.constant = 200.0
            shownBody = ""

            let durSec = message.mediaDurationMs > 0 ? max(1, message.mediaDurationMs / 1000) : 0
            let durLabel = durSec > 0 ? String(format: " (%d:%02d)", durSec / 60, durSec % 60) : ""

            let cardTitle: String
            switch message.mediaKind {
            case .video:
                cardTitle = isRTLPref ? "▶ تشغيل الفيديو\(durLabel)" : "▶ Play Video\(durLabel)"
            case .audio:
                if isPlayingAudio {
                    cardTitle = isRTLPref ? "⏸ إيقاف الصوت\(durLabel)" : "⏸ Pause Voice\(durLabel)"
                } else {
                    cardTitle = isRTLPref ? "▶ رسالة صوتية\(durLabel)" : "▶ Voice Note\(durLabel)"
                }
            case .file:
                cardTitle = "📎 \(message.mediaFileName ?? (isRTLPref ? "فتح الملف" : "Open File"))"
            default:
                cardTitle = message.body
            }
            mediaCardButton.setTitle(cardTitle, for: .normal)
        }

        bodyLabel.text = shownBody
        bodyLabel.isHidden = shownBody.isEmpty
        bodyLabel.textAlignment = isRTL ? .right : .left
        senderLabel.textAlignment = isRTL ? .right : .left

        if message.isOutgoing {
            bubbleView.backgroundColor = message.sendState == .failed ? Theme.danger : Theme.messengerBlue
            senderLabel.text = "You"
            senderLabel.textColor = UIColor(white: 1.0, alpha: 0.78)
            bodyLabel.textColor = UIColor.white
            metaLabel.textColor = UIColor(white: 1.0, alpha: 0.8)
            mediaCardButton.backgroundColor = UIColor(white: 1.0, alpha: 0.2)
            mediaCardButton.setTitleColor(UIColor.white, for: .normal)
            leadingBubbleConstraint?.isActive = false
            trailingBubbleConstraint?.isActive = true
            metaLabel.textAlignment = .right
        } else {
            bubbleView.backgroundColor = Theme.incomingBubble
            senderLabel.text = message.senderDisplayName
            senderLabel.textColor = Theme.textSecondary
            bodyLabel.textColor = message.isDecrypted ? Theme.textPrimary : Theme.warning
            metaLabel.textColor = Theme.textSecondary
            mediaCardButton.backgroundColor = UIColor(white: 0.0, alpha: 0.06)
            mediaCardButton.setTitleColor(Theme.messengerBlue, for: .normal)
            trailingBubbleConstraint?.isActive = false
            leadingBubbleConstraint?.isActive = true
            metaLabel.textAlignment = .left
        }

        var parts = [Theme.formatTime(timestampMs: message.timestampMs, includeTimeForOlder: true)]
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
