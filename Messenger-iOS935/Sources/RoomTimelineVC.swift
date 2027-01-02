import UIKit
import AVFoundation
import AVKit
import CoreMedia
import ImageIO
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
    private let emptyPlaceholderLabel = UILabel()

    // Title view (Avatar + Name like classic Messenger iPad)
    private let titleContainerView = UIView()
    private let titleAvatarBg = UIView()
    private let titleAvatarInitials = UILabel()
    private let titleAvatarImageView = UIImageView()
    private let titleNameLabel = UILabel()
    private let titleSubtitleLabel = UILabel()

    // Composer bar is ALWAYS VISIBLE AND ENABLED — including in E2EE rooms!
    // Never gate this behind isReadOnly.
    private let composerBar = UIView()
    private let composerDivider = UIView()
    private let encryptionLabel = UILabel()
    private let attachButton = UIButton(type: .system)
    private let cameraQuickButton = UIButton(type: .system)
    private let voiceButton = UIButton(type: .system)
    private let messageField = UITextField()
    private let sendButton = UIButton(type: .system)

    private let recordingBar = UIView()
    private let recordingStatusLabel = UILabel()
    private let cancelRecordingButton = UIButton(type: .system)
    private let sendRecordingButton = UIButton(type: .system)

    private var composerBottomConstraint: NSLayoutConstraint?
    private var moreBarButton: UIBarButtonItem?

    private var refreshTimer: Timer?
    private var isSyncing = false
    private var lastRenderSignature = ""

    private var pickerPurpose: PickerPurpose = .attachment
    private var audioRecorder: AVAudioRecorder?
    private var recordingFileURL: URL?
    private var recordingStartTime: Date?
    private var recordingTimer: Timer?

    private var audioPlayer: AVAudioPlayer?
    private var avFallbackPlayer: AVPlayer?
    private var playingEventId: String?
    private var localPreviewImages: [String: UIImage] = [:]
    private var attemptedVideoThumbIds = Set<String>()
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

        let isRTL = SessionStore.shared.isRTLPreferred()
        let moreItem = UIBarButtonItem(
            title: isRTL ? "خيارات" : "More",
            style: .plain,
            target: self,
            action: #selector(handleMoreTapped)
        )
        self.moreBarButton = moreItem

        let videoItem: UIBarButtonItem
        if let videoImg = Theme.videoIconImage() {
            videoItem = UIBarButtonItem(image: videoImg, style: .plain, target: self, action: #selector(handleVideoCallTapped))
        } else {
            videoItem = UIBarButtonItem(title: isRTL ? "فيديو" : "Video", style: .plain, target: self, action: #selector(handleVideoCallTapped))
        }

        let audioItem: UIBarButtonItem
        if let callImg = Theme.callIconImage() {
            audioItem = UIBarButtonItem(image: callImg, style: .plain, target: self, action: #selector(handleVoiceCallTapped))
        } else {
            audioItem = UIBarButtonItem(title: isRTL ? "اتصال" : "Call", style: .plain, target: self, action: #selector(handleVoiceCallTapped))
        }

        videoItem.isEnabled = !room.roomId.isEmpty
        audioItem.isEnabled = !room.roomId.isEmpty
        navigationItem.rightBarButtonItems = [moreItem, videoItem, audioItem]
        if let split = splitViewController {
            navigationItem.leftBarButtonItem = split.displayModeButtonItem
            navigationItem.leftItemsSupplementBackButton = true
        }

        setupNavigationTitleView()
        setupWallpaper()
        setupTimeline()
        setupComposer()
        applyThemeAndWallpaper()
        scrollToBottom(animated: false)
        if !room.roomId.isEmpty {
            loadRoomDetailsAndHistory()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        Theme.applyNavBarStyle(navigationController?.navigationBar)
        applyThemeAndWallpaper()
        updateNavigationTitleContent()
        if !room.roomId.isEmpty {
            refreshFromCache()
            pollSyncAndRefresh()
            startPolling()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPolling()
        stopAudioPlayback()
        cancelActiveRecording(deleteFile: true)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        recordingTimer?.invalidate()
        refreshTimer?.invalidate()
    }

    private func startPolling() {
        refreshTimer?.invalidate()
        guard !room.roomId.isEmpty else {
            return
        }
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 6.0,
            target: self,
            selector: #selector(pollSyncAndRefresh),
            userInfo: nil,
            repeats: true
        )
    }

    private func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    @objc private func handleEnterBackground() {
        stopPolling()
        stopAudioPlayback()
        cancelActiveRecording(deleteFile: true)
        localPreviewImages.removeAll()
        attemptedVideoThumbIds.removeAll()
    }

    @objc private func handleEnterForeground() {
        if isViewLoaded && view.window != nil && !room.roomId.isEmpty {
            refreshFromCache()
            pollSyncAndRefresh()
            startPolling()
        }
    }

    @objc private func handleMemoryWarning() {
        localPreviewImages.removeAll()
        MatrixClient.shared.trimMemoryCaches(aggressive: true)
        tableView.reloadData()
    }

    private func setupNavigationTitleView() {
        titleContainerView.frame = CGRect(x: 0, y: 0, width: 220, height: 36)

        titleAvatarBg.frame = CGRect(x: 0, y: 3, width: 30, height: 30)
        titleAvatarBg.layer.cornerRadius = 15.0
        titleAvatarBg.layer.masksToBounds = true
        titleContainerView.addSubview(titleAvatarBg)

        titleAvatarInitials.frame = titleAvatarBg.bounds
        titleAvatarInitials.font = UIFont.boldSystemFont(ofSize: 12.0)
        titleAvatarInitials.textColor = UIColor.white
        titleAvatarInitials.textAlignment = .center
        titleAvatarBg.addSubview(titleAvatarInitials)

        titleAvatarImageView.frame = titleAvatarBg.bounds
        titleAvatarImageView.contentMode = .scaleAspectFill
        titleAvatarImageView.clipsToBounds = true
        titleAvatarImageView.isHidden = true
        titleAvatarBg.addSubview(titleAvatarImageView)

        titleNameLabel.frame = CGRect(x: 38, y: 1, width: 180, height: 19)
        titleNameLabel.font = UIFont.boldSystemFont(ofSize: 15.5)
        titleContainerView.addSubview(titleNameLabel)

        titleSubtitleLabel.frame = CGRect(x: 38, y: 20, width: 180, height: 14)
        titleSubtitleLabel.font = UIFont.systemFont(ofSize: 11.0)
        titleContainerView.addSubview(titleSubtitleLabel)

        navigationItem.titleView = titleContainerView
        updateNavigationTitleContent()
    }

    private func updateNavigationTitleContent() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        if room.roomId.isEmpty {
            titleAvatarBg.isHidden = true
            titleNameLabel.frame = CGRect(x: 0, y: 8, width: 220, height: 20)
            titleNameLabel.textAlignment = .center
            titleNameLabel.text = isRTL ? "اختر محادثة" : "Select a Chat"
            titleSubtitleLabel.text = ""
            titleNameLabel.textColor = Theme.textPrimary
            return
        }

        titleAvatarBg.isHidden = false
        titleNameLabel.frame = CGRect(x: 38, y: 1, width: 180, height: 19)
        titleNameLabel.textAlignment = .left
        titleNameLabel.text = room.displayName
        titleNameLabel.textColor = Theme.textPrimary
        titleSubtitleLabel.textColor = Theme.textSecondary

        var subParts = [String]()
        if let bridge = room.bridgeLabel {
            subParts.append(bridge)
        }
        if room.isEncrypted {
            subParts.append(isRTL ? "مشفر E2EE" : "Encrypted E2EE")
        }
        titleSubtitleLabel.text = subParts.joined(separator: " · ")

        titleAvatarBg.backgroundColor = Theme.avatarColor(for: room.roomId)
        titleAvatarInitials.text = Theme.initials(for: room.displayName)
        if let mxc = room.avatarMxcUrl, !mxc.isEmpty {
            let capturedRoomId = room.roomId
            MatrixClient.shared.downloadAvatar(mxcUrl: mxc) { [weak self] data in
                guard let strongSelf = self, strongSelf.room.roomId == capturedRoomId else {
                    return
                }
                if let imgBytes = data, let img = UIImage(data: imgBytes) {
                    strongSelf.titleAvatarImageView.image = img
                    strongSelf.titleAvatarImageView.isHidden = false
                }
            }
        } else {
            titleAvatarImageView.image = nil
            titleAvatarImageView.isHidden = true
        }
    }

    private func setupWallpaper() {
        wallpaperImageView.translatesAutoresizingMaskIntoConstraints = false
        wallpaperImageView.contentMode = .scaleAspectFill
        wallpaperImageView.clipsToBounds = true
        wallpaperImageView.isHidden = true
        view.addSubview(wallpaperImageView)

        wallpaperOverlayView.translatesAutoresizingMaskIntoConstraints = false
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

    private func applyThemeAndWallpaper() {
        view.backgroundColor = Theme.surface
        composerBar.backgroundColor = Theme.surface
        composerDivider.backgroundColor = Theme.border
        messageField.backgroundColor = Theme.incomingBubble
        messageField.textColor = Theme.textPrimary
        attachButton.backgroundColor = Theme.incomingBubble
        attachButton.setTitleColor(Theme.messengerBlue, for: .normal)
        cameraQuickButton.backgroundColor = Theme.incomingBubble
        cameraQuickButton.setTitleColor(Theme.messengerBlue, for: .normal)
        voiceButton.backgroundColor = Theme.incomingBubble
        updateSendButtonAppearance()

        let showE2EE = SessionStore.shared.showDetailedE2EEFooter()
        encryptionLabel.isHidden = !showE2EE

        if let data = SessionStore.shared.loadWallpaperData(),
           let img = UIImage(data: data) {
            wallpaperImageView.image = img
            wallpaperImageView.isHidden = false
            wallpaperOverlayView.backgroundColor = Theme.isDarkMode
                ? UIColor(white: 0.0, alpha: 0.42)
                : UIColor(white: 1.0, alpha: 0.14)
            wallpaperOverlayView.isHidden = false
            tableView.backgroundColor = UIColor.clear
        } else {
            wallpaperImageView.image = nil
            wallpaperImageView.isHidden = true
            wallpaperOverlayView.isHidden = true
            tableView.backgroundColor = Theme.surface
        }

        let isRTL = SessionStore.shared.isRTLPreferred()
        emptyPlaceholderLabel.isHidden = !room.roomId.isEmpty
        emptyPlaceholderLabel.textColor = Theme.textSecondary
        emptyPlaceholderLabel.text = isRTL
            ? "اختر محادثة من القائمة لبدء المراسلة"
            : "Choose a conversation from the left list to start messaging"
    }

    private func setupTimeline() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.backgroundColor = Theme.surface
        tableView.estimatedRowHeight = 82.0
        tableView.rowHeight = UITableView.automaticDimension
        tableView.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        tableView.register(MessageBubbleCell.self, forCellReuseIdentifier: "BubbleCell")
        view.addSubview(tableView)

        emptyPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyPlaceholderLabel.font = UIFont.systemFont(ofSize: 16.0, weight: .medium)
        emptyPlaceholderLabel.textAlignment = .center
        emptyPlaceholderLabel.numberOfLines = 0
        emptyPlaceholderLabel.isHidden = true
        view.addSubview(emptyPlaceholderLabel)

        NSLayoutConstraint.activate([
            emptyPlaceholderLabel.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyPlaceholderLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyPlaceholderLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320.0)
        ])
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
        encryptionLabel.font = UIFont.systemFont(ofSize: 10.5)
        encryptionLabel.numberOfLines = 1
        encryptionLabel.textColor = room.isEncrypted ? Theme.success : Theme.textSecondary
        encryptionLabel.text = room.isEncrypted
            ? E2EEManager.shared.deviceTrustSummary()
            : "Unencrypted Matrix room"
        composerBar.addSubview(encryptionLabel)

        attachButton.translatesAutoresizingMaskIntoConstraints = false
        attachButton.setTitle("+", for: .normal)
        attachButton.setTitleColor(Theme.messengerBlue, for: .normal)
        attachButton.backgroundColor = Theme.incomingBubble
        attachButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 21.0)
        attachButton.layer.cornerRadius = 17.0
        attachButton.addTarget(self, action: #selector(handleAttachTapped), for: .touchUpInside)
        composerBar.addSubview(attachButton)

        cameraQuickButton.translatesAutoresizingMaskIntoConstraints = false
        cameraQuickButton.setTitle("📷", for: .normal)
        cameraQuickButton.backgroundColor = Theme.incomingBubble
        cameraQuickButton.titleLabel?.font = UIFont.systemFont(ofSize: 16.0)
        cameraQuickButton.layer.cornerRadius = 17.0
        cameraQuickButton.addTarget(self, action: #selector(handleCameraQuickTapped), for: .touchUpInside)
        composerBar.addSubview(cameraQuickButton)

        voiceButton.translatesAutoresizingMaskIntoConstraints = false
        voiceButton.setTitle("🎤", for: .normal)
        voiceButton.backgroundColor = Theme.incomingBubble
        voiceButton.titleLabel?.font = UIFont.systemFont(ofSize: 16.0)
        voiceButton.layer.cornerRadius = 17.0
        voiceButton.addTarget(self, action: #selector(handleVoiceButtonTapped), for: .touchUpInside)
        composerBar.addSubview(voiceButton)

        messageField.translatesAutoresizingMaskIntoConstraints = false
        messageField.isEnabled = true
        messageField.isHidden = false
        messageField.font = UIFont.systemFont(ofSize: 15.0)
        messageField.textColor = Theme.textPrimary
        messageField.backgroundColor = Theme.incomingBubble
        messageField.layer.cornerRadius = 18.0
        messageField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 13, height: 36))
        messageField.leftViewMode = .always
        messageField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 13, height: 36))
        messageField.rightViewMode = .always
        messageField.returnKeyType = .send
        messageField.delegate = self
        messageField.addTarget(self, action: #selector(handleTextChanged), for: .editingChanged)
        messageField.placeholder = isRTL ? "اكتب رسالة..." : "Aa"
        messageField.textAlignment = isRTL ? .right : .left
        composerBar.addSubview(messageField)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.isEnabled = true
        sendButton.layer.cornerRadius = 17.0
        sendButton.addTarget(self, action: #selector(handleSendTapped), for: .touchUpInside)
        composerBar.addSubview(sendButton)
        updateSendButtonAppearance()

        // Recording overlay bar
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

            encryptionLabel.topAnchor.constraint(equalTo: composerDivider.bottomAnchor, constant: 4.0),
            encryptionLabel.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 14.0),
            encryptionLabel.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -14.0),

            attachButton.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 8.0),
            attachButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            attachButton.widthAnchor.constraint(equalToConstant: 34.0),
            attachButton.heightAnchor.constraint(equalToConstant: 34.0),

            cameraQuickButton.leadingAnchor.constraint(equalTo: attachButton.trailingAnchor, constant: 5.0),
            cameraQuickButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            cameraQuickButton.widthAnchor.constraint(equalToConstant: 34.0),
            cameraQuickButton.heightAnchor.constraint(equalToConstant: 34.0),

            voiceButton.leadingAnchor.constraint(equalTo: cameraQuickButton.trailingAnchor, constant: 5.0),
            voiceButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            voiceButton.widthAnchor.constraint(equalToConstant: 34.0),
            voiceButton.heightAnchor.constraint(equalToConstant: 34.0),

            messageField.topAnchor.constraint(equalTo: encryptionLabel.bottomAnchor, constant: 5.0),
            messageField.leadingAnchor.constraint(equalTo: voiceButton.trailingAnchor, constant: 6.0),
            messageField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -6.0),
            messageField.heightAnchor.constraint(equalToConstant: 36.0),
            messageField.bottomAnchor.constraint(equalTo: composerBar.bottomAnchor, constant: -8.0),

            sendButton.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -8.0),
            sendButton.centerYAnchor.constraint(equalTo: messageField.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 56.0),
            sendButton.heightAnchor.constraint(equalToConstant: 34.0),

            recordingBar.topAnchor.constraint(equalTo: messageField.topAnchor),
            recordingBar.leadingAnchor.constraint(equalTo: composerBar.leadingAnchor, constant: 8.0),
            recordingBar.trailingAnchor.constraint(equalTo: composerBar.trailingAnchor, constant: -8.0),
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

    @objc private func handleTextChanged() {
        updateSendButtonAppearance()
    }

    private func updateSendButtonAppearance() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let hasText = !(messageField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty
        if hasText {
            sendButton.setTitle(isRTL ? "إرسال" : "Send", for: .normal)
            sendButton.setTitleColor(UIColor.white, for: .normal)
            sendButton.backgroundColor = Theme.messengerBlue
            sendButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.5)
        } else {
            sendButton.setTitle("👍", for: .normal)
            sendButton.setTitleColor(Theme.messengerBlue, for: .normal)
            sendButton.backgroundColor = UIColor.clear
            sendButton.titleLabel?.font = UIFont.systemFont(ofSize: 22.0)
        }
    }

    private func buildRenderSignature() -> String {
        let last = room.messages.last
        let decCount = room.messages.reduce(0) { $0 + ($1.isDecrypted ? 1 : 0) }
        return "\(room.messages.count)|\(last?.eventId ?? "")|\(last?.sendState.rawValue ?? -1)|\(decCount)|\(playingEventId ?? "")"
    }

    private func loadRoomDetailsAndHistory() {
        let rid = room.roomId
        if rid.isEmpty {
            return
        }
        if room.displayName.hasPrefix("!") || room.avatarMxcUrl == nil {
            MatrixClient.shared.fetchRoomMetadataRaw(roomId: rid) { [weak self] updated in
                guard let strongSelf = self, let validRoom = updated else {
                    return
                }
                strongSelf.room.displayName = validRoom.displayName
                strongSelf.room.isEncrypted = validRoom.isEncrypted
                strongSelf.room.avatarMxcUrl = validRoom.avatarMxcUrl
                strongSelf.updateNavigationTitleContent()
                strongSelf.restoreEncryptionStatusLabel()
            }
        }
        MatrixClient.shared.fetchRoomMessages(roomId: rid, limit: 35) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            if case .success(let updatedRoom) = result {
                let wasEmpty = strongSelf.room.messages.isEmpty
                strongSelf.room = updatedRoom
                strongSelf.updateNavigationTitleContent()
                let sig = strongSelf.buildRenderSignature()
                if sig != strongSelf.lastRenderSignature {
                    strongSelf.lastRenderSignature = sig
                    strongSelf.tableView.reloadData()
                }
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
        MatrixClient.shared.sync(timeoutMs: 3000) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isSyncing = false
            strongSelf.refreshFromCache()
        }
    }

    @objc private func refreshFromCache() {
        guard !room.roomId.isEmpty,
              let updated = MatrixClient.shared.room(for: room.roomId) else {
            return
        }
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
        updateNavigationTitleContent()
        let curText = encryptionLabel.text ?? ""
        if !curText.hasPrefix("Encrypting") && !curText.hasPrefix("Uploading") {
            restoreEncryptionStatusLabel()
        }
        let sig = buildRenderSignature()
        if sig != lastRenderSignature {
            lastRenderSignature = sig
            tableView.reloadData()
            if room.messages.count > oldCount {
                scrollToBottom(animated: true)
            }
        }
    }

    @objc private func handleRetryDecrypt() {
        guard !room.roomId.isEmpty else {
            return
        }
        let updatedMessages = MatrixClient.shared.retryDecryptMessages(in: room.roomId)
        room.messages = updatedMessages
        lastRenderSignature = buildRenderSignature()
        tableView.reloadData()
        loadRoomDetailsAndHistory()
    }

    @objc private func handleVoiceCallTapped() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        guard !room.roomId.isEmpty else {
            return
        }
        if SessionStore.shared.loadCloudBrowserURL() != nil {
            let uid = MatrixClient.shared.extractMetaRecipientId(from: room)
            let cloudVC = CloudBrowserVC(roomName: room.displayName, initialUid: uid, callMode: "audio", isIncomingCall: false)
            cloudVC.modalPresentationStyle = .fullScreen
            present(cloudVC, animated: true, completion: nil)
            return
        }

        if SessionStore.shared.loadSipAccount() != nil {
            if let savedSip = SessionStore.shared.loadRoomSipUri(forRoomId: room.roomId), !savedSip.isEmpty {
                let callVC = LiveVoiceCallVC(displayName: room.displayName, targetUri: savedSip, isIncoming: false)
                callVC.modalPresentationStyle = .fullScreen
                present(callVC, animated: true, completion: nil)
            } else {
                promptForRoomSipUri(isRTL: isRTL, autoCall: true)
            }
            return
        }

        if SessionStore.shared.loadPCCallBridgeHost() != nil {
            startPCCallFlow(isVideo: false)
            return
        }

        let alert = UIAlertController(
            title: isRTL ? "تفعيل مكالمات ماسنجر" : "Set Up Messenger Calls",
            message: isRTL
                ? "اختر الطريقة الأنسب لإجراء المكالمات من الآيباد بدون كمبيوتر:\n• المتصفح السحابي المجاني: مكالمات ماسنجر الحقيقية بالصوت والميكروفون.\n• مكالمات SIP المباشرة: اتصال صوتي مباشر مع Linphone بدون رقم هاتف."
                : "Choose how to place voice calls from this iPad without a PC:\n• Free Cloud Browser: Real Facebook Messenger calls with 2-way voice.\n• Direct SIP Calls: Direct VoIP calls with Linphone (no phone number).",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: isRTL ? "تفعيل المتصفح السحابي (مجاني)" : "Set Up Cloud Browser (Free)",
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let settingsVC = SettingsVC()
            let nav = UINavigationController(rootViewController: settingsVC)
            nav.modalPresentationStyle = .formSheet
            strongSelf.present(nav, animated: true, completion: nil)
        })
        alert.addAction(UIAlertAction(
            title: isRTL ? "تفعيل المكالمات المباشرة (SIP)" : "Set Up Direct SIP Calls",
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let settingsVC = SettingsVC()
            let nav = UINavigationController(rootViewController: settingsVC)
            nav.modalPresentationStyle = .formSheet
            strongSelf.present(nav, animated: true, completion: nil)
        })
        alert.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    private func promptForRoomSipUri(isRTL: Bool, autoCall: Bool) {
        let existingUri = SessionStore.shared.loadRoomSipUri(forRoomId: room.roomId) ?? ""
        let alert = UIAlertController(
            title: isRTL ? "عنوان SIP الخاص بـ \(room.displayName)" : "SIP Address for \(room.displayName)",
            message: isRTL
                ? "اكتب اسم مستخدم صديقك على sip2sip.info (مثال: ahmed@sip2sip.info) ليتم الاتصال به مباشرة بدون رقم هاتف."
                : "Enter your friend's sip2sip.info address (e.g. ahmed@sip2sip.info) to call directly without a phone number.",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "friend@sip2sip.info"
            tf.text = existingUri
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.keyboardType = .emailAddress
        }
        alert.addAction(UIAlertAction(
            title: autoCall ? (isRTL ? "حفظ واتصال الآن" : "Save & Call") : (isRTL ? "حفظ" : "Save"),
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let raw = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            SessionStore.shared.saveRoomSipUri(raw, forRoomId: strongSelf.room.roomId)
            if autoCall && !raw.isEmpty {
                let callVC = LiveVoiceCallVC(displayName: strongSelf.room.displayName, targetUri: raw, isIncoming: false)
                callVC.modalPresentationStyle = .fullScreen
                strongSelf.present(callVC, animated: true, completion: nil)
            }
        })
        if SessionStore.shared.loadPCCallBridgeHost() != nil {
            alert.addAction(UIAlertAction(title: isRTL ? "استخدام جسر الكمبيوتر" : "Use PC Call Bridge", style: .default) { [weak self] _ in
                self?.startPCCallFlow(isVideo: false)
            })
        }
        alert.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    @objc private func handleVideoCallTapped() {
        guard !room.roomId.isEmpty else {
            return
        }
        if SessionStore.shared.loadCloudBrowserURL() != nil {
            let uid = MatrixClient.shared.extractMetaRecipientId(from: room)
            let cloudVC = CloudBrowserVC(roomName: room.displayName, initialUid: uid, callMode: "video", isIncomingCall: false)
            cloudVC.modalPresentationStyle = .fullScreen
            present(cloudVC, animated: true, completion: nil)
            return
        }
        startPCCallFlow(isVideo: true)
    }

    private func startPCCallFlow(isVideo: Bool) {
        let isRTL = SessionStore.shared.isRTLPreferred()
        guard !room.roomId.isEmpty else {
            return
        }
        guard let pcHost = SessionStore.shared.loadPCCallBridgeHost() else {
            presentCallBridgeSetupPrompt(isRTL: isRTL, isVideo: isVideo)
            return
        }

        let recipientUid = MatrixClient.shared.extractMetaRecipientId(from: room)
        MatrixClient.shared.triggerPCCallBridge(
            rawHost: pcHost,
            recipientUid: recipientUid,
            roomName: room.displayName,
            isVideo: isVideo,
            isPingOnly: false
        ) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            switch result {
            case .success:
                if !strongSelf.launchRemoteDesktopIfAvailable() {
                    let msg = isRTL
                        ? "تم فتح محادثة \(strongSelf.room.displayName) على الكمبيوتر! افتح تطبيق Microsoft Remote Desktop أو Splashtop على الآيباد الآن للمكالمة."
                        : "Opened \(strongSelf.room.displayName) on your PC! Open Microsoft Remote Desktop or Splashtop now for live mic & speaker."
                    let alert = UIAlertController(
                        title: isRTL ? "تم إرسال المكالمة للكمبيوتر" : "Call Sent to PC",
                        message: msg,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
                    strongSelf.present(alert, animated: true, completion: nil)
                }
            case .failure(let err):
                let alert = UIAlertController(
                    title: isRTL ? "تعذر الوصول للكمبيوتر" : "PC Bridge Unreachable",
                    message: isRTL
                        ? "تأكد أن سكريبت PowerShell شغال على الكمبيوتر (\(pcHost)) وعلى نفس شبكة Wi-Fi.\n(\(err.readableMessage))"
                        : "Make sure the PowerShell Call Bridge is running on your PC (\(pcHost)) on the same Wi-Fi.\n(\(err.readableMessage))",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: isRTL ? "تعديل عنوان الكمبيوتر" : "Edit PC IP", style: .default) { _ in
                    strongSelf.promptForPCCallBridgeIP(isRTL: isRTL)
                })
                alert.addAction(UIAlertAction(title: isRTL ? "فتح Remote Desktop فقط" : "Open Remote Desktop", style: .default) { _ in
                    _ = strongSelf.launchRemoteDesktopIfAvailable()
                })
                alert.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
                strongSelf.present(alert, animated: true, completion: nil)
            }
        }
    }

    @discardableResult
    private func launchRemoteDesktopIfAvailable() -> Bool {
        let candidates = ["rdp://", "msrdp://", "splashtop://"]
        for rawScheme in candidates {
            if let url = URL(string: rawScheme), UIApplication.shared.canOpenURL(url) {
                return UIApplication.shared.openURL(url)
            }
        }
        return false
    }

    private func presentCallBridgeSetupPrompt(isRTL: Bool, isVideo: Bool) {
        let title = isRTL
            ? (isVideo ? "مكالمة فيديو عبر الكمبيوتر" : "مكالمة صوتية عبر الكمبيوتر")
            : (isVideo ? "Video Call via PC Bridge" : "Voice Call via PC Bridge")
        let body = isRTL
            ? "لإجراء مكالمات ماسنجر الحقيقية (صوت + فيديو) من الآيباد:\n\n1) على الآيباد (Cydia): ثبّت أداة Checkmate, Store! من سورس cydia.invoxiplaygames.uk، ثم نزّل Microsoft Remote Desktop من App Store (يدعم نقل الميكروفون والصوت والشاشة).\n2) على الكمبيوتر: شغّل سكريبت جسر المكالمات وأدخل IP الكمبيوتر هنا ليفتح محادثة \(room.displayName) تلقائياً بضغطة واحدة."
            : "To place real Facebook Messenger audio & video calls from this iPad:\n\n1) On iPad (Cydia): install Checkmate, Store! from cydia.invoxiplaygames.uk, then download Microsoft Remote Desktop from the App Store (supports full 2-way mic, speaker & video).\n2) On PC: run the PowerShell Call Bridge script and enter your PC IP here to auto-open \(room.displayName) in 1 tap."

        let alert = UIAlertController(title: title, message: body, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: isRTL ? "إدخال IP الكمبيوتر" : "Set PC Bridge IP", style: .default) { [weak self] _ in
            self?.promptForPCCallBridgeIP(isRTL: isRTL)
        })
        alert.addAction(UIAlertAction(title: isRTL ? "نسخ سكريبت الكمبيوتر" : "Copy PC PowerShell Script", style: .default) { [weak self] _ in
            UIPasteboard.general.string = SessionStore.shared.pcCallBridgePowerShellScript()
            let copied = UIAlertController(
                title: isRTL ? "تم نسخ السكريبت" : "Script Copied",
                message: isRTL
                    ? "تم نسخ سكريبت PowerShell للحافظة. الصقه في PowerShell على ويندوز (بدون صلاحيات أدمن) وشغّله."
                    : "Copied PowerShell Call Bridge script to clipboard. Paste and run it in Windows PowerShell (no Admin needed).",
                preferredStyle: .alert
            )
            copied.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
            self?.present(copied, animated: true, completion: nil)
        })
        if let rdpUrl = URL(string: "rdp://"), UIApplication.shared.canOpenURL(rdpUrl) {
            alert.addAction(UIAlertAction(title: isRTL ? "فتح Remote Desktop الآن" : "Open Remote Desktop", style: .default) { _ in
                _ = UIApplication.shared.openURL(rdpUrl)
            })
        }
        alert.addAction(UIAlertAction(title: isRTL ? "إغلاق" : "Close", style: .cancel, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    private func promptForPCCallBridgeIP(isRTL: Bool) {
        let prompt = UIAlertController(
            title: isRTL ? "عنوان الكمبيوتر (IP:8765)" : "PC Bridge IP Address",
            message: isRTL
                ? "أدخل عنوان الـ IP الداخلي للكمبيوتر (مثال: 192.168.1.15). اتركه فارغاً للإلغاء."
                : "Enter your Windows PC local IP (e.g. 192.168.1.15). Port 8765 is added automatically.",
            preferredStyle: .alert
        )
        prompt.addTextField { tf in
            tf.placeholder = "192.168.1.15:8765"
            tf.text = SessionStore.shared.loadPCCallBridgeHost() ?? ""
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
        }
        prompt.addAction(UIAlertAction(title: isRTL ? "حفظ" : "Save", style: .default) { _ in
            let text = prompt.textFields?.first?.text ?? ""
            SessionStore.shared.savePCCallBridgeHost(text)
        })
        prompt.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(prompt, animated: true, completion: nil)
    }

    @objc private func handleMoreTapped() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let isPinned = SessionStore.shared.isRoomPinned(room.roomId)
        let sheet = UIAlertController(title: room.displayName, message: nil, preferredStyle: .actionSheet)

        if !room.roomId.isEmpty {
            sheet.addAction(UIAlertAction(
                title: isRTL ? "فك تشفير الرسائل الآن" : "Decrypt Messages Now",
                style: .default
            ) { [weak self] _ in
                self?.handleRetryDecrypt()
            })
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
                title: isRTL ? "عنوان SIP للمحادثة" : "Set Friend SIP Address",
                style: .default
            ) { [weak self] _ in
                self?.promptForRoomSipUri(isRTL: isRTL, autoCall: false)
            })
        }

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
                self?.applyThemeAndWallpaper()
            })
        }

        sheet.addAction(UIAlertAction(
            title: isRTL ? "الإعدادات والمكالمات" : "Settings & Call Bridge",
            style: .default
        ) { [weak self] _ in
            let settingsVC = SettingsVC()
            settingsVC.onAppearanceChanged = { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                Theme.applyNavBarStyle(strongSelf.navigationController?.navigationBar)
                strongSelf.applyThemeAndWallpaper()
                strongSelf.updateNavigationTitleContent()
                strongSelf.lastRenderSignature = ""
                strongSelf.tableView.reloadData()
            }
            let nav = UINavigationController(rootViewController: settingsVC)
            nav.modalPresentationStyle = .formSheet
            self?.present(nav, animated: true, completion: nil)
        })

        sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.barButtonItem = moreBarButton
        }
        present(sheet, animated: true, completion: nil)
    }

    // MARK: - Text & Quick-Like Sending
    @objc private func handleSendTapped() {
        guard !room.roomId.isEmpty else {
            return
        }
        let typed = (messageField.text ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        let rawText = typed.isEmpty ? "👍" : typed
        messageField.text = ""
        updateSendButtonAppearance()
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
            mediaFileName: nil,
            mediaThumbnailUrl: nil,
            mediaThumbnailFileInfo: nil
        )
        room.messages.append(optimistic)
        MatrixClient.shared.appendLocalMessage(optimistic)
        lastRenderSignature = buildRenderSignature()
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
                if let newId = realEventId {
                    if let cachedThumb = localPreviewImages[tempId] {
                        localPreviewImages[newId] = cachedThumb
                    }
                    migrateCachedAudio(fromEventId: tempId, toEventId: newId)
                    migrateCachedThumb(fromEventId: tempId, toEventId: newId)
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
                    mediaFileName: old.mediaFileName,
                    mediaThumbnailUrl: old.mediaThumbnailUrl,
                    mediaThumbnailFileInfo: old.mediaThumbnailFileInfo
                )
                break
            }
            idx += 1
        }
        lastRenderSignature = buildRenderSignature()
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

        sheet.addAction(UIAlertAction(
            title: isRTL ? "اختيار خلفية للمحادثة" : "Change Chat Wallpaper",
            style: .default
        ) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            strongSelf.pickerPurpose = .wallpaper
            strongSelf.presentPhotoLibrary(includeVideo: false, anchorBarItem: nil, anchorView: strongSelf.attachButton)
        })

        sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = attachButton
            popover.sourceRect = attachButton.bounds
        }
        present(sheet, animated: true, completion: nil)
    }

    @objc private func handleCameraQuickTapped() {
        view.endEditing(true)
        pickerPurpose = .attachment
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            presentCamera()
        } else {
            presentPhotoLibrary(includeVideo: true, anchorBarItem: nil, anchorView: cameraQuickButton)
        }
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
                    applyThemeAndWallpaper()
                }
            }
            return
        }

        guard !room.roomId.isEmpty else {
            return
        }

        if let mediaType = info[.mediaType] as? String, mediaType == (kUTTypeMovie as String) {
            if let videoURL = info[.mediaURL] as? URL {
                exportAndSendVideo(at: videoURL)
            }
            return
        }

        if let pickedImg = info[.originalImage] as? UIImage {
            let scaled = resizeImageIfNeeded(pickedImg, maxDimension: 1400.0)
            let bubbleThumb = resizeImageIfNeeded(pickedImg, maxDimension: 480.0)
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
                previewImage: bubbleThumb,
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

    private func generateVideoThumbnailImage(from url: URL) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let time = CMTimeMakeWithSeconds(0.4, preferredTimescale: 600)
        if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        let zeroTime = CMTimeMake(value: 0, timescale: 1)
        if let cgZero = try? generator.copyCGImage(at: zeroTime, actualTime: nil) {
            return UIImage(cgImage: cgZero)
        }
        return nil
    }

    private func exportAndSendVideo(at sourceURL: URL) {
        let asset = AVURLAsset(url: sourceURL)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let durationMs = durationSec.isFinite && durationSec > 0 ? Int(durationSec * 1000.0) : 0
        let previewThumb = generateVideoThumbnailImage(from: sourceURL)

        let outURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vid_\(Int64(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: outURL)

        encryptionLabel.textColor = Theme.messengerBlue
        encryptionLabel.text = "Uploading video: Preparing..."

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
                            previewImage: previewThumb,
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
                previewImage: previewThumb,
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
        guard !room.roomId.isEmpty else {
            return
        }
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
            try audioSession.setCategory(.playAndRecord, options: .defaultToSpeaker)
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
        if let rec = audioRecorder {
            rec.stop()
            audioRecorder = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        recordingBar.isHidden = true
        if deleteFile, let url = recordingFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        if deleteFile {
            recordingFileURL = nil
        }
        recordingStartTime = nil
    }

    // MARK: - Local Disk Media & Thumbnail Caches (Low RAM!)
    private func safeEventFilename(_ eventId: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "_-")
        return eventId.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    private func thumbDirectoryURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("MediaThumbs")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        }
        return dir
    }

    private func cachedThumbURL(for eventId: String) -> URL? {
        return thumbDirectoryURL()?.appendingPathComponent("thumb_\(safeEventFilename(eventId)).jpg")
    }

    private func saveCachedThumb(_ image: UIImage, for eventId: String) {
        guard let url = cachedThumbURL(for: eventId),
              let data = image.jpegData(compressionQuality: 0.72) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private func loadCachedThumb(for eventId: String) -> UIImage? {
        guard let url = cachedThumbURL(for: eventId),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return UIImage(data: data)
    }

    private func migrateCachedThumb(fromEventId: String, toEventId: String) {
        guard let src = cachedThumbURL(for: fromEventId),
              let dst = cachedThumbURL(for: toEventId),
              FileManager.default.fileExists(atPath: src.path) else {
            return
        }
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.moveItem(at: src, to: dst)
    }

    private func cachedAudioURL(for eventId: String, ext: String = "m4a") -> URL {
        return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("audio_\(safeEventFilename(eventId)).\(ext)")
    }

    private func migrateCachedAudio(fromEventId: String, toEventId: String) {
        let src = cachedAudioURL(for: fromEventId, ext: "m4a")
        let dst = cachedAudioURL(for: toEventId, ext: "m4a")
        if FileManager.default.fileExists(atPath: src.path) {
            try? FileManager.default.removeItem(at: dst)
            try? FileManager.default.moveItem(at: src, to: dst)
        }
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
            saveCachedThumb(thumb, for: tempId)
        }
        if kind == .audio {
            let localUrl = cachedAudioURL(for: tempId, ext: "m4a")
            try? data.write(to: localUrl, options: .atomic)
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
            mediaFileName: fileName,
            mediaThumbnailUrl: nil,
            mediaThumbnailFileInfo: nil
        )
        room.messages.append(optimistic)
        MatrixClient.shared.appendLocalMessage(optimistic)
        lastRenderSignature = buildRenderSignature()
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

    private func fetchVideoThumbnailIfNeeded(for message: MatrixMessage) {
        let evId = message.eventId
        if localPreviewImages[evId] != nil || attemptedVideoThumbIds.contains(evId) {
            return
        }
        if let diskThumb = loadCachedThumb(for: evId) {
            localPreviewImages[evId] = diskThumb
            tableView.reloadData()
            return
        }
        attemptedVideoThumbIds.insert(evId)

        if let thumbUrl = message.mediaThumbnailUrl, !thumbUrl.isEmpty {
            MatrixClient.shared.downloadAndDecryptMedia(
                mxcUrl: thumbUrl,
                encryptedFileInfo: message.mediaThumbnailFileInfo
            ) { [weak self] data in
                guard let strongSelf = self,
                      let imgBytes = data,
                      let thumb = RoomTimelineVC.downsampleImageData(imgBytes, maxPixelSize: 480) else {
                    return
                }
                strongSelf.localPreviewImages[evId] = thumb
                strongSelf.saveCachedThumb(thumb, for: evId)
                strongSelf.tableView.reloadData()
            }
            return
        }

        // Fallback: generate frame thumbnail from video if <= 10MB
        guard let mxcUrl = message.mediaUrl, !mxcUrl.isEmpty else {
            return
        }
        MatrixClient.shared.downloadAndDecryptMedia(
            mxcUrl: mxcUrl,
            encryptedFileInfo: message.mediaFileInfo
        ) { [weak self] data in
            guard let strongSelf = self, let videoBytes = data, !videoBytes.isEmpty else {
                return
            }
            DispatchQueue.global(qos: .utility).async {
                let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("play_\(strongSelf.safeEventFilename(evId)).mp4")
                if !FileManager.default.fileExists(atPath: tmpURL.path) {
                    try? videoBytes.write(to: tmpURL, options: .atomic)
                }
                if let frameImg = strongSelf.generateVideoThumbnailImage(from: tmpURL) {
                    strongSelf.saveCachedThumb(frameImg, for: evId)
                    DispatchQueue.main.async {
                        strongSelf.localPreviewImages[evId] = frameImg
                        strongSelf.tableView.reloadData()
                    }
                }
            }
        }
    }

    // MARK: - Playing / Viewing Received Media
    private func handleMediaTapped(for message: MatrixMessage) {
        if message.mediaKind == .audio && playingEventId == message.eventId {
            stopAudioPlayback()
            return
        }

        if message.mediaKind == .audio {
            let ext = audioExtension(for: message.mediaMimeType, fileName: message.mediaFileName)
            let localCached = cachedAudioURL(for: message.eventId, ext: ext)
            if FileManager.default.fileExists(atPath: localCached.path) {
                playAudioFile(at: localCached, eventId: message.eventId, mimeType: message.mediaMimeType)
                return
            }
            let localM4a = cachedAudioURL(for: message.eventId, ext: "m4a")
            if FileManager.default.fileExists(atPath: localM4a.path) {
                playAudioFile(at: localM4a, eventId: message.eventId, mimeType: message.mediaMimeType)
                return
            }
        }

        if message.mediaKind == .video {
            let cachedVid = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("play_\(safeEventFilename(message.eventId)).mp4")
            if FileManager.default.fileExists(atPath: cachedVid.path) {
                presentVideoPlayer(at: cachedVid)
                return
            }
        }

        guard let mxcUrl = message.mediaUrl, !mxcUrl.isEmpty else {
            if message.mediaKind == .image, let localThumb = localPreviewImages[message.eventId] {
                let viewer = ImagePreviewVC(image: localThumb, titleText: room.displayName)
                let nav = UINavigationController(rootViewController: viewer)
                present(nav, animated: true, completion: nil)
            }
            return
        }

        let isRTL = SessionStore.shared.isRTLPreferred()
        encryptionLabel.textColor = Theme.messengerBlue
        encryptionLabel.text = isRTL ? "جاري التنزيل وفك التشفير..." : "Downloading & decrypting media..."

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
                let videoURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("play_\(strongSelf.safeEventFilename(message.eventId)).mp4")
                try? mediaBytes.write(to: videoURL, options: .atomic)
                if strongSelf.localPreviewImages[message.eventId] == nil,
                   let thumb = strongSelf.generateVideoThumbnailImage(from: videoURL) {
                    strongSelf.localPreviewImages[message.eventId] = thumb
                    strongSelf.saveCachedThumb(thumb, for: message.eventId)
                    strongSelf.tableView.reloadData()
                }
                strongSelf.presentVideoPlayer(at: videoURL)
            case .audio:
                let ext = strongSelf.audioExtension(for: message.mediaMimeType, fileName: message.mediaFileName)
                let audioURL = strongSelf.cachedAudioURL(for: message.eventId, ext: ext)
                try? mediaBytes.write(to: audioURL, options: .atomic)
                strongSelf.playAudioFile(at: audioURL, eventId: message.eventId, mimeType: message.mediaMimeType)
            case .file:
                strongSelf.openDocumentData(mediaBytes, fileName: message.mediaFileName ?? "attachment.bin")
            case .text:
                break
            }
        }
    }

    private func audioExtension(for mimeType: String?, fileName: String?) -> String {
        let mime = (mimeType ?? "").lowercased()
        let name = (fileName ?? "").lowercased()
        if mime.contains("ogg") || name.hasSuffix(".ogg") || name.hasSuffix(".oga") {
            return "ogg"
        }
        if mime.contains("mpeg") || mime.contains("mp3") || name.hasSuffix(".mp3") {
            return "mp3"
        }
        if mime.contains("wav") || name.hasSuffix(".wav") {
            return "wav"
        }
        if mime.contains("aac") || name.hasSuffix(".aac") {
            return "aac"
        }
        return "m4a"
    }

    private func presentVideoPlayer(at videoURL: URL) {
        stopAudioPlayback()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = AVPlayer(url: videoURL)
        let playerVC = AVPlayerViewController()
        playerVC.player = player
        present(playerVC, animated: true) {
            player.play()
        }
    }

    private func playAudioFile(at fileURL: URL, eventId: String, mimeType: String?) {
        stopAudioPlayback()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)

            let player = try AVAudioPlayer(contentsOf: fileURL)
            player.delegate = self
            player.volume = 1.0
            player.prepareToPlay()
            if player.play() {
                self.audioPlayer = player
                self.playingEventId = eventId
                lastRenderSignature = buildRenderSignature()
                tableView.reloadData()
                return
            }
        } catch {
            // Try AVPlayer fallback for streamed/fragmented MP4/AAC containers
        }

        let ext = fileURL.pathExtension.lowercased()
        if ext == "ogg" {
            showUnsupportedAudioAlert(mimeType: mimeType ?? "audio/ogg")
            return
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: fileURL)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.volume = 1.0
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAVPlayerEnded),
            name: NSNotification.Name.AVPlayerItemDidPlayToEndTime,
            object: item
        )
        self.avFallbackPlayer = avPlayer
        self.playingEventId = eventId
        avPlayer.play()
        lastRenderSignature = buildRenderSignature()
        tableView.reloadData()
    }

    @objc private func handleAVPlayerEnded() {
        DispatchQueue.main.async {
            self.stopAudioPlayback()
        }
    }

    private func showUnsupportedAudioAlert(mimeType: String) {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let alert = UIAlertController(
            title: isRTL ? "تعذر تشغيل الصوت" : "Cannot Play Audio",
            message: isRTL
                ? "صيغة الصوت (\(mimeType)) غير مدعومة أصلياً على iOS 9.3.5. الرسائل المسجلة بصيغة M4A/AAC/MP3 تعمل بشكل طبيعي."
                : "Audio format (\(mimeType)) is not natively supported on iOS 9.3.5.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: isRTL ? "حسناً" : "OK", style: .default, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    private func stopAudioPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        if let fallback = avFallbackPlayer {
            fallback.pause()
            NotificationCenter.default.removeObserver(self, name: NSNotification.Name.AVPlayerItemDidPlayToEndTime, object: fallback.currentItem)
            avFallbackPlayer = nil
        }
        if playingEventId != nil {
            playingEventId = nil
            lastRenderSignature = buildRenderSignature()
            tableView.reloadData()
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playingEventId = nil
        audioPlayer = nil
        lastRenderSignature = buildRenderSignature()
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

    static func downsampleImageData(_ data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return UIImage(cgImage: cgThumb)
        }
        return UIImage(data: data)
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
        let prevMsg: MatrixMessage? = indexPath.row > 0 ? room.messages[indexPath.row - 1] : nil
        let showDateHeader: Bool
        if let prev = prevMsg {
            showDateHeader = abs(msg.timestampMs - prev.timestampMs) >= 900_000
        } else {
            showDateHeader = true
        }

        if msg.mediaKind == .video && msg.isDecrypted {
            fetchVideoThumbnailIfNeeded(for: msg)
        }

        let isPlayingAudio = (playingEventId == msg.eventId)
        let localImage = localPreviewImages[msg.eventId] ?? loadCachedThumb(for: msg.eventId)
        let senderAvatarMxc = room.memberAvatars[msg.sender]
        cell.configure(
            with: msg,
            localImage: localImage,
            isPlayingAudio: isPlayingAudio,
            showDateHeader: showDateHeader,
            senderAvatarMxc: senderAvatarMxc
        )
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
    private let sectionDateLabel = UILabel()
    private let senderAvatarView = UIView()
    private let senderAvatarInitials = UILabel()
    private let senderAvatarImageView = UIImageView()

    private let bubbleView = UIView()
    private let senderLabel = UILabel()
    private let mediaImageView = UIImageView()
    private let videoPlayBadge = UILabel()
    private let videoDurationBadge = UILabel()
    private let mediaCardButton = UIButton(type: .system)
    private let bodyLabel = UILabel()
    private let metaLabel = UILabel()

    private var dateHeightConstraint: NSLayoutConstraint?
    private var leadingBubbleFromAvatarConstraint: NSLayoutConstraint?
    private var trailingBubbleConstraint: NSLayoutConstraint?
    private var mediaImageHeightConstraint: NSLayoutConstraint?
    private var mediaImageWidthConstraint: NSLayoutConstraint?
    private var mediaCardHeightConstraint: NSLayoutConstraint?
    private var mediaCardWidthConstraint: NSLayoutConstraint?
    private var currentEventId: String?
    private var currentAvatarMxc: String?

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
        currentAvatarMxc = nil
        mediaImageView.image = nil
        mediaImageView.isHidden = true
        videoPlayBadge.isHidden = true
        videoDurationBadge.isHidden = true
        mediaCardButton.isHidden = true
        senderAvatarImageView.image = nil
        senderAvatarImageView.isHidden = true
        onMediaTap = nil
    }

    private func setup() {
        backgroundColor = UIColor.clear
        contentView.backgroundColor = UIColor.clear

        sectionDateLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionDateLabel.font = UIFont.systemFont(ofSize: 11.0, weight: .semibold)
        sectionDateLabel.textColor = Theme.textSecondary
        sectionDateLabel.textAlignment = .center
        contentView.addSubview(sectionDateLabel)

        senderAvatarView.translatesAutoresizingMaskIntoConstraints = false
        senderAvatarView.layer.cornerRadius = 13.0
        senderAvatarView.layer.masksToBounds = true
        contentView.addSubview(senderAvatarView)

        senderAvatarInitials.translatesAutoresizingMaskIntoConstraints = false
        senderAvatarInitials.font = UIFont.boldSystemFont(ofSize: 10.0)
        senderAvatarInitials.textColor = UIColor.white
        senderAvatarInitials.textAlignment = .center
        senderAvatarView.addSubview(senderAvatarInitials)

        senderAvatarImageView.translatesAutoresizingMaskIntoConstraints = false
        senderAvatarImageView.contentMode = .scaleAspectFill
        senderAvatarImageView.clipsToBounds = true
        senderAvatarImageView.isHidden = true
        senderAvatarView.addSubview(senderAvatarImageView)

        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.layer.cornerRadius = 18.0
        contentView.addSubview(bubbleView)

        senderLabel.translatesAutoresizingMaskIntoConstraints = false
        senderLabel.font = UIFont.systemFont(ofSize: 11.0, weight: .semibold)
        senderLabel.textColor = Theme.textSecondary
        bubbleView.addSubview(senderLabel)

        mediaImageView.translatesAutoresizingMaskIntoConstraints = false
        mediaImageView.contentMode = .scaleAspectFill
        mediaImageView.clipsToBounds = true
        mediaImageView.layer.cornerRadius = 12.0
        mediaImageView.backgroundColor = UIColor(white: 0.85, alpha: 0.35)
        mediaImageView.isUserInteractionEnabled = true
        mediaImageView.isHidden = true
        let tapImg = UITapGestureRecognizer(target: self, action: #selector(handleMediaTapAction))
        mediaImageView.addGestureRecognizer(tapImg)
        bubbleView.addSubview(mediaImageView)

        videoPlayBadge.translatesAutoresizingMaskIntoConstraints = false
        videoPlayBadge.text = "▶"
        videoPlayBadge.font = UIFont.boldSystemFont(ofSize: 20.0)
        videoPlayBadge.textColor = UIColor.white
        videoPlayBadge.textAlignment = .center
        videoPlayBadge.backgroundColor = UIColor(white: 0.0, alpha: 0.56)
        videoPlayBadge.layer.cornerRadius = 24.0
        videoPlayBadge.layer.masksToBounds = true
        videoPlayBadge.isHidden = true
        mediaImageView.addSubview(videoPlayBadge)

        videoDurationBadge.translatesAutoresizingMaskIntoConstraints = false
        videoDurationBadge.font = UIFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .semibold)
        videoDurationBadge.textColor = UIColor.white
        videoDurationBadge.textAlignment = .center
        videoDurationBadge.backgroundColor = UIColor(white: 0.0, alpha: 0.62)
        videoDurationBadge.layer.cornerRadius = 6.0
        videoDurationBadge.layer.masksToBounds = true
        videoDurationBadge.isHidden = true
        mediaImageView.addSubview(videoDurationBadge)

        mediaCardButton.translatesAutoresizingMaskIntoConstraints = false
        mediaCardButton.layer.cornerRadius = 12.0
        mediaCardButton.titleLabel?.font = UIFont.systemFont(ofSize: 14.0, weight: .semibold)
        mediaCardButton.titleLabel?.lineBreakMode = .byTruncatingTail
        mediaCardButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        mediaCardButton.isHidden = true
        mediaCardButton.addTarget(self, action: #selector(handleMediaTapAction), for: .touchUpInside)
        bubbleView.addSubview(mediaCardButton)

        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        bodyLabel.font = UIFont.systemFont(ofSize: 15.0)
        bodyLabel.numberOfLines = 0
        bubbleView.addSubview(bodyLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = UIFont.systemFont(ofSize: 10.0)
        bubbleView.addSubview(metaLabel)

        let dateH = sectionDateLabel.heightAnchor.constraint(equalToConstant: 0.0)
        self.dateHeightConstraint = dateH

        let lead = bubbleView.leadingAnchor.constraint(equalTo: senderAvatarView.trailingAnchor, constant: 6.0)
        let trail = bubbleView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14.0)
        self.leadingBubbleFromAvatarConstraint = lead
        self.trailingBubbleConstraint = trail

        let imgH = mediaImageView.heightAnchor.constraint(equalToConstant: 0.0)
        imgH.priority = UILayoutPriority(750)
        let imgW = mediaImageView.widthAnchor.constraint(equalToConstant: 0.0)
        imgW.priority = UILayoutPriority(750)
        self.mediaImageHeightConstraint = imgH
        self.mediaImageWidthConstraint = imgW

        let cardH = mediaCardButton.heightAnchor.constraint(equalToConstant: 0.0)
        cardH.priority = UILayoutPriority(750)
        let cardW = mediaCardButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 0.0)
        self.mediaCardHeightConstraint = cardH
        self.mediaCardWidthConstraint = cardW

        NSLayoutConstraint.activate([
            sectionDateLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4.0),
            sectionDateLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16.0),
            sectionDateLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16.0),
            dateH,

            senderAvatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10.0),
            senderAvatarView.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -2.0),
            senderAvatarView.widthAnchor.constraint(equalToConstant: 26.0),
            senderAvatarView.heightAnchor.constraint(equalToConstant: 26.0),

            senderAvatarInitials.centerXAnchor.constraint(equalTo: senderAvatarView.centerXAnchor),
            senderAvatarInitials.centerYAnchor.constraint(equalTo: senderAvatarView.centerYAnchor),

            senderAvatarImageView.topAnchor.constraint(equalTo: senderAvatarView.topAnchor),
            senderAvatarImageView.leadingAnchor.constraint(equalTo: senderAvatarView.leadingAnchor),
            senderAvatarImageView.trailingAnchor.constraint(equalTo: senderAvatarView.trailingAnchor),
            senderAvatarImageView.bottomAnchor.constraint(equalTo: senderAvatarView.bottomAnchor),

            bubbleView.topAnchor.constraint(equalTo: sectionDateLabel.bottomAnchor, constant: 4.0),
            bubbleView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4.0),
            bubbleView.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.74),

            senderLabel.topAnchor.constraint(equalTo: bubbleView.topAnchor, constant: 7.0),
            senderLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            senderLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            mediaImageView.topAnchor.constraint(equalTo: senderLabel.bottomAnchor, constant: 3.0),
            mediaImageView.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 8.0),
            mediaImageView.trailingAnchor.constraint(lessThanOrEqualTo: bubbleView.trailingAnchor, constant: -8.0),
            imgH,
            imgW,

            videoPlayBadge.centerXAnchor.constraint(equalTo: mediaImageView.centerXAnchor),
            videoPlayBadge.centerYAnchor.constraint(equalTo: mediaImageView.centerYAnchor),
            videoPlayBadge.widthAnchor.constraint(equalToConstant: 48.0),
            videoPlayBadge.heightAnchor.constraint(equalToConstant: 48.0),

            videoDurationBadge.trailingAnchor.constraint(equalTo: mediaImageView.trailingAnchor, constant: -8.0),
            videoDurationBadge.bottomAnchor.constraint(equalTo: mediaImageView.bottomAnchor, constant: -8.0),
            videoDurationBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 42.0),
            videoDurationBadge.heightAnchor.constraint(equalToConstant: 20.0),

            mediaCardButton.topAnchor.constraint(equalTo: mediaImageView.bottomAnchor, constant: 2.0),
            mediaCardButton.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 8.0),
            mediaCardButton.trailingAnchor.constraint(lessThanOrEqualTo: bubbleView.trailingAnchor, constant: -8.0),
            cardH,
            cardW,

            bodyLabel.topAnchor.constraint(equalTo: mediaCardButton.bottomAnchor, constant: 2.0),
            bodyLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            bodyLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),

            metaLabel.topAnchor.constraint(equalTo: bodyLabel.bottomAnchor, constant: 3.0),
            metaLabel.leadingAnchor.constraint(equalTo: bubbleView.leadingAnchor, constant: 12.0),
            metaLabel.trailingAnchor.constraint(equalTo: bubbleView.trailingAnchor, constant: -12.0),
            metaLabel.bottomAnchor.constraint(equalTo: bubbleView.bottomAnchor, constant: -6.0)
        ])
    }

    @objc private func handleMediaTapAction() {
        onMediaTap?()
    }

    func configure(
        with message: MatrixMessage,
        localImage: UIImage? = nil,
        isPlayingAudio: Bool = false,
        showDateHeader: Bool = false,
        senderAvatarMxc: String? = nil
    ) {
        currentEventId = message.eventId
        let isRTLPref = SessionStore.shared.isRTLPreferred()
        let isRTL = TextDirectionHelper.containsArabic(message.body) || isRTLPref

        if showDateHeader && message.timestampMs > 0 {
            sectionDateLabel.text = Theme.formatSectionDate(timestampMs: message.timestampMs)
            sectionDateLabel.isHidden = false
            dateHeightConstraint?.constant = 22.0
        } else {
            sectionDateLabel.text = ""
            sectionDateLabel.isHidden = true
            dateHeightConstraint?.constant = 0.0
        }

        mediaImageView.isHidden = true
        mediaImageView.image = nil
        videoPlayBadge.isHidden = true
        videoDurationBadge.isHidden = true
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
                    if let imgBytes = data,
                       let decoded = RoomTimelineVC.downsampleImageData(imgBytes, maxPixelSize: 480) {
                        strongSelf.mediaImageView.image = decoded
                    }
                }
            }
        } else if message.mediaKind == .video && message.isDecrypted {
            mediaImageView.isHidden = false
            mediaImageHeightConstraint?.constant = 172.0
            mediaImageWidthConstraint?.constant = 220.0
            videoPlayBadge.isHidden = false
            let durSec = message.mediaDurationMs > 0 ? max(1, message.mediaDurationMs / 1000) : 0
            if durSec > 0 {
                videoDurationBadge.text = String(format: " %d:%02d ", durSec / 60, durSec % 60)
                videoDurationBadge.isHidden = false
            }
            if let thumb = localImage {
                mediaImageView.image = thumb
            } else {
                mediaImageView.backgroundColor = UIColor(red: 25.0 / 255.0, green: 28.0 / 255.0, blue: 34.0 / 255.0, alpha: 1.0)
            }
            shownBody = ""
        } else if (message.mediaKind == .audio || message.mediaKind == .file) && message.isDecrypted {
            mediaCardButton.isHidden = false
            mediaCardHeightConstraint?.constant = 42.0
            mediaCardWidthConstraint?.constant = 205.0
            shownBody = ""

            let durSec = message.mediaDurationMs > 0 ? max(1, message.mediaDurationMs / 1000) : 0
            let durLabel = durSec > 0 ? String(format: " (%d:%02d)", durSec / 60, durSec % 60) : ""

            let cardTitle: String
            switch message.mediaKind {
            case .audio:
                if isPlayingAudio {
                    cardTitle = isRTLPref ? "⏸ إيقاف الصوت\(durLabel)" : "⏸ Playing\(durLabel)"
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
            senderAvatarView.isHidden = true
            bubbleView.backgroundColor = message.sendState == .failed ? Theme.danger : Theme.messengerBlue
            senderLabel.text = ""
            senderLabel.isHidden = true
            bodyLabel.textColor = UIColor.white
            metaLabel.textColor = UIColor(white: 1.0, alpha: 0.82)
            mediaCardButton.backgroundColor = UIColor(white: 1.0, alpha: 0.22)
            mediaCardButton.setTitleColor(UIColor.white, for: .normal)
            leadingBubbleFromAvatarConstraint?.isActive = false
            trailingBubbleConstraint?.isActive = true
            metaLabel.textAlignment = .right
        } else {
            senderAvatarView.isHidden = false
            senderAvatarView.backgroundColor = Theme.avatarColor(for: message.sender)
            senderAvatarInitials.text = Theme.initials(for: message.senderDisplayName)
            currentAvatarMxc = senderAvatarMxc
            if let avMxc = senderAvatarMxc, !avMxc.isEmpty {
                MatrixClient.shared.downloadAvatar(mxcUrl: avMxc) { [weak self] data in
                    guard let strongSelf = self, strongSelf.currentAvatarMxc == avMxc else {
                        return
                    }
                    if let avBytes = data, let avImg = UIImage(data: avBytes) {
                        strongSelf.senderAvatarImageView.image = avImg
                        strongSelf.senderAvatarImageView.isHidden = false
                    }
                }
            }

            bubbleView.backgroundColor = Theme.incomingBubble
            senderLabel.text = message.senderDisplayName
            senderLabel.isHidden = false
            senderLabel.textColor = Theme.textSecondary
            bodyLabel.textColor = message.isDecrypted ? Theme.textPrimary : Theme.warning
            metaLabel.textColor = Theme.textSecondary
            mediaCardButton.backgroundColor = Theme.isDarkMode
                ? UIColor(white: 1.0, alpha: 0.12)
                : UIColor(white: 0.0, alpha: 0.06)
            mediaCardButton.setTitleColor(Theme.messengerBlue, for: .normal)
            trailingBubbleConstraint?.isActive = false
            leadingBubbleFromAvatarConstraint?.isActive = true
            metaLabel.textAlignment = .left
        }

        var parts = [Theme.formatTime(timestampMs: message.timestampMs, includeTimeForOlder: true)]
        if SessionStore.shared.showDetailedE2EEFooter() && message.isEncrypted {
            parts.append(message.isDecrypted ? "Encrypted" : "Key Missing")
        }
        if message.isOutgoing {
            switch message.sendState {
            case .sending: parts.append(isRTLPref ? "جاري الإرسال..." : "Sending...")
            case .sent: parts.append(isRTLPref ? "تم الإرسال" : "Sent")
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

// MARK: - Live Direct Voice Call Screen (SIP + RTP + VoiceProcessingIO)
final class LiveVoiceCallVC: UIViewController {
    private let displayName: String
    private let targetUri: String?
    private let isIncoming: Bool

    private let avatarView = UIView()
    private let avatarInitialsLabel = UILabel()
    private let nameLabel = UILabel()
    private let uriLabel = UILabel()
    private let statusLabel = UILabel()
    private let statsLabel = UILabel()

    private let incomingRow = UIView()
    private let answerButton = UIButton(type: .system)
    private let answerTextLabel = UILabel()
    private let declineButton = UIButton(type: .system)
    private let declineTextLabel = UILabel()

    private let activeRow = UIView()
    private let muteButton = UIButton(type: .system)
    private let muteTextLabel = UILabel()
    private let endButton = UIButton(type: .system)
    private let endTextLabel = UILabel()
    private let speakerButton = UIButton(type: .system)
    private let speakerTextLabel = UILabel()

    private var statusTimer: Timer?
    private var didStartOutgoingCall = false
    private var isMuted = false
    private var isSpeakerOn = true
    private var sawNonIdleState = false
    private var isClosing = false

    init(displayName: String, targetUri: String?, isIncoming: Bool) {
        self.displayName = displayName
        self.targetUri = targetUri
        self.isIncoming = isIncoming
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 17.0 / 255.0, green: 24.0 / 255.0, blue: 39.0 / 255.0, alpha: 1.0)
        setupCallUI()
        startStatusTimer()

        if !isIncoming {
            beginOutgoingAudioAndDial()
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission { _ in }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopStatusTimer()
    }

    deinit {
        stopStatusTimer()
    }

    private func setupCallUI() {
        let isRTL = SessionStore.shared.isRTLPreferred()

        avatarView.backgroundColor = Theme.avatarColor(for: displayName)
        avatarView.layer.cornerRadius = 48.0
        avatarView.layer.masksToBounds = true
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(avatarView)

        avatarInitialsLabel.text = Theme.initials(for: displayName)
        avatarInitialsLabel.font = UIFont.boldSystemFont(ofSize: 34.0)
        avatarInitialsLabel.textColor = UIColor.white
        avatarInitialsLabel.textAlignment = .center
        avatarInitialsLabel.translatesAutoresizingMaskIntoConstraints = false
        avatarView.addSubview(avatarInitialsLabel)

        nameLabel.text = displayName
        nameLabel.font = UIFont.boldSystemFont(ofSize: 26.0)
        nameLabel.textColor = UIColor.white
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 2
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(nameLabel)

        let rawUri = (targetUri ?? "").replacingOccurrences(of: "sip:", with: "")
        uriLabel.text = rawUri
        uriLabel.font = UIFont.systemFont(ofSize: 14.0)
        uriLabel.textColor = UIColor(white: 1.0, alpha: 0.65)
        uriLabel.textAlignment = .center
        uriLabel.lineBreakMode = .byTruncatingMiddle
        uriLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(uriLabel)

        statusLabel.text = isIncoming
            ? (isRTL ? "مكالمة صوتية واردة..." : "Incoming Voice Call...")
            : (isRTL ? "جاري الاتصال..." : "Calling...")
        statusLabel.font = UIFont.systemFont(ofSize: 18.0, weight: .medium)
        statusLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        statsLabel.text = "G.711 · VoIP"
        statsLabel.font = UIFont.systemFont(ofSize: 12.5)
        statsLabel.textColor = UIColor(white: 1.0, alpha: 0.48)
        statsLabel.textAlignment = .center
        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statsLabel)

        incomingRow.translatesAutoresizingMaskIntoConstraints = false
        incomingRow.isHidden = !isIncoming
        view.addSubview(incomingRow)

        configureCircleButton(
            answerButton,
            title: isRTL ? "رد" : "✓",
            bgColor: UIColor(red: 22.0 / 255.0, green: 163.0 / 255.0, blue: 74.0 / 255.0, alpha: 1.0),
            size: 70.0
        )
        answerButton.addTarget(self, action: #selector(handleAnswerTapped), for: .touchUpInside)
        incomingRow.addSubview(answerButton)

        answerTextLabel.text = isRTL ? "رد" : "Answer"
        answerTextLabel.font = UIFont.systemFont(ofSize: 13.0)
        answerTextLabel.textColor = UIColor.white
        answerTextLabel.textAlignment = .center
        answerTextLabel.translatesAutoresizingMaskIntoConstraints = false
        incomingRow.addSubview(answerTextLabel)

        configureCircleButton(
            declineButton,
            title: "✕",
            bgColor: UIColor(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0),
            size: 70.0
        )
        declineButton.addTarget(self, action: #selector(handleHangupTapped), for: .touchUpInside)
        incomingRow.addSubview(declineButton)

        declineTextLabel.text = isRTL ? "رفض" : "Decline"
        declineTextLabel.font = UIFont.systemFont(ofSize: 13.0)
        declineTextLabel.textColor = UIColor.white
        declineTextLabel.textAlignment = .center
        declineTextLabel.translatesAutoresizingMaskIntoConstraints = false
        incomingRow.addSubview(declineTextLabel)

        activeRow.translatesAutoresizingMaskIntoConstraints = false
        activeRow.isHidden = isIncoming
        view.addSubview(activeRow)

        configureCircleButton(
            muteButton,
            title: isRTL ? "كتم" : "Mute",
            bgColor: UIColor(white: 1.0, alpha: 0.16),
            size: 64.0
        )
        muteButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 14.0)
        muteButton.addTarget(self, action: #selector(handleMuteTapped), for: .touchUpInside)
        activeRow.addSubview(muteButton)

        muteTextLabel.text = isRTL ? "الميكروفون" : "Mic"
        muteTextLabel.font = UIFont.systemFont(ofSize: 12.5)
        muteTextLabel.textColor = UIColor(white: 1.0, alpha: 0.85)
        muteTextLabel.textAlignment = .center
        muteTextLabel.translatesAutoresizingMaskIntoConstraints = false
        activeRow.addSubview(muteTextLabel)

        configureCircleButton(
            endButton,
            title: "✕",
            bgColor: UIColor(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0),
            size: 70.0
        )
        endButton.addTarget(self, action: #selector(handleHangupTapped), for: .touchUpInside)
        activeRow.addSubview(endButton)

        endTextLabel.text = isRTL ? "إنهاء" : "End"
        endTextLabel.font = UIFont.systemFont(ofSize: 12.5)
        endTextLabel.textColor = UIColor(white: 1.0, alpha: 0.85)
        endTextLabel.textAlignment = .center
        endTextLabel.translatesAutoresizingMaskIntoConstraints = false
        activeRow.addSubview(endTextLabel)

        configureCircleButton(
            speakerButton,
            title: isRTL ? "مكبر" : "Spkr",
            bgColor: Theme.messengerBlue,
            size: 64.0
        )
        speakerButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 14.0)
        speakerButton.addTarget(self, action: #selector(handleSpeakerTapped), for: .touchUpInside)
        activeRow.addSubview(speakerButton)

        speakerTextLabel.text = isRTL ? "السماعة" : "Speaker"
        speakerTextLabel.font = UIFont.systemFont(ofSize: 12.5)
        speakerTextLabel.textColor = UIColor(white: 1.0, alpha: 0.85)
        speakerTextLabel.textAlignment = .center
        speakerTextLabel.translatesAutoresizingMaskIntoConstraints = false
        activeRow.addSubview(speakerTextLabel)

        NSLayoutConstraint.activate([
            avatarView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            avatarView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -140.0),
            avatarView.widthAnchor.constraint(equalToConstant: 96.0),
            avatarView.heightAnchor.constraint(equalToConstant: 96.0),

            avatarInitialsLabel.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            avatarInitialsLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),

            nameLabel.topAnchor.constraint(equalTo: avatarView.bottomAnchor, constant: 18.0),
            nameLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24.0),
            nameLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24.0),

            uriLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 6.0),
            uriLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24.0),
            uriLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24.0),

            statusLabel.topAnchor.constraint(equalTo: uriLabel.bottomAnchor, constant: 16.0),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24.0),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24.0),

            statsLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 6.0),
            statsLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24.0),
            statsLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24.0),

            incomingRow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            incomingRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -48.0),
            incomingRow.widthAnchor.constraint(equalToConstant: 240.0),
            incomingRow.heightAnchor.constraint(equalToConstant: 98.0),

            declineButton.leadingAnchor.constraint(equalTo: incomingRow.leadingAnchor, constant: 12.0),
            declineButton.topAnchor.constraint(equalTo: incomingRow.topAnchor),
            declineButton.widthAnchor.constraint(equalToConstant: 70.0),
            declineButton.heightAnchor.constraint(equalToConstant: 70.0),
            declineTextLabel.topAnchor.constraint(equalTo: declineButton.bottomAnchor, constant: 6.0),
            declineTextLabel.centerXAnchor.constraint(equalTo: declineButton.centerXAnchor),

            answerButton.trailingAnchor.constraint(equalTo: incomingRow.trailingAnchor, constant: -12.0),
            answerButton.topAnchor.constraint(equalTo: incomingRow.topAnchor),
            answerButton.widthAnchor.constraint(equalToConstant: 70.0),
            answerButton.heightAnchor.constraint(equalToConstant: 70.0),
            answerTextLabel.topAnchor.constraint(equalTo: answerButton.bottomAnchor, constant: 6.0),
            answerTextLabel.centerXAnchor.constraint(equalTo: answerButton.centerXAnchor),

            activeRow.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            activeRow.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -48.0),
            activeRow.widthAnchor.constraint(equalToConstant: 290.0),
            activeRow.heightAnchor.constraint(equalToConstant: 98.0),

            muteButton.leadingAnchor.constraint(equalTo: activeRow.leadingAnchor, constant: 8.0),
            muteButton.centerYAnchor.constraint(equalTo: endButton.centerYAnchor),
            muteButton.widthAnchor.constraint(equalToConstant: 64.0),
            muteButton.heightAnchor.constraint(equalToConstant: 64.0),
            muteTextLabel.topAnchor.constraint(equalTo: endButton.bottomAnchor, constant: 6.0),
            muteTextLabel.centerXAnchor.constraint(equalTo: muteButton.centerXAnchor),

            endButton.centerXAnchor.constraint(equalTo: activeRow.centerXAnchor),
            endButton.topAnchor.constraint(equalTo: activeRow.topAnchor),
            endButton.widthAnchor.constraint(equalToConstant: 70.0),
            endButton.heightAnchor.constraint(equalToConstant: 70.0),
            endTextLabel.topAnchor.constraint(equalTo: endButton.bottomAnchor, constant: 6.0),
            endTextLabel.centerXAnchor.constraint(equalTo: endButton.centerXAnchor),

            speakerButton.trailingAnchor.constraint(equalTo: activeRow.trailingAnchor, constant: -8.0),
            speakerButton.centerYAnchor.constraint(equalTo: endButton.centerYAnchor),
            speakerButton.widthAnchor.constraint(equalToConstant: 64.0),
            speakerButton.heightAnchor.constraint(equalToConstant: 64.0),
            speakerTextLabel.topAnchor.constraint(equalTo: endButton.bottomAnchor, constant: 6.0),
            speakerTextLabel.centerXAnchor.constraint(equalTo: speakerButton.centerXAnchor)
        ])
    }

    private func configureCircleButton(_ button: UIButton, title: String, bgColor: UIColor, size: CGFloat) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(UIColor.white, for: .normal)
        button.titleLabel?.font = UIFont.boldSystemFont(ofSize: 22.0)
        button.backgroundColor = bgColor
        button.layer.cornerRadius = size * 0.5
        button.layer.masksToBounds = true
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    private func activateVoiceAudioSession(completion: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let strongSelf = self else {
                    return
                }
                if !granted {
                    let isRTL = SessionStore.shared.isRTLPreferred()
                    strongSelf.statusLabel.text = isRTL
                        ? "الرجاء تفعيل إذن الميكروفون من الإعدادات"
                        : "Microphone permission required"
                    completion(false)
                    return
                }
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playAndRecord, options: [.defaultToSpeaker, .allowBluetooth])
                    try session.setPreferredSampleRate(8000.0)
                    try session.setPreferredIOBufferDuration(0.02)
                    try session.setActive(true)
                    try session.overrideOutputAudioPort(strongSelf.isSpeakerOn ? .speaker : .none)
                } catch {
                    // Best-effort configuration on older iOS 9 hardware
                }
                completion(true)
            }
        }
    }

    private func beginOutgoingAudioAndDial() {
        guard !didStartOutgoingCall, let target = targetUri, !target.isEmpty else {
            return
        }
        didStartOutgoingCall = true
        activateVoiceAudioSession { [weak self] ok in
            guard let strongSelf = self, ok else {
                return
            }
            let res = sip_engine_start_call(target)
            if res == 0 {
                let isRTL = SessionStore.shared.isRTLPreferred()
                strongSelf.statusLabel.text = isRTL
                    ? "تأكد أن حساب SIP متصل بالإنترنت أولاً"
                    : "SIP account not registered yet"
            }
        }
    }

    @objc private func handleAnswerTapped() {
        activateVoiceAudioSession { [weak self] ok in
            guard let strongSelf = self, ok else {
                return
            }
            _ = sip_engine_answer_call()
            strongSelf.incomingRow.isHidden = true
            strongSelf.activeRow.isHidden = false
        }
    }

    @objc private func handleMuteTapped() {
        isMuted = !isMuted
        sip_engine_set_muted(isMuted ? 1 : 0)
        muteButton.backgroundColor = isMuted ? Theme.danger : UIColor(white: 1.0, alpha: 0.16)
    }

    @objc private func handleSpeakerTapped() {
        isSpeakerOn = !isSpeakerOn
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(isSpeakerOn ? .speaker : .none)
        speakerButton.backgroundColor = isSpeakerOn ? Theme.messengerBlue : UIColor(white: 1.0, alpha: 0.16)
    }

    @objc private func handleHangupTapped() {
        if isClosing {
            return
        }
        isClosing = true
        stopStatusTimer()
        sip_engine_hangup_or_decline()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        dismiss(animated: true, completion: nil)
    }

    private func startStatusTimer() {
        stopStatusTimer()
        statusTimer = Timer.scheduledTimer(
            timeInterval: 0.4,
            target: self,
            selector: #selector(handleStatusTick),
            userInfo: nil,
            repeats: true
        )
    }

    private func stopStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = nil
    }

    @objc private func handleStatusTick() {
        var st = SipCallStatus()
        sip_engine_get_status(&st)
        let isRTL = SessionStore.shared.isRTLPreferred()

        let remoteStr = withUnsafePointer(to: &st.remote_uri) { ptr -> String in
            return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                return String(cString: $0)
            }
        }
        let cleanedRemote = remoteStr.replacingOccurrences(of: "sip:", with: "")
        if !cleanedRemote.isEmpty && (uriLabel.text ?? "").isEmpty {
            uriLabel.text = cleanedRemote
        }

        let statusText = withUnsafePointer(to: &st.status_text) { ptr -> String in
            return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                return String(cString: $0)
            }
        }

        if st.call_state != 0 {
            sawNonIdleState = true
        }

        incomingRow.isHidden = (st.call_state != 3)
        activeRow.isHidden = (st.call_state == 3)

        switch st.call_state {
        case 1:
            statusLabel.text = isRTL ? "جاري الطلب..." : "Dialing..."
        case 2:
            statusLabel.text = isRTL ? "يرن الآن..." : "Ringing..."
        case 3:
            statusLabel.text = isRTL ? "مكالمة واردة..." : "Incoming Call..."
        case 4:
            let mins = Int(st.call_duration_sec) / 60
            let secs = Int(st.call_duration_sec) % 60
            statusLabel.text = String(format: "%02d:%02d", mins, secs)
            statsLabel.text = "G.711 · ↓\(st.rx_packets) ↑\(st.tx_packets)"
        case 5:
            statusLabel.text = isRTL ? "انتهت المكالمة" : "Call Ended"
            if !statusText.isEmpty {
                statsLabel.text = statusText
            }
            scheduleAutoDismiss()
        default:
            if !statusText.isEmpty {
                statsLabel.text = statusText
            }
            if sawNonIdleState {
                statusLabel.text = isRTL ? "انتهت المكالمة" : "Call Ended"
                scheduleAutoDismiss()
            }
        }
    }

    private func scheduleAutoDismiss() {
        if isClosing {
            return
        }
        isClosing = true
        stopStatusTimer()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.dismiss(animated: true, completion: nil)
        }
    }
}

