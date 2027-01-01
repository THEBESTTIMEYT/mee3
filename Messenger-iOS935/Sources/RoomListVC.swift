import UIKit

final class RoomListVC: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let searchBar = UISearchBar()
    private let refreshControl = UIRefreshControl()
    private let emptyLabel = UILabel()

    private var allRooms: [MatrixRoom] = []
    private var filteredRooms: [MatrixRoom] = []
    private var isSyncing = false
    private var syncTimer: Timer?
    private var requestedMetadataRooms = Set<String>()
    private var checkedJoinedRooms = false
    private var isBackfillingMetadata = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.surface
        navigationController?.setNavigationBarHidden(false, animated: false)

        let isRTL = SessionStore.shared.isRTLPreferred()
        title = isRTL ? "الدردشات" : "Chats"

        let keyButton = UIBarButtonItem(
            title: isRTL ? "المفتاح" : "4S Key",
            style: .plain,
            target: self,
            action: #selector(handleRecoveryKeyTapped)
        )
        let logoutButton = UIBarButtonItem(
            title: isRTL ? "خروج" : "Log Out",
            style: .plain,
            target: self,
            action: #selector(handleLogoutTapped)
        )
        navigationItem.rightBarButtonItem = keyButton
        navigationItem.leftBarButtonItem = logoutButton

        setupViews()
        allRooms = MatrixClient.shared.cachedRooms()
        applyFilter(query: "")
        triggerSync()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        allRooms = MatrixClient.shared.cachedRooms()
        applyFilter(query: searchBar.text ?? "")
        startPolling()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        syncTimer?.invalidate()
        syncTimer = nil
    }

    private func setupViews() {
        searchBar.placeholder = SessionStore.shared.isRTLPreferred() ? "بحث في المحادثات" : "Search chats"
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = self
        searchBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 48.0)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.tableHeaderView = searchBar
        tableView.tableFooterView = UIView()
        tableView.rowHeight = 72.0
        tableView.separatorColor = Theme.border
        tableView.backgroundColor = Theme.surface
        tableView.register(RoomTableCell.self, forCellReuseIdentifier: "RoomCell")
        view.addSubview(tableView)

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

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topLayoutGuide.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomLayoutGuide.topAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320.0)
        ])
    }

    private func startPolling() {
        syncTimer?.invalidate()
        syncTimer = Timer.scheduledTimer(
            timeInterval: 4.0,
            target: self,
            selector: #selector(handlePollTick),
            userInfo: nil,
            repeats: true
        )
    }

    @objc private func handlePollTick() {
        triggerSync()
    }

    @objc private func handleRefresh() {
        // Pull-to-refresh fetches missing room list/names and forces a fresh sync.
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
                if strongSelf.allRooms.count <= 1 {
                    strongSelf.fetchJoinedRoomsIfNeeded()
                } else {
                    strongSelf.backfillNextRoomMetadata()
                }
            }
        }
    }

    private func applyFilter(query: String) {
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
        tableView.reloadData()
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
            strongSelf.applyFilter(query: strongSelf.searchBar.text ?? "")
        }
        let nav = UINavigationController(rootViewController: recoveryVC)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true, completion: nil)
    }

    @objc private func handleLogoutTapped() {
        MatrixClient.shared.logout()
        if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
            appDelegate.switchRoot(to: LoginVC())
        }
    }

    // MARK: - UISearchBarDelegate
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        applyFilter(query: searchText)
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
        cell.configure(with: room)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let room = filteredRooms[indexPath.row]
        let timelineVC = RoomTimelineVC(room: room)
        navigationController?.pushViewController(timelineVC, animated: true)
    }
}

private final class RoomTableCell: UITableViewCell {
    private let avatarView = UIView()
    private let avatarImageView = UIImageView()
    private let initialsLabel = UILabel()
    private let nameLabel = UILabel()
    private let previewLabel = UILabel()
    private let timeLabel = UILabel()
    private let metaLabel = UILabel()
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
        avatarView.layer.cornerRadius = 24.0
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
        nameLabel.font = UIFont.systemFont(ofSize: 16.0, weight: .semibold)
        nameLabel.textColor = Theme.textPrimary
        contentView.addSubview(nameLabel)

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = UIFont.systemFont(ofSize: 12.0)
        timeLabel.textColor = Theme.textSecondary
        timeLabel.textAlignment = .right
        contentView.addSubview(timeLabel)

        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.font = UIFont.systemFont(ofSize: 14.0)
        previewLabel.textColor = Theme.textSecondary
        contentView.addSubview(previewLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = UIFont.systemFont(ofSize: 11.5)
        metaLabel.textColor = Theme.messengerBlue
        contentView.addSubview(metaLabel)

        unreadBadge.translatesAutoresizingMaskIntoConstraints = false
        unreadBadge.backgroundColor = Theme.messengerBlue
        unreadBadge.textColor = UIColor.white
        unreadBadge.font = UIFont.boldSystemFont(ofSize: 11.0)
        unreadBadge.textAlignment = .center
        unreadBadge.layer.cornerRadius = 10.0
        unreadBadge.layer.masksToBounds = true
        contentView.addSubview(unreadBadge)

        NSLayoutConstraint.activate([
            avatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16.0),
            avatarView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 48.0),
            avatarView.heightAnchor.constraint(equalToConstant: 48.0),

            initialsLabel.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            initialsLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),

            avatarImageView.topAnchor.constraint(equalTo: avatarView.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarView.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarView.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarView.bottomAnchor),

            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12.0),
            nameLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12.0),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: timeLabel.leadingAnchor, constant: -8.0),

            timeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14.0),
            timeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16.0),

            previewLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3.0),
            previewLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12.0),
            previewLabel.trailingAnchor.constraint(lessThanOrEqualTo: unreadBadge.leadingAnchor, constant: -8.0),

            metaLabel.topAnchor.constraint(equalTo: previewLabel.bottomAnchor, constant: 2.0),
            metaLabel.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12.0),

            unreadBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16.0),
            unreadBadge.centerYAnchor.constraint(equalTo: previewLabel.centerYAnchor),
            unreadBadge.heightAnchor.constraint(equalToConstant: 20.0),
            unreadBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 20.0)
        ])
    }

    func configure(with room: MatrixRoom) {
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

        nameLabel.text = room.displayName
        previewLabel.text = room.lastMessagePreview.isEmpty ? "No messages yet" : room.lastMessagePreview
        timeLabel.text = Theme.formatTime(timestampMs: room.lastTimestampMs)

        let isRTL = SessionStore.shared.isRTLPreferred() || TextDirectionHelper.containsArabic(room.lastMessagePreview)
        previewLabel.textAlignment = isRTL ? .right : .left

        var metaParts = [String]()
        if let bridge = room.bridgeLabel {
            metaParts.append(bridge)
        }
        if room.isEncrypted {
            metaParts.append("E2EE")
        }
        metaLabel.text = metaParts.joined(separator: " · ")

        if room.unreadCount > 0 {
            unreadBadge.isHidden = false
            unreadBadge.text = " \(room.unreadCount) "
        } else {
            unreadBadge.isHidden = true
        }
    }
}
