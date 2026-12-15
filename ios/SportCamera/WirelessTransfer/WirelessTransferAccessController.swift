import Foundation
import Security

actor WirelessTransferAccessController {
    struct Snapshot: Sendable {
        let pendingPairings: [WirelessTransferPairingDisplay]
        let trustedComputers: [WirelessTransferTrustedComputerDisplay]
        let lastActivityAt: Date
        let lastAuthorizedComputerAt: Date?
    }

    private enum PairingResult {
        case pending(WirelessTransferPairingRequest, expiresAt: Date)
        case approved(token: String, expiresAt: Date)
        case denied(expiresAt: Date)
    }

    private let mode: WirelessTransferMode
    private var browserVideos: [UUID: WirelessTransferVideo]
    private var allVideos: [UUID: WirelessTransferVideo]
    private var trustedComputers: [String: WirelessTransferTrustedComputer]
    private var pairingResults: [String: PairingResult] = [:]
    private var lastActivityAt = Date()
    private var lastAuthorizedComputerAt: Date?
    private let queueStore: WirelessTransferQueueStore
    private let historyStore: WirelessTransferHistoryStore?

    init(
        mode: WirelessTransferMode,
        browserVideos: [UUID: WirelessTransferVideo],
        allVideos: [UUID: WirelessTransferVideo],
        queueStore: WirelessTransferQueueStore,
        historyStore: WirelessTransferHistoryStore? = nil
    ) throws {
        self.mode = mode
        self.queueStore = queueStore
        self.historyStore = historyStore
        self.browserVideos = browserVideos
        self.allVideos = allVideos
        trustedComputers = try WirelessTransferTrustedComputerKeychain.load()
    }

    init(
        mode: WirelessTransferMode,
        browserVideos: [WirelessTransferVideo],
        allVideos: [WirelessTransferVideo],
        queueStore: WirelessTransferQueueStore,
        historyStore: WirelessTransferHistoryStore? = nil
    ) throws {
        self.mode = mode
        self.queueStore = queueStore
        self.historyStore = historyStore
        self.browserVideos = Dictionary(uniqueKeysWithValues: browserVideos.map { ($0.id, $0) })
        self.allVideos = Dictionary(uniqueKeysWithValues: allVideos.map { ($0.id, $0) })
        trustedComputers = try WirelessTransferTrustedComputerKeychain.load()
    }

    /// 返回浏览器会话允许查看的视频。
    func browserSession(deviceName: String) -> WirelessTransferSessionPayload? {
        guard mode == .browser else { return nil }
        touch()
        let videos = browserVideos.values.sorted { $0.createdAt > $1.createdAt }
        return WirelessTransferSessionPayload(
            apiVersion: 2,
            deviceName: deviceName,
            mode: mode.rawValue,
            videos: videos.map(\.payload)
        )
    }

    /// 校验桌面身份后返回完整媒体库。
    func desktopLibrary(
        deviceID: String?,
        token: String?,
        deviceName: String
    ) -> WirelessTransferSessionPayload? {
        guard mode == .desktop, authorize(deviceID: deviceID, token: token) else { return nil }
        touch()
        let videos = allVideos.values.sorted { $0.createdAt > $1.createdAt }
        return WirelessTransferSessionPayload(
            apiVersion: 2,
            deviceName: deviceName,
            mode: mode.rawValue,
            videos: videos.map(\.payload)
        )
    }

    /// 按当前服务模式和身份范围解析媒体文件。
    func video(
        id: UUID,
        deviceID: String?,
        token: String?
    ) -> WirelessTransferVideo? {
        let video: WirelessTransferVideo?
        switch mode {
        case .browser:
            video = browserVideos[id]
        case .desktop:
            guard authorize(deviceID: deviceID, token: token) else { return nil }
            video = allVideos[id]
        }
        if video != nil { touch() }
        return video
    }

    /// 接收电脑配对请求；已信任电脑可携带原令牌直接恢复连接。
    func requestPairing(_ request: WirelessTransferPairingRequest) -> WirelessTransferPairingStatus {
        cleanupExpiredPairings()
        guard mode == .desktop,
              Self.isValidIdentifier(request.requestID),
              Self.isValidIdentifier(request.deviceID),
              !request.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return WirelessTransferPairingStatus(
                state: .denied,
                token: nil,
                message: "配对请求格式无效。"
            )
        }

        if authorize(deviceID: request.deviceID, token: request.token) {
            touch()
            return WirelessTransferPairingStatus(
                state: .approved,
                token: nil,
                message: "已信任此电脑。"
            )
        }

        let sanitized = WirelessTransferPairingRequest(
            requestID: request.requestID,
            deviceID: request.deviceID,
            name: String(request.name.prefix(80)),
            platform: String(request.platform.prefix(40)),
            token: nil
        )
        pairingResults[request.requestID] = .pending(
            sanitized,
            expiresAt: Date().addingTimeInterval(5 * 60)
        )
        touch()
        return WirelessTransferPairingStatus(
            state: .pending,
            token: nil,
            message: "请在手机上确认连接。"
        )
    }

    /// 返回电脑轮询的配对结果。
    func pairingStatus(requestID: String) -> WirelessTransferPairingStatus {
        cleanupExpiredPairings()
        guard let result = pairingResults[requestID] else {
            return WirelessTransferPairingStatus(
                state: .denied,
                token: nil,
                message: "配对请求不存在或已过期。"
            )
        }
        switch result {
        case .pending:
            return WirelessTransferPairingStatus(
                state: .pending,
                token: nil,
                message: "等待手机确认。"
            )
        case .approved(let token, _):
            return WirelessTransferPairingStatus(
                state: .approved,
                token: token,
                message: "配对成功。"
            )
        case .denied:
            return WirelessTransferPairingStatus(
                state: .denied,
                token: nil,
                message: "手机已拒绝连接。"
            )
        }
    }

    /// 手机确认请求后生成并持久化电脑访问令牌。
    func approvePairing(requestID: String) throws {
        cleanupExpiredPairings()
        guard case .pending(let request, _)? = pairingResults[requestID] else { return }
        let token = Self.makeToken()
        var updated = trustedComputers
        updated[request.deviceID] = WirelessTransferTrustedComputer(
            id: request.deviceID,
            name: request.name,
            platform: request.platform,
            token: token,
            approvedAt: Date()
        )
        try WirelessTransferTrustedComputerKeychain.save(updated)
        trustedComputers = updated
        pairingResults[requestID] = .approved(
            token: token,
            expiresAt: Date().addingTimeInterval(5 * 60)
        )
        touch()
    }

    /// 手机拒绝当前电脑的配对请求。
    func denyPairing(requestID: String) {
        pairingResults[requestID] = .denied(expiresAt: Date().addingTimeInterval(60))
        touch()
    }

    /// 删除已记住电脑并立即使其令牌失效。
    func revokeComputer(deviceID: String) throws {
        var updated = trustedComputers
        updated.removeValue(forKey: deviceID)
        try WirelessTransferTrustedComputerKeychain.save(updated)
        trustedComputers = updated
        lastAuthorizedComputerAt = nil
        touch()
    }

    /// 手机主动扫描电脑二维码后直接记住该电脑并返回持久访问令牌。
    func approveScannedComputer(deviceID: String, name: String, platform: String) throws -> String {
        guard Self.isValidIdentifier(deviceID) else {
            throw WirelessTransferQueueError(status: 400, message: "电脑设备标识无效")
        }
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let cleanPlatform = String(platform.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        let token = trustedComputers[deviceID]?.token ?? Self.makeToken()
        var updated = trustedComputers
        updated[deviceID] = WirelessTransferTrustedComputer(
            id: deviceID,
            name: cleanName.isEmpty ? "跃影素材站" : cleanName,
            platform: cleanPlatform.isEmpty ? "macos" : cleanPlatform,
            token: token,
            approvedAt: Date()
        )
        try WirelessTransferTrustedComputerKeychain.save(updated)
        trustedComputers = updated
        lastAuthorizedComputerAt = nil
        touch()
        return token
    }

    /// 清单权限额外绑定真实接收身份，不改变可信电脑的完整媒体库访问范围。
    func transferQueue(deviceID: String?, token: String?) async throws -> WirelessTransferQueue? {
        guard mode == .desktop, authorize(deviceID: deviceID, token: token), let deviceID else {
            throw WirelessTransferQueueError(status: 401, message: "请在手机上批准此电脑")
        }
        touch()
        return try await queueStore.visible(to: deviceID)
    }

    func createQueue(receiverID: String, selectedIDs: Set<UUID>, deviceID: String) async throws -> WirelessTransferQueue {
        guard mode == .desktop, trustedComputers[receiverID] != nil else {
            throw WirelessTransferQueueError(status: 403, message: "请选择已经信任的电脑")
        }
        let videos = allVideos.values.filter { selectedIDs.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
        guard Set(videos.map(\.id)) == selectedIDs, !videos.isEmpty else {
            throw WirelessTransferQueueError(status: 409, message: "选择已变化，请重新启动服务并选择")
        }
        try validateVersions(videos.map(\.payload))
        return try await queueStore.create(deviceId: deviceID, receiverId: receiverID, videos: videos.map(\.payload))
    }

    func claimQueue(id: UUID, requestID: UUID, deviceID: String?, token: String?) async throws -> WirelessTransferQueue {
        guard let queue = try await transferQueue(deviceID: deviceID, token: token) else {
            throw WirelessTransferQueueError(status: 404, message: "没有待发送清单")
        }
        try validateVersions(queue.items.filter { $0.state != .completed }.map(\.video))
        return try await queueStore.claim(queueId: id, receiverId: deviceID!, requestId: requestID)
    }

    func updateQueue(id: UUID, videoID: UUID, update: WirelessTransferProgress, deviceID: String?, token: String?) async throws -> WirelessTransferQueue {
        _ = try await transferQueue(deviceID: deviceID, token: token)
        return try await queueStore.progress(queueId: id, receiverId: deviceID!, videoId: videoID, update: update)
    }

    /// 电脑主动拉取单段视频落盘后回调，写入该电脑的已传历史。
    func recordVideoReceived(
        videoID: UUID,
        etag: String,
        reused: Bool,
        deviceID: String?,
        token: String?
    ) async throws {
        guard mode == .desktop, authorize(deviceID: deviceID, token: token), let deviceID else {
            throw WirelessTransferQueueError(status: 401, message: "请在手机上批准此电脑")
        }
        guard let video = allVideos[videoID] else {
            throw WirelessTransferQueueError(status: 404, message: "视频不存在")
        }
        touch()
        let finalTag = etag.isEmpty ? video.etag : etag
        if let historyStore {
            _ = try await historyStore.recordCompleted(
                receiverId: deviceID,
                videoId: videoID,
                etag: finalTag,
                reused: reused
            )
        }
    }

    private func validateVersions(_ videos: [WirelessTransferVideoPayload]) throws {
        for video in videos {
            guard let source = allVideos[video.id],
                  WirelessTransferFileMetadata.entityTag(for: source.fileURL) == video.etag,
                  (try? source.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(video.fileSize) else {
                throw WirelessTransferQueueError(status: 409, message: "原片已变化或离线，请取消清单并重新选择")
            }
        }
    }

    nonisolated static func savedTrustedComputers() throws -> [WirelessTransferTrustedComputerDisplay] {
        try WirelessTransferTrustedComputerKeychain.load().values.map(\.displayValue)
            .sorted { $0.approvedAt > $1.approvedAt }
    }

    nonisolated static func revokeSavedComputer(deviceID: String) throws {
        var computers = try WirelessTransferTrustedComputerKeychain.load()
        computers.removeValue(forKey: deviceID)
        try WirelessTransferTrustedComputerKeychain.save(computers)
    }

    /// 扫码握手成功后立即记录电脑已建立真实会话连接。
    func recordDesktopContact() {
        let now = Date()
        lastAuthorizedComputerAt = now
        lastActivityAt = now
    }

    /// 手机端删除视频后同步移出内存媒体快照，防止电脑端读到已删条目。
    func removeVideo(id: UUID) {
        browserVideos.removeValue(forKey: id)
        allVideos.removeValue(forKey: id)
    }

    /// 返回供手机界面展示的传输与配对状态。
    func snapshot() -> Snapshot {
        cleanupExpiredPairings()
        let pending = pairingResults.compactMap { requestID, result -> WirelessTransferPairingDisplay? in
            guard case .pending(let request, _) = result else { return nil }
            return WirelessTransferPairingDisplay(
                id: requestID,
                deviceID: request.deviceID,
                name: request.name,
                platform: request.platform
            )
        }
        return Snapshot(
            pendingPairings: pending.sorted { $0.name < $1.name },
            trustedComputers: trustedComputers.values
                .map(\.displayValue)
                .sorted { $0.approvedAt > $1.approvedAt },
            lastActivityAt: lastActivityAt,
            lastAuthorizedComputerAt: lastAuthorizedComputerAt
        )
    }

    /// 校验桌面请求携带的设备 ID 和访问令牌；鉴权通过即刷新电脑真实在线时间戳。
    private func authorize(deviceID: String?, token: String?) -> Bool {
        guard let deviceID, let token, let computer = trustedComputers[deviceID] else { return false }
        guard computer.token == token else { return false }
        lastAuthorizedComputerAt = Date()
        return true
    }

    /// 清理已经失效的临时配对状态。
    private func cleanupExpiredPairings() {
        let now = Date()
        pairingResults = pairingResults.filter { _, result in
            switch result {
            case .pending(_, let expiresAt), .approved(_, let expiresAt), .denied(let expiresAt):
                return expiresAt > now
            }
        }
    }

    /// 记录最近一次有效访问，供空闲超时关闭服务。
    private func touch() {
        lastActivityAt = Date()
    }

    /// 只允许 UUID 风格的有限长度标识，避免日志和存储污染。
    private static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 80 else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }
    }

    /// 生成不可预测的持久访问令牌。
    private static func makeToken() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return raw.lowercased()
    }
}

private enum WirelessTransferTrustedComputerKeychain {
    private static let service = "com.example.SportCamera.wireless-transfer"
    private static let account = "trusted-computers"

    /// 仅条目不存在视为空列表；读取或解码失败阻止后续写入，避免覆盖既有配对。
    static func load() throws -> [String: WirelessTransferTrustedComputer] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = result as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode([String: WirelessTransferTrustedComputer].self, from: data)
    }

    /// 原子替换 Keychain 中的可信电脑列表。
    static func save(_ computers: [String: WirelessTransferTrustedComputer]) throws {
        let data = try JSONEncoder().encode(computers)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