// MARK: - Cloud Browser Live Messenger Call Screen (Remote Chrome + CDP Auto-Control + Two-Way TLS Audio)
final class CloudBrowserVC: UIViewController {
    private let roomName: String
    private let initialUid: String?
    private let callMode: String
    private let isIncomingCall: Bool
    private let baseURL: String
    private let token: String

    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let audioStatusLabel = UILabel()
    private let toggleScreenButton = UIButton(type: .system)
    private let typeButton = UIButton(type: .system)

    private let screenImageView = UIImageView()
    private let loadingLabel = UILabel()

    // Native Call Overlay (shown during active/dialing/incoming calls; auto-hides for login/2FA)
    private let callOverlayView = UIView()
    private let callAvatarView = UIView()
    private let callAvatarLabel = UILabel()
    private let callNameLabel = UILabel()
    private let callStateLabel = UILabel()
    private let incomingActionsRow = UIView()
    private let answerCallButton = UIButton(type: .system)
    private let declineCallButton = UIButton(type: .system)
    private let loginTriggerButton = UIButton(type: .system)

    private let bottomBar = UIView()
    private let muteButton = UIButton(type: .system)
    private let speakerButton = UIButton(type: .system)
    private let scrollUpButton = UIButton(type: .system)
    private let scrollDownButton = UIButton(type: .system)
    private let backspaceButton = UIButton(type: .system)
    private let redialButton = UIButton(type: .system)

