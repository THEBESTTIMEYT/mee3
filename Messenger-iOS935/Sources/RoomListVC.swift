import UIKit

final class RoomListVC: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let searchBar = UISearchBar()
    private let refreshControl = UIRefreshControl()
    private let emptyLabel = UILabel()

    private let bottomBar = UIView()
    private let bottomDivider = UIView()
    private let chatsTabButton = UIButton(type: .system)
    private let settingsTabButton = UIButton(type: .system)

    private var allRooms: [MatrixRoom] = []
    private var filteredRooms: [MatrixRoom] = []
    private var isSyncing = false
    private var syncTimer: Timer?
    private var requestedMetadataRooms = Set<String>()
    private var checkedJoinedRooms = false
    private var isBackfillingMetadata = false
    private var lastRoomsSignature = ""
    private var selectedRoomId: String?
    private var cachedPinnedIds = Set<String>()
    private var cachedIsRTLPref = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        navigationController?.setNavigationBarHidden(false, animated: false)
        Theme.applyNavBarStyle(navigationController?.navigationBar)

        configureNavigationItems()
        setupViews()
        applyTheme()
        allRooms = MatrixClient.shared.cachedRooms()
        if UIDevice.current.userInterfaceIdiom == .pad, let firstCached = allRooms.first {
            selectedRoomId = firstCached.roomId
        }
        applyFilter(query: "", forceReload: true)
        triggerSync()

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
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        syncTimer?.invalidate()
    }

    private func configureNavigationItems() {
        let isRTL = SessionStore.shared.isRTLPreferred()
        title = isRTL ? "الدردشات" : "Chats"

        let keyButton = UIBarButtonItem(
            title: isRTL ? "المفتاح" : "4S Key",
            style: .plain,
            target: self,
            action: #selector(handleRecoveryKeyTapped)
        )
        let settingsButton = UIBarButtonItem(
            title: isRTL ? "الإعدادات" : "Settings",
            style: .plain,
            target: self,
            action: #selector(handleSettingsTapped)
        )
        navigationItem.rightBarButtonItem = keyButton
        navigationItem.leftBarButtonItem = settingsButton
        searchBar.placeholder = isRTL ? "بحث في المحادثات" : "Search"
        chatsTabButton.setTitle(isRTL ? "💬 الدردشات" : "💬 Chats", for: .normal)
        settingsTabButton.setTitle(isRTL ? "⚙️ الإعدادات" : "⚙️ Settings", for: .normal)
    }

    private func applyTheme() {
        Theme.applyNavBarStyle(navigationController?.navigationBar)
        view.backgroundColor = Theme.surface
        tableView.backgroundColor = Theme.surface
        tableView.separatorColor = Theme.border
        bottomBar.backgroundColor = Theme.surface
        bottomDivider.backgroundColor = Theme.border
        chatsTabButton.setTitleColor(Theme.messengerBlue, for: .normal)
        settingsTabButton.setTitleColor(Theme.textSecondary, for: .normal)
        emptyLabel.textColor = Theme.textSecondary
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        configureNavigationItems()
        applyTheme()
        allRooms = MatrixClient.shared.cachedRooms()
        applyFilter(query: searchBar.text ?? "", forceReload: true)
        startPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopPolling()
    }

    @objc private func handleEnterBackground() {
        stopPolling()
    }

    @objc private func handleEnterForeground() {
        if isViewLoaded && view.window != nil {
            triggerSync()
            startPolling()
        }
    }

    private func setupViews() {
        searchBar.placeholder = SessionStore.shared.isRTLPreferred() ? "بحث في المحادثات" : "Search"
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = self
        searchBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 46.0)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.tableHeaderView = searchBar
        tableView.tableFooterView = UIView()
        tableView.rowHeight = 70.0
        tableView.separatorColor = Theme.border
        tableView.backgroundColor = Theme.surface
        tableView.register(RoomTableCell.self, forCellReuseIdentifier: "RoomCell")
        view.addSubview(tableView)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleTableLongPress(_:)))
        longPress.minimumPressDuration = 0.55
        tableView.addGestureRecognizer(longPress)

        refreshControl.tintColor = Theme.messengerBlue
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        tableView.addSubview(refreshControl)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.font = UIFont.systemFont(ofSize: 15.0)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.text = SessionStore.shared.isRTLPreferred()
            ? "جاري المزامنة مع Beeper...\nتأكد من استيراد مفتاح 4S لفك تشفير الرسائل السابقة."
            : "Syncing with Matrix/Beeper...\nTap \"4S Key\" to import your Recovery Key and decrypt history."
        view.addSubview(emptyLabel)

        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.backgroundColor = Theme.surface
        view.addSubview(bottomBar)

        bottomDivider.translatesAutoresizingMaskIntoConstraints = false
        bottomDivider.backgroundColor = Theme.border
        bottomBar.addSubview(bottomDivider)

        chatsTabButton.translatesAutoresizingMaskIntoConstraints = false
        chatsTabButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 13.5)
        chatsTabButton.addTarget(self, action: #selector(handleChatsTabTapped), for: .touchUpInside)
        bottomBar.addSubview(chatsTabButton)

        settingsTabButton.translatesAutoresizingMaskIntoConstraints = false
        settingsTabButton.titleLabel?.font = UIFont.systemFont(ofSize: 13.5, weight: .medium)
        settingsTabButton.addTarget(self, action: #selector(handleSettingsTapped), for: .touchUpInside)
        bottomBar.addSubview(settingsTabButton)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: bottomLayoutGuide.topAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 46.0),

            bottomDivider.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomDivider.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1.0),

            chatsTabButton.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor),
            chatsTabButton.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            chatsTabButton.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
            chatsTabButton.widthAnchor.constraint(equalTo: bottomBar.widthAnchor, multiplier: 0.5),

            settingsTabButton.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor),
            settingsTabButton.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            settingsTabButton.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
            settingsTabButton.widthAnchor.constraint(equalTo: bottomBar.widthAnchor, multiplier: 0.5),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 300.0)
        ])
    }

    private func startPolling() {
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(
            timeInterval: 8.0,
            target: self,
            selector: #selector(handlePollTick),
            userInfo: nil,
            repeats: true
        )
    }

    private func stopPolling() {
        syncTimer?.invalidate()
        syncTimer = nil
    }

    @objc private func handlePollTick() {
        triggerSync()
    }

    @objc private func handleChatsTabTapped() {
        if !filteredRooms.isEmpty {
            tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: true)
        }
    }

    @objc private func handleRefresh() {
        checkedJoinedRooms = false
        requestedMetadataRooms.removeAll()
        if allRooms.count <= 1 {
            SessionStore.shared.clearNextBatch()
        }
        triggerSync()
    }

    private func fetchJoinedRoomsIfNeeded() {
        if checkedJoinedRooms {
            return
        }
        checkedJoinedRooms = true
        MatrixClient.shared.ensureAllJoinedRoomsLoaded { [weak self] rooms in
            guard let strongSelf = self else {
                return
            }
            if rooms.count > strongSelf.allRooms.count {
                strongSelf.allRooms = rooms
                strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "")
            }
            strongSelf.backfillNextRoomMetadata()
        }
    }

    private func backfillNextRoomMetadata() {
        if isBackfillingMetadata || requestedMetadataRooms.count >= 25 {
            return
        }
        for room in allRooms {
            let needsName = room.displayName.hasPrefix("!") || room.displayName.hasPrefix("@")
            let needsAvatar = (room.avatarMxcUrl == nil || room.avatarMxcUrl == "")
            if (needsName || needsAvatar) && !requestedMetadataRooms.contains(room.roomId) {
                requestedMetadataRooms.insert(room.roomId)
                isBackfillingMetadata = true
                let rid = room.roomId
                MatrixClient.shared.fetchRoomMetadataRaw(roomId: rid) { [weak self] updated in
                    guard let strongSelf = self else {
                        return
                    }
                    strongSelf.isBackfillingMetadata = false
                    if updated != nil {
                        strongSelf.allRooms = MatrixClient.shared.cachedRooms()
                        strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "")
                    }
                    strongSelf.backfillNextRoomMetadata()
                }
                return
            }
        }
    }

    private func triggerSync() {
        if isSyncing {
            return
        }
        isSyncing = true
        MatrixClient.shared.sync(timeoutMs: 10000) { [weak self] result in
            guard let strongSelf = self else {
                return
            }
            strongSelf.isSyncing = false
            strongSelf.refreshControl.endRefreshing()
            let isRTL = SessionStore.shared.isRTLPreferred()
            switch result {
            case .failure(let err):
                if strongSelf.allRooms.isEmpty {
                    strongSelf.emptyLabel.text = err.readableMessage
                    strongSelf.emptyLabel.isHidden = false
                } else {
                    strongSelf.title = isRTL ? "الدردشات (جاري الاتصال...)" : "Chats (reconnecting...)"
                }
            case .success(let batch):
                strongSelf.title = isRTL ? "الدردشات" : "Chats"
                strongSelf.allRooms = batch.roomsUpdated
                strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "")
                strongSelf.autoSelectFirstRoomIfNeeded()
                if strongSelf.allRooms.count <= 1 {
                    strongSelf.fetchJoinedRoomsIfNeeded()
                } else {
                    strongSelf.backfillNextRoomMetadata()
                }
            }
        }
    }

    private func autoSelectFirstRoomIfNeeded() {
        guard let split = splitViewController,
              !split.isCollapsed,
              selectedRoomId == nil,
              let firstRoom = allRooms.first else {
            return
        }
        openRoom(firstRoom)
    }

    private func buildRoomsSignature(_ rooms: [MatrixRoom], pinned: Set<String>) -> String {
        var parts = [String]()
        for r in rooms.prefix(25) {
            let p = pinned.contains(r.roomId) ? "1" : "0"
            parts.append("\(r.roomId):\(r.lastTimestampMs):\(r.unreadCount):\(p):\(r.lastMessagePreview.prefix(12))")
        }
        return "\(rooms.count)|\(selectedRoomId ?? "")|" + parts.joined(separator: ";")
    }

    private func applyFilter(query: String, forceReload: Bool = false) {
        cachedPinnedIds = Set(SessionStore.shared.loadPinnedRoomIds())
        cachedIsRTLPref = SessionStore.shared.isRTLPreferred()
        let trimmed = query.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            filteredRooms = allRooms
        } else {
            filteredRooms = allRooms.filter { room in
                return room.displayName.lowercased().contains(trimmed) ||
                    room.lastMessagePreview.lowercased().contains(trimmed)
            }
        }
        emptyLabel.isHidden = !filteredRooms.isEmpty
        let sig = buildRoomsSignature(filteredRooms, pinned: cachedPinnedIds)
        if forceReload || sig != lastRoomsSignature {
            lastRoomsSignature = sig
            tableView.reloadData()
        }
    }

    private func togglePin(for roomId: String) {
        SessionStore.shared.togglePinRoom(roomId)
        allRooms = MatrixClient.shared.cachedRooms()
        applyFilter(query: searchBar.text ?? "", forceReload: true)
    }

    private func openRoom(_ room: MatrixRoom) {
        selectedRoomId = room.roomId
        lastRoomsSignature = buildRoomsSignature(filteredRooms, pinned: cachedPinnedIds)
        tableView.reloadData()

        let timelineVC = RoomTimelineVC(room: room)
        if let split = splitViewController, !split.isCollapsed {
            let detailNav = UINavigationController(rootViewController: timelineVC)
            Theme.applyNavBarStyle(detailNav.navigationBar)
            split.showDetailViewController(detailNav, sender: self)
        } else {
            navigationController?.pushViewController(timelineVC, animated: true)
        }
    }

    @objc private func handleTableLongPress(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state != .began {
            return
        }
        let point = gesture.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point),
              indexPath.row < filteredRooms.count else {
            return
        }
        let room = filteredRooms[indexPath.row]
        let isRTL = SessionStore.shared.isRTLPreferred()
        let isPinned = SessionStore.shared.isRoomPinned(room.roomId)

        let sheet = UIAlertController(title: room.displayName, message: nil, preferredStyle: .actionSheet)
        let pinTitle = isPinned
            ? (isRTL ? "إلغاء تثبيت المحادثة" : "Unpin Chat")
            : (isRTL ? "تثبيت المحادثة بالأعلى" : "Pin Chat to Top")
        sheet.addAction(UIAlertAction(title: pinTitle, style: .default) { [weak self] _ in
            self?.togglePin(for: room.roomId)
        })
        sheet.addAction(UIAlertAction(title: isRTL ? "فتح المحادثة" : "Open Chat", style: .default) { [weak self] _ in
            self?.openRoom(room)
        })
        sheet.addAction(UIAlertAction(title: isRTL ? "إلغاء" : "Cancel", style: .cancel, handler: nil))

        if let popover = sheet.popoverPresentationController {
            if let cell = tableView.cellForRow(at: indexPath) {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = tableView
                popover.sourceRect = CGRect(x: point.x, y: point.y, width: 1, height: 1)
            }
        }
        present(sheet, animated: true, completion: nil)
    }

    @objc private func handleSettingsTapped() {
        let settingsVC = SettingsVC()
        settingsVC.onAppearanceChanged = { [weak self] in
            guard let strongSelf = self else {
                return
            }
            strongSelf.configureNavigationItems()
            strongSelf.applyTheme()
            strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "", forceReload: true)
            if let currentId = strongSelf.selectedRoomId,
               let activeRoom = MatrixClient.shared.room(for: currentId),
               let split = strongSelf.splitViewController,
               !split.isCollapsed {
                let detailNav = UINavigationController(rootViewController: RoomTimelineVC(room: activeRoom))
                Theme.applyNavBarStyle(detailNav.navigationBar)
                split.showDetailViewController(detailNav, sender: strongSelf)
            }
        }
        settingsVC.onKeysImported = { [weak self] in
            guard let strongSelf = self else {
                return
            }
            for room in strongSelf.allRooms {
                _ = MatrixClient.shared.retryDecryptMessages(in: room.roomId)
            }
            strongSelf.allRooms = MatrixClient.shared.cachedRooms()
            strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "", forceReload: true)
        }
        let nav = UINavigationController(rootViewController: settingsVC)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true, completion: nil)
    }

    @objc private func handleRecoveryKeyTapped() {
        let recoveryVC = RecoveryKeyVC()
        recoveryVC.onKeysImported = { [weak self] in
            guard let strongSelf = self else {
                return
            }
            for room in strongSelf.allRooms {
                _ = MatrixClient.shared.retryDecryptMessages(in: room.roomId)
            }
            strongSelf.allRooms = MatrixClient.shared.cachedRooms()
            strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "", forceReload: true)
        }
        let nav = UINavigationController(rootViewController: recoveryVC)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true, completion: nil)
    }

    // MARK: - UISearchBarDelegate
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        applyFilter(query: searchText, forceReload: true)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    // MARK: - UITableViewDataSource / Delegate
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return filteredRooms.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "RoomCell", for: indexPath) as? RoomTableCell else {
            return UITableViewCell()
        }
        let room = filteredRooms[indexPath.row]
        let isSelected = (selectedRoomId == room.roomId)
        let isPinned = cachedPinnedIds.contains(room.roomId)
        cell.configure(with: room, isSelected: isSelected, isPinned: isPinned, isRTLPref: cachedIsRTLPref)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let room = filteredRooms[indexPath.row]
        openRoom(room)
    }

    func tableView(_ tableView: UITableView, editActionsForRowAt indexPath: IndexPath) -> [UITableViewRowAction]? {
        guard indexPath.row < filteredRooms.count else {
            return nil
        }
        let room = filteredRooms[indexPath.row]
        let isRTL = SessionStore.shared.isRTLPreferred()
        let isPinned = SessionStore.shared.isRoomPinned(room.roomId)
        let actionTitle = isPinned ? (isRTL ? "إلغاء التثبيت" : "Unpin") : (isRTL ? "تثبيت" : "Pin")
        let pinAction = UITableViewRowAction(style: .normal, title: actionTitle) { [weak self] _, _ in
            self?.togglePin(for: room.roomId)
        }
        pinAction.backgroundColor = isPinned ? Theme.textSecondary : Theme.messengerBlue
        return [pinAction]
    }
}

private final class RoomTableCell: UITableViewCell {
    private static let previewFontRegular = UIFont.systemFont(ofSize: 13.5, weight: .regular)
    private static let previewFontBold = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
    private let avatarView = UIView()
    private let avatarImageView = UIImageView()
    private let initialsLabel = UILabel()
    private let nameLabel = UILabel()
    private let previewLabel = UILabel()
    private let timeLabel = UILabel()
    private let unreadBadge = UILabel()
    private var currentAvatarMxc: String?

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
        currentAvatarMxc = nil
        avatarImageView.image = nil
        avatarImageView.isHidden = true
    }

    private func setup() {
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        avatarView.layer.cornerRadius = 25.0
        avatarView.layer.masksToBounds = true
        contentView.addSubview(avatarView)

        initialsLabel.translatesAutoresizingMaskIntoConstraints = false
        initialsLabel.font = UIFont.boldSystemFont(ofSize: 16.0)
        initialsLabel.textColor = UIColor.white
        initialsLabel.textAlignment = .center
        avatarView.addSubview(initialsLabel)

        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        avatarImageView.isHidden = true
        avatarView.addSubview(avatarImageView)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = UIFont.systemFont(ofSize: 15.5, weight: .semibold)
        contentView.addSubview(nameLabel)

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = UIFont.systemFont(ofSize: 12.0)
        timeLabel.textAlignment = .right
        contentView.addSubview(timeLabel)

        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.font = UIFont.systemFont(ofSize: 13.5)
        contentView.addSubview(previewLabel)

        unreadBadge.translatesAutoresizingMaskIntoConstraints = false
        unreadBadge.textColor = UIColor.white
        unreadBadge.font = UIFont.boldSystemFont(ofSize: 11.0)
        unreadBadge.textAlignment = .center
        unreadBadge.layer.cornerRadius = 10.0
        unreadBadge.layer.masksToBounds = true
        contentView.addSubview(unreadBadge)

        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14.0),
            avatarView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 50.0),
            avatarView.heightAnchor.constraint(equalToConstant: 50.0),

            initialsLabel.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            initialsLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),

            avatarImageView.topAnchor.constraint(equalTo: avatarView.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarView.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarView.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarView.bottomAnchor),

            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14.0),
            nameLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12.0),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8.0),

            timeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16.0),
            timeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14.0),

            previewLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 4.0),
            previewLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12.0),
            previewLabel.trailingAnchor.constraint(lessThanOrEqualTo: unreadBadge.leadingAnchor, constant: -8.0),

            unreadBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14.0),
            unreadBadge.centerYAnchor.constraint(equalTo: previewLabel.centerYAnchor),
            unreadBadge.heightAnchor.constraint(equalToConstant: 20.0),
            unreadBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20.0)
        ])
    }

    func configure(with room: MatrixRoom, isSelected: Bool = false, isPinned: Bool = false, isRTLPref: Bool = false) {
        if isSelected {
            backgroundColor = Theme.pinnedHighlight
        } else if isPinned {
            backgroundColor = Theme.pinnedHighlight
        } else {
            backgroundColor = Theme.surface
        }

        nameLabel.textColor = Theme.textPrimary
        timeLabel.textColor = Theme.textSecondary
        previewLabel.textColor = room.unreadCount > 0 ? Theme.textPrimary : Theme.textSecondary
        previewLabel.font = room.unreadCount > 0 ? RoomTableCell.previewFontBold : RoomTableCell.previewFontRegular
        unreadBadge.backgroundColor = Theme.messengerBlue

        avatarView.backgroundColor = Theme.avatarColor(for: room.roomId)
        initialsLabel.text = Theme.initials(for: room.displayName)
        avatarImageView.image = nil
        avatarImageView.isHidden = true
        currentAvatarMxc = room.avatarMxcUrl

        if let mxcUrl = room.avatarMxcUrl, !mxcUrl.isEmpty {
            MatrixClient.shared.downloadAvatar(mxcUrl: mxcUrl) { [weak self] data in
                guard let strongSelf = self, strongSelf.currentAvatarMxc == mxcUrl else {
                    return
                }
                if let imgData = data, let image = UIImage(data: imgData) {
                    strongSelf.avatarImageView.image = image
                    strongSelf.avatarImageView.isHidden = false
                }
            }
        }

        nameLabel.text = isPinned ? "📌 \(room.displayName)" : room.displayName

        var preview = room.lastMessagePreview
        if preview.isEmpty {
            preview = isRTLPref ? "لا توجد رسائل بعد" : "No messages yet"
        } else if isRTLPref {
            if preview == "📷 Photo" {
                preview = "📷 صورة"
            } else if preview == "🎬 Video" {
                preview = "🎬 فيديو"
            } else if preview == "🎤 Voice message" {
                preview = "🎤 رسالة صوتية"
            }
        }
        previewLabel.text = preview
        timeLabel.text = Theme.formatTime(timestampMs: room.lastTimestampMs)

        let isRTL = isRTLPref || TextDirectionHelper.containsArabic(preview)
        previewLabel.textAlignment = isRTL ? .right : .left

        if room.unreadCount > 0 {
            unreadBadge.isHidden = false
            unreadBadge.text = " \(room.unreadCount) "
        } else {
            unreadBadge.isHidden = true
        }
    }
}