    private var frameTimer: Timer?
    private var audioPollTimer: Timer?
    private var cloudStatusTimer: Timer?
    private var isFetchingFrame = false
    private var isFetchingStatus = false
    private var failedStatusCount = 0
    private var isMuted = false
    private var isSpeakerOn = true
    private var isScreenMode = false
    private var didPromptAutoLogin = false
    private var currentPageStatus = "starting"

    init(roomName: String, initialUid: String?, callMode: String = "audio", isIncomingCall: Bool = false) {
        self.roomName = roomName
        self.initialUid = initialUid
        self.callMode = callMode
        self.isIncomingCall = isIncomingCall
        self.baseURL = SessionStore.shared.loadCloudBrowserURL() ?? ""
        self.token = SessionStore.shared.loadCloudBrowserToken()
        self.isScreenMode = (initialUid == nil && !isIncomingCall)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
        setupCloudBrowserUI()
        applyScreenModeVisibility()

        guard !baseURL.isEmpty else {
            let isRTL = SessionStore.shared.isRTLPreferred()
            loadingLabel.text = isRTL ? "لم يتم ضبط المتصفح السحابي في الإعدادات" : "Cloud Browser not configured"
            callStateLabel.text = loadingLabel.text
            return
        }

        UIApplication.shared.isIdleTimerDisabled = true
        if !isIncomingCall {
            if let uid = initialUid, !uid.isEmpty {
                MatrixClient.shared.triggerCloudBrowserCall(
                    baseURL: baseURL,
                    token: token,
                    recipientUid: uid,
                    mode: callMode,
                    autoDial: true
                ) { _ in }
            }
        } else {
            currentPageStatus = "incoming_call"
            updateStatusUI(status: "incoming_call", callerName: roomName, autoDialState: "idle")
        }
        startLiveAudioAndPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        teardownCloudSession()
    }

    deinit {
        teardownCloudSession()
    }

    private func setupCloudBrowserUI() {
        let isRTL = SessionStore.shared.isRTLPreferred()

        topBar.backgroundColor = UIColor(red: 17.0 / 255.0, green: 24.0 / 255.0, blue: 39.0 / 255.0, alpha: 1.0)
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        closeButton.setTitle(isRTL ? "إنهاء وإغلاق" : "End", for: .normal)
        closeButton.setTitleColor(UIColor.white, for: .normal)
        closeButton.backgroundColor = Theme.danger
        closeButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.0)
        closeButton.layer.cornerRadius = 8.0
        closeButton.contentEdgeInsets = UIEdgeInsets(top: 6.0, left: 10.0, bottom: 6.0, right: 10.0)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(handleCloseTapped), for: .touchUpInside)
        topBar.addSubview(closeButton)

        titleLabel.text = roomName
        titleLabel.font = UIFont.boldSystemFont(ofSize: 15.0)
        titleLabel.textColor = UIColor.white
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(titleLabel)

        audioStatusLabel.text = isRTL ? "جاري ربط الصوت..." : "Connecting Voice..."
        audioStatusLabel.font = UIFont.systemFont(ofSize: 11.5)
        audioStatusLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
        audioStatusLabel.textAlignment = .center
        audioStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(audioStatusLabel)

        toggleScreenButton.setTitle(isRTL ? "الشاشة 🖥" : "Screen 🖥", for: .normal)
        toggleScreenButton.setTitleColor(UIColor.white, for: .normal)
        toggleScreenButton.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        toggleScreenButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 12.5)
        toggleScreenButton.layer.cornerRadius = 8.0
        toggleScreenButton.contentEdgeInsets = UIEdgeInsets(top: 6.0, left: 8.0, bottom: 6.0, right: 8.0)
        toggleScreenButton.translatesAutoresizingMaskIntoConstraints = false
        toggleScreenButton.addTarget(self, action: #selector(handleToggleScreenTapped), for: .touchUpInside)
        topBar.addSubview(toggleScreenButton)

        typeButton.setTitle(isRTL ? "⌨️" : "⌨️", for: .normal)
        typeButton.setTitleColor(UIColor.white, for: .normal)
        typeButton.backgroundColor = Theme.messengerBlue
        typeButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.0)
        typeButton.layer.cornerRadius = 8.0
        typeButton.contentEdgeInsets = UIEdgeInsets(top: 6.0, left: 10.0, bottom: 6.0, right: 10.0)
        typeButton.translatesAutoresizingMaskIntoConstraints = false
        typeButton.addTarget(self, action: #selector(handleTypeTapped), for: .touchUpInside)
        topBar.addSubview(typeButton)

        screenImageView.backgroundColor = UIColor.black
        screenImageView.contentMode = .scaleAspectFit
        screenImageView.isUserInteractionEnabled = true
        screenImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(screenImageView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScreenTap(_:)))
        screenImageView.addGestureRecognizer(tap)

        loadingLabel.text = isRTL ? "جاري تشغيل متصفح ماسنجر السحابي..." : "Starting Cloud Messenger..."
        loadingLabel.font = UIFont.systemFont(ofSize: 15.0)
        loadingLabel.textColor = UIColor(white: 1.0, alpha: 0.75)
        loadingLabel.textAlignment = .center
        loadingLabel.numberOfLines = 2
        loadingLabel.translatesAutoresizingMaskIntoConstraints = false
        screenImageView.addSubview(loadingLabel)

        // Native Call Overlay UI
        callOverlayView.backgroundColor = UIColor(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 1.0)
        callOverlayView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(callOverlayView)

        callAvatarView.backgroundColor = Theme.avatarColor(for: roomName)
        callAvatarView.layer.cornerRadius = 52.0
        callAvatarView.layer.masksToBounds = true
        callAvatarView.translatesAutoresizingMaskIntoConstraints = false
        callOverlayView.addSubview(callAvatarView)

        callAvatarLabel.text = Theme.initials(for: roomName)
        callAvatarLabel.font = UIFont.boldSystemFont(ofSize: 36.0)
        callAvatarLabel.textColor = UIColor.white
        callAvatarLabel.textAlignment = .center
        callAvatarLabel.translatesAutoresizingMaskIntoConstraints = false
        callAvatarView.addSubview(callAvatarLabel)

        callNameLabel.text = roomName
        callNameLabel.font = UIFont.boldSystemFont(ofSize: 26.0)
        callNameLabel.textColor = UIColor.white
        callNameLabel.textAlignment = .center
        callNameLabel.numberOfLines = 2
        callNameLabel.translatesAutoresizingMaskIntoConstraints = false
        callOverlayView.addSubview(callNameLabel)

        callStateLabel.text = isIncomingCall
            ? (isRTL ? "مكالمة ماسنجر واردة..." : "Incoming Messenger Call...")
            : (isRTL ? "جاري الاتصال التلقائي بماسنجر..." : "Auto-Dialing Messenger...")
        callStateLabel.font = UIFont.systemFont(ofSize: 17.0, weight: .medium)
        callStateLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
        callStateLabel.textAlignment = .center
        callStateLabel.numberOfLines = 2
        callStateLabel.translatesAutoresizingMaskIntoConstraints = false
        callOverlayView.addSubview(callStateLabel)

        incomingActionsRow.translatesAutoresizingMaskIntoConstraints = false
        incomingActionsRow.isHidden = !isIncomingCall
        callOverlayView.addSubview(incomingActionsRow)

        answerCallButton.setTitle(isRTL ? "رد على المكالمة ✓" : "Answer ✓", for: .normal)
        answerCallButton.setTitleColor(UIColor.white, for: .normal)
        answerCallButton.backgroundColor = UIColor(red: 22.0 / 255.0, green: 163.0 / 255.0, blue: 74.0 / 255.0, alpha: 1.0)
        answerCallButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16.0)
        answerCallButton.layer.cornerRadius = 24.0
        answerCallButton.translatesAutoresizingMaskIntoConstraints = false
        answerCallButton.addTarget(self, action: #selector(handleAnswerCallTapped), for: .touchUpInside)
        incomingActionsRow.addSubview(answerCallButton)

        declineCallButton.setTitle(isRTL ? "رفض ✕" : "Decline ✕", for: .normal)
        declineCallButton.setTitleColor(UIColor.white, for: .normal)
        declineCallButton.backgroundColor = Theme.danger
        declineCallButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16.0)
        declineCallButton.layer.cornerRadius = 24.0
        declineCallButton.translatesAutoresizingMaskIntoConstraints = false
        declineCallButton.addTarget(self, action: #selector(handleCloseTapped), for: .touchUpInside)
        incomingActionsRow.addSubview(declineCallButton)

        loginTriggerButton.setTitle(isRTL ? "تسجيل دخول فيسبوك تلقائياً 🔑" : "Auto-Login to Facebook 🔑", for: .normal)
        loginTriggerButton.setTitleColor(UIColor.white, for: .normal)
        loginTriggerButton.backgroundColor = Theme.messengerBlue
        loginTriggerButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 15.0)
        loginTriggerButton.layer.cornerRadius = 20.0
        loginTriggerButton.contentEdgeInsets = UIEdgeInsets(top: 10.0, left: 18.0, bottom: 10.0, right: 18.0)
        loginTriggerButton.translatesAutoresizingMaskIntoConstraints = false
        loginTriggerButton.isHidden = true
        loginTriggerButton.addTarget(self, action: #selector(handleAutoLoginButtonTapped), for: .touchUpInside)
        callOverlayView.addSubview(loginTriggerButton)

        bottomBar.backgroundColor = UIColor(red: 17.0 / 255.0, green: 24.0 / 255.0, blue: 39.0 / 255.0, alpha: 1.0)
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)

        configureActionPill(muteButton, title: isRTL ? "كتم 🎙️" : "Mute 🎙️", color: UIColor(white: 1.0, alpha: 0.16))
        muteButton.addTarget(self, action: #selector(handleMuteTapped), for: .touchUpInside)

        configureActionPill(speakerButton, title: isRTL ? "مكبر 🔊" : "Speaker 🔊", color: Theme.messengerBlue)
        speakerButton.addTarget(self, action: #selector(handleSpeakerTapped), for: .touchUpInside)

        configureActionPill(scrollUpButton, title: "↑", color: UIColor(white: 1.0, alpha: 0.16))
        scrollUpButton.addTarget(self, action: #selector(handleScrollUpTapped), for: .touchUpInside)

        configureActionPill(scrollDownButton, title: "↓", color: UIColor(white: 1.0, alpha: 0.16))
        scrollDownButton.addTarget(self, action: #selector(handleScrollDownTapped), for: .touchUpInside)

        configureActionPill(backspaceButton, title: "⌫", color: UIColor(white: 1.0, alpha: 0.16))
        backspaceButton.addTarget(self, action: #selector(handleBackspaceTapped), for: .touchUpInside)

        configureActionPill(redialButton, title: isRTL ? "إعادة 📞" : "Dial 📞", color: UIColor(red: 22.0 / 255.0, green: 163.0 / 255.0, blue: 74.0 / 255.0, alpha: 1.0))
        redialButton.addTarget(self, action: #selector(handleRedialTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            muteButton, speakerButton, scrollUpButton, scrollDownButton, backspaceButton, redialButton
        ])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 8.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(stack)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 68.0),

            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12.0),
            closeButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8.0),

            typeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12.0),
            typeButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8.0),

            toggleScreenButton.trailingAnchor.constraint(equalTo: typeButton.leadingAnchor, constant: -6.0),
            toggleScreenButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -8.0),

            titleLabel.topAnchor.constraint(equalTo: topBar.topAnchor, constant: 22.0),
            titleLabel.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 6.0),
            titleLabel.trailingAnchor.constraint(equalTo: toggleScreenButton.leadingAnchor, constant: -6.0),

            audioStatusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1.0),
            audioStatusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            audioStatusLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 56.0),

            stack.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 10.0),
            stack.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -10.0),
            stack.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: 8.0),
            stack.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor, constant: -8.0),

            screenImageView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            screenImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            screenImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            screenImageView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            loadingLabel.centerXAnchor.constraint(equalTo: screenImageView.centerXAnchor),
            loadingLabel.centerYAnchor.constraint(equalTo: screenImageView.centerYAnchor),
            loadingLabel.leadingAnchor.constraint(equalTo: screenImageView.leadingAnchor, constant: 20.0),
            loadingLabel.trailingAnchor.constraint(equalTo: screenImageView.trailingAnchor, constant: -20.0),

            callOverlayView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            callOverlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            callOverlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            callOverlayView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            callAvatarView.centerXAnchor.constraint(equalTo: callOverlayView.centerXAnchor),
            callAvatarView.centerYAnchor.constraint(equalTo: callOverlayView.centerYAnchor, constant: -90.0),
            callAvatarView.widthAnchor.constraint(equalToConstant: 104.0),
            callAvatarView.heightAnchor.constraint(equalToConstant: 104.0),

            callAvatarLabel.centerXAnchor.constraint(equalTo: callAvatarView.centerXAnchor),
            callAvatarLabel.centerYAnchor.constraint(equalTo: callAvatarView.centerYAnchor),

            callNameLabel.topAnchor.constraint(equalTo: callAvatarView.bottomAnchor, constant: 18.0),
            callNameLabel.leadingAnchor.constraint(equalTo: callOverlayView.leadingAnchor, constant: 24.0),
            callNameLabel.trailingAnchor.constraint(equalTo: callOverlayView.trailingAnchor, constant: -24.0),

            callStateLabel.topAnchor.constraint(equalTo: callNameLabel.bottomAnchor, constant: 10.0),
            callStateLabel.leadingAnchor.constraint(equalTo: callOverlayView.leadingAnchor, constant: 24.0),
            callStateLabel.trailingAnchor.constraint(equalTo: callOverlayView.trailingAnchor, constant: -24.0),

            incomingActionsRow.topAnchor.constraint(equalTo: callStateLabel.bottomAnchor, constant: 28.0),
            incomingActionsRow.centerXAnchor.constraint(equalTo: callOverlayView.centerXAnchor),
            incomingActionsRow.widthAnchor.constraint(equalToConstant: 300.0),
            incomingActionsRow.heightAnchor.constraint(equalToConstant: 50.0),

            declineCallButton.leadingAnchor.constraint(equalTo: incomingActionsRow.leadingAnchor),
            declineCallButton.topAnchor.constraint(equalTo: incomingActionsRow.topAnchor),
            declineCallButton.bottomAnchor.constraint(equalTo: incomingActionsRow.bottomAnchor),
            declineCallButton.widthAnchor.constraint(equalToConstant: 130.0),

            answerCallButton.trailingAnchor.constraint(equalTo: incomingActionsRow.trailingAnchor),
            answerCallButton.topAnchor.constraint(equalTo: incomingActionsRow.topAnchor),
            answerCallButton.bottomAnchor.constraint(equalTo: incomingActionsRow.bottomAnchor),
            answerCallButton.widthAnchor.constraint(equalToConstant: 154.0),

            loginTriggerButton.topAnchor.constraint(equalTo: callStateLabel.bottomAnchor, constant: 22.0),
            loginTriggerButton.centerXAnchor.constraint(equalTo: callOverlayView.centerXAnchor)
        ])
    }

    private func applyScreenModeVisibility() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        callOverlayView.isHidden = isScreenMode
        if isScreenMode {
            toggleScreenButton.setTitle(isRTL ? "المكالمة 📞" : "Call UI 📞", for: .normal)
            toggleScreenButton.backgroundColor = Theme.messengerBlue
        } else {
            toggleScreenButton.setTitle(isRTL ? "الشاشة 🖥" : "Screen 🖥", for: .normal)
            toggleScreenButton.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        }
    }

    private func configureActionPill(_ button: UIButton, title: String, color: UIColor) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(UIColor.white, for: .normal)
        button.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.0)
        button.backgroundColor = color
        button.layer.cornerRadius = 8.0
        button.layer.masksToBounds = true
    }

    private func startLiveAudioAndPolling() {
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let strongSelf = self else {
                    return
                }
                if granted {
                    let session = AVAudioSession.sharedInstance()
                    do {
                        try session.setCategory(.playAndRecord, options: [.defaultToSpeaker, .allowBluetooth])
                        try session.setPreferredSampleRate(8000.0)
                        try session.setPreferredIOBufferDuration(0.02)
                        try session.setActive(true)
                        try session.overrideOutputAudioPort(strongSelf.isSpeakerOn ? .speaker : .none)
                    } catch {
                        // Best effort on iOS 9
                    }
                    _ = cloud_audio_start(strongSelf.baseURL, strongSelf.token)
                } else {
                    let isRTL = SessionStore.shared.isRTLPreferred()
                    strongSelf.audioStatusLabel.text = isRTL ? "الرجاء تفعيل الميكروفون من الإعدادات" : "Mic Permission Needed"
                }
            }
        }

        frameTimer?.invalidate()
        frameTimer = Timer.scheduledTimer(
            timeInterval: 0.65,
            target: self,
            selector: #selector(handleFrameTick),
            userInfo: nil,
            repeats: true
        )

        audioPollTimer?.invalidate()
        audioPollTimer = Timer.scheduledTimer(
            timeInterval: 1.2,
            target: self,
            selector: #selector(handleAudioStatusTick),
            userInfo: nil,
            repeats: true
        )

        cloudStatusTimer?.invalidate()
        cloudStatusTimer = Timer.scheduledTimer(
            timeInterval: 2.5,
            target: self,
            selector: #selector(handleCloudStatusTick),
            userInfo: nil,
            repeats: true
        )

        handleFrameTick()
        handleCloudStatusTick()
    }

    private func teardownCloudSession() {
        frameTimer?.invalidate()
        frameTimer = nil
        audioPollTimer?.invalidate()
        audioPollTimer = nil
        cloudStatusTimer?.invalidate()
        cloudStatusTimer = nil
        cloud_audio_stop()
        UIApplication.shared.isIdleTimerDisabled = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func handleFrameTick() {
        if !isScreenMode || isFetchingFrame || baseURL.isEmpty {
            return
        }
        isFetchingFrame = true
        MatrixClient.shared.fetchCloudBrowserScreen(baseURL: baseURL, token: token) { [weak self] data in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isFetchingFrame = false
            if let jpegData = data, let img = UIImage(data: jpegData) {
                strongSelf.screenImageView.image = img
                strongSelf.loadingLabel.isHidden = true
            } else if strongSelf.screenImageView.image == nil {
                let isRTL = SessionStore.shared.isRTLPreferred()
                strongSelf.loadingLabel.isHidden = false
                strongSelf.loadingLabel.text = isRTL
                    ? "جاري إيقاظ السيرفر السحابي...\n(يستغرق 30–50 ثانية في الخطة المجانية)"
                    : "Waking up cloud server...\n(takes 30-50s on free plan)"
            }
        }
    }

    @objc private func handleCloudStatusTick() {
        if isFetchingStatus || baseURL.isEmpty {
            return
        }
        isFetchingStatus = true
        MatrixClient.shared.fetchCloudBrowserStatus(baseURL: baseURL, token: token) { [weak self] ok, status, callerName, autoDialState in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isFetchingStatus = false
            if ok {
                strongSelf.failedStatusCount = 0
                strongSelf.updateStatusUI(status: status, callerName: callerName, autoDialState: autoDialState)
            } else if status == "unauthorized" {
                strongSelf.failedStatusCount += 1
                let isRTL = SessionStore.shared.isRTLPreferred()
                strongSelf.loadingLabel.isHidden = false
                strongSelf.loadingLabel.text = isRTL
                    ? "رمز الحماية غير مطابق (401).\nانسخ قيمة BRIDGE_TOKEN من Render\nأو احذفها مؤقتاً من Environment."
                    : "Token mismatch (HTTP 401).\nCopy BRIDGE_TOKEN from Render Environment\ninto app settings."
                strongSelf.callStateLabel.textColor = Theme.danger
                strongSelf.callStateLabel.text = isRTL ? "خطأ في رمز الحماية (401)" : "Auth failed (401 token mismatch)"
            } else {
                strongSelf.failedStatusCount += 1
                if strongSelf.failedStatusCount >= 3 {
                    let isRTL = SessionStore.shared.isRTLPreferred()
                    strongSelf.loadingLabel.isHidden = false
                    strongSelf.loadingLabel.text = isRTL
                        ? "السيرفر السحابي لا يستجيب بعد.\nافتح dashboard.render.com للتأكد أن الخدمة Live."
                        : "Cloud server not responding yet.\nCheck dashboard.render.com to confirm it is Live."
                    strongSelf.callStateLabel.textColor = Theme.warning
                    strongSelf.callStateLabel.text = isRTL ? "السيرفر غير جاهز أو قيد الإقلاع..." : "Server offline or waking up..."
                }
            }
        }
    }

    private func updateStatusUI(status: String, callerName: String, autoDialState: String) {
        currentPageStatus = status
        let isRTL = SessionStore.shared.isRTLPreferred()

        if !callerName.isEmpty && callNameLabel.text == "Messenger Cloud" {
            callNameLabel.text = callerName
            titleLabel.text = callerName
            callAvatarLabel.text = Theme.initials(for: callerName)
        }

        incomingActionsRow.isHidden = (status != "incoming_call")
        loginTriggerButton.isHidden = (status != "needs_login")

        switch status {
        case "needs_login":
            callStateLabel.textColor = Theme.warning
            callStateLabel.text = isRTL
                ? "يلزم تسجيل الدخول لحساب فيسبوك مرة واحدة"
                : "Facebook Login Required (Once)"
            if !didPromptAutoLogin && presentedViewController == nil {
                didPromptAutoLogin = true
                presentAutoLoginPrompt()
            }
        case "needs_2fa":
            callStateLabel.textColor = Theme.warning
            callStateLabel.text = isRTL
                ? "الرجاء تأكيد التحقق بخطوتين (2FA) على الشاشة"
                : "Please approve 2FA check on screen"
            if !isScreenMode {
                isScreenMode = true
                applyScreenModeVisibility()
                handleFrameTick()
            }
        case "incoming_call":
            callStateLabel.textColor = UIColor(red: 74.0 / 255.0, green: 222.0 / 255.0, blue: 128.0 / 255.0, alpha: 1.0)
            callStateLabel.text = isRTL ? "مكالمة واردة على ماسنجر!" : "Incoming Messenger Call!"
        case "ringing":
            callStateLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
            callStateLabel.text = isRTL ? "يرن الآن... 🔔" : "Ringing... 🔔"
        case "in_call":
            callStateLabel.textColor = UIColor(red: 74.0 / 255.0, green: 222.0 / 255.0, blue: 128.0 / 255.0, alpha: 1.0)
            callStateLabel.text = isRTL ? "المكالمة متصلة بالصوت ✅" : "Call Connected ✅"
        default:
            callStateLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
            if autoDialState == "dialing" {
                callStateLabel.text = isRTL ? "جاري فتح المحادثة والاتصال تلقائياً..." : "Auto-dialing friend on Messenger..."
            } else if autoDialState == "clicked" {
                callStateLabel.text = isRTL ? "تم طلب المكالمة، بانتظار الرد..." : "Call started, waiting for answer..."
            } else {
                callStateLabel.text = isRTL ? "ماسنجر جاهز ✅" : "Messenger Ready ✅"
            }
        }
    }

    @objc private func handleAudioStatusTick() {
        var st = CloudAudioStatus()
        cloud_audio_get_status(&st)
        let isRTL = SessionStore.shared.isRTLPreferred()
        let txt = withUnsafePointer(to: &st.status_text) { ptr -> String in
            return ptr.withMemoryRebound(to: CChar.self, capacity: 256) {
                return String(cString: $0)
            }
        }
        switch st.state {
        case 2:
            audioStatusLabel.textColor = UIColor(red: 74.0 / 255.0, green: 222.0 / 255.0, blue: 128.0 / 255.0, alpha: 1.0)
            audioStatusLabel.text = isRTL
                ? "الصوت مباشر ✅ · ↓\(st.rx_frames) ↑\(st.tx_frames)"
                : "Live Audio ✅ · ↓\(st.rx_frames) ↑\(st.tx_frames)"
        case 3:
            audioStatusLabel.textColor = Theme.danger
            audioStatusLabel.text = txt.isEmpty ? (isRTL ? "تعذر ربط الصوت" : "Audio Error") : txt
        default:
            audioStatusLabel.textColor = UIColor(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0, alpha: 1.0)
            audioStatusLabel.text = txt.isEmpty ? (isRTL ? "جاري ربط الصوت..." : "Connecting...") : txt
        }
    }

    @objc private func handleToggleScreenTapped() {
        isScreenMode = !isScreenMode
        applyScreenModeVisibility()
        if isScreenMode {
            handleFrameTick()
        }
    }

    @objc private func handleAutoLoginButtonTapped() {
        presentAutoLoginPrompt()
    }

    private func presentAutoLoginPrompt() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        let alert = UIAlertController(
            title: isRTL ? "تسجيل دخول فيسبوك للمكالمات" : "Facebook Login for Calls",
            message: isRTL
                ? "أدخل بريد/رقم فيسبوك وكلمة المرور ليدخل المتصفح السحابي تلقائياً ويحفظ الجلسة."
                : "Enter your Facebook email/phone and password so Cloud Messenger logs in automatically.",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = isRTL ? "البريد الإلكتروني أو رقم الهاتف" : "Email or Phone"
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.keyboardType = .emailAddress
        }
        alert.addTextField { tf in
            tf.placeholder = isRTL ? "كلمة المرور" : "Password"
            tf.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: isRTL ? "دخول تلقائي الآن" : "Auto-Login Now", style: .default) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let email = alert.textFields?[0].text ?? ""
            let pass = alert.textFields?[1].text ?? ""
            guard !pass.isEmpty else {
                return
            }
            strongSelf.callStateLabel.text = isRTL ? "جاري تسجيل الدخول تلقائياً..." : "Logging in automatically..."
            MatrixClient.shared.sendCloudBrowserLogin(
                baseURL: strongSelf.baseURL,
                token: strongSelf.token,
                email: email,
                password: pass
            ) { ok, newStatus in
                if ok && newStatus != "needs_login" && newStatus != "needs_2fa" {
                    if let uid = strongSelf.initialUid, !uid.isEmpty {
                        MatrixClient.shared.triggerCloudBrowserCall(
                            baseURL: strongSelf.baseURL,
                            token: strongSelf.token,
                            recipientUid: uid,
                            mode: strongSelf.callMode,
                            autoDial: true
                        ) { _ in }
                    }
                } else {
                    strongSelf.updateStatusUI(status: newStatus.isEmpty ? "needs_login" : newStatus, callerName: "", autoDialState: "idle")
                }
            }
        })
        alert.addAction(UIAlertAction(title: isRTL ? "إدخال يدوياً على الشاشة" : "Type on Screen", style: .default) { [weak self] _ in
            self?.isScreenMode = true
            self?.applyScreenModeVisibility()
            self?.handleFrameTick()
        })
        alert.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    @objc private func handleAnswerCallTapped() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        callStateLabel.text = isRTL ? "جاري الرد على المكالمة..." : "Answering..."
        MatrixClient.shared.sendCloudBrowserAnswer(baseURL: baseURL, token: token) { [weak self] _ in
            self?.handleCloudStatusTick()
        }
    }

    @objc private func handleScreenTap(_ recognizer: UITapGestureRecognizer) {
        let viewW = screenImageView.bounds.width
        let viewH = screenImageView.bounds.height
        if viewW <= 0 || viewH <= 0 {
            return
        }
        let imgSize = screenImageView.image?.size ?? CGSize(width: 800.0, height: 540.0)
        let imgW: CGFloat = imgSize.width > 0 ? imgSize.width : 800.0
        let imgH: CGFloat = imgSize.height > 0 ? imgSize.height : 540.0
        let scale = min(viewW / imgW, viewH / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let offX = (viewW - drawW) * 0.5
        let offY = (viewH - drawH) * 0.5

        let pt = recognizer.location(in: screenImageView)
        if pt.x >= offX && pt.x <= offX + drawW && pt.y >= offY && pt.y <= offY + drawH {
            let maxX = max(0, Int(imgW) - 1)
            let maxY = max(0, Int(imgH) - 1)
            let tx = max(0, min(maxX, Int(((pt.x - offX) / drawW) * imgW)))
            let ty = max(0, min(maxY, Int(((pt.y - offY) / drawH) * imgH)))
            MatrixClient.shared.sendCloudBrowserInput(
                baseURL: baseURL,
                token: token,
                payload: ["action": "click", "x": tx, "y": ty]
            ) { [weak self] _ in
                self?.handleFrameTick()
            }
        }
    }

    @objc private func handleTypeTapped() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        if !isScreenMode {
            isScreenMode = true
            applyScreenModeVisibility()
            handleFrameTick()
        }
        let alert = UIAlertController(
            title: isRTL ? "إرسال نص للمتصفح السحابي" : "Send Text to Cloud Browser",
            message: isRTL ? "اضغط داخل الحقل على الشاشة أولاً ثم اكتب هنا." : "Tap an input box on the screen first, then type here.",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = isRTL ? "اكتب هنا..." : "Type here..."
        }
        alert.addAction(UIAlertAction(title: isRTL ? "إرسال + Enter" : "Send + Enter", style: .default) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let text = alert.textFields?.first?.text ?? ""
            MatrixClient.shared.sendCloudBrowserInput(
                baseURL: strongSelf.baseURL,
                token: strongSelf.token,
                payload: ["action": "type", "text": text, "submit": true]
            )
        })
        alert.addAction(UIAlertAction(title: isRTL ? "كتابة فقط" : "Type Only", style: .default) { [weak self] _ in
            guard let strongSelf = self else {
                return
            }
            let text = alert.textFields?.first?.text ?? ""
            MatrixClient.shared.sendCloudBrowserInput(
                baseURL: strongSelf.baseURL,
                token: strongSelf.token,
                payload: ["action": "type", "text": text, "submit": false]
            )
        })
        alert.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))
        present(alert, animated: true, completion: nil)
    }

    @objc private func handleMuteTapped() {
        isMuted = !isMuted
        cloud_audio_set_muted(isMuted ? 1 : 0)
        muteButton.backgroundColor = isMuted ? Theme.danger : UIColor(white: 1.0, alpha: 0.16)
    }

    @objc private func handleSpeakerTapped() {
        isSpeakerOn = !isSpeakerOn
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(isSpeakerOn ? .speaker : .none)
        speakerButton.backgroundColor = isSpeakerOn ? Theme.messengerBlue : UIColor(white: 1.0, alpha: 0.16)
    }

    @objc private func handleScrollUpTapped() {
        MatrixClient.shared.sendCloudBrowserInput(baseURL: baseURL, token: token, payload: ["action": "scroll", "dy": -3])
    }

    @objc private func handleScrollDownTapped() {
        MatrixClient.shared.sendCloudBrowserInput(baseURL: baseURL, token: token, payload: ["action": "scroll", "dy": 3])
    }

    @objc private func handleBackspaceTapped() {
        MatrixClient.shared.sendCloudBrowserInput(baseURL: baseURL, token: token, payload: ["action": "key", "key": "BackSpace"])
    }

    @objc private func handleRedialTapped() {
        MatrixClient.shared.triggerCloudBrowserCall(
            baseURL: baseURL,
            token: token,
            recipientUid: initialUid,
            mode: callMode,
            autoDial: true
        ) { _ in }
    }

    @objc private func handleCloseTapped() {
        let urlCopy = baseURL
        let tokCopy = token
        teardownCloudSession()
        dismiss(animated: true, completion: nil)
        if !urlCopy.isEmpty && failedStatusCount < 3 {
            MatrixClient.shared.sendCloudBrowserHangup(baseURL: urlCopy, token: tokCopy)
        }
    }
}



