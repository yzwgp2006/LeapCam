import Foundation
import Security

actor WirelessTransferAccessController {
    struct Snapshot: Sendable {
        let pendingPairings: [WirelessTransferPairingDisplay]
        let trustedComputers: [WirelessTransferTrustedComputerDisplay]
        let lastActivityAt: Date
    }

    private enum PairingResult {
        case pending(WirelessTransferPairingRequest, expiresAt: Date)
        case approved(token: String, expiresAt: Date)
        case denied(expiresAt: Date)
    }

    private let mode: WirelessTransferMode
    private let browserVideos: [UUID: WirelessTransferVideo]
    private let allVideos: [UUID: WirelessTransferVideo]
    private var trustedComputers: [String: WirelessTransferTrustedComputer]
    private var pairingResults: [String: PairingResult] = [:]
    private var lastActivityAt = Date()

    init(
        mode: WirelessTransferMode,
        browserVideos: [WirelessTransferVideo],
        allVideos: [WirelessTransferVideo]
    ) {
        self.mode = mode
        self.browserVideos = Dictionary(uniqueKeysWithValues: browserVideos.map { ($0.id, $0) })
        self.allVideos = Dictionary(uniqueKeysWithValues: allVideos.map { ($0.id, $0) })
        trustedComputers = WirelessTransferTrustedComputerKeychain.load()
    }

    /// 返回浏览器会话允许查看的视频。
    func browserSession(deviceName: String) -> WirelessTransferSessionPayload? {
        guard mode == .browser else { return nil }
        touch()
        let videos = browserVideos.values.sorted { $0.createdAt > $1.createdAt }
        return WirelessTransferSessionPayload(
            apiVersion: 1,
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
            apiVersion: 1,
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
    func approvePairing(requestID: String) {
        cleanupExpiredPairings()
        guard case .pending(let request, _)? = pairingResults[requestID] else { return }
        let token = Self.makeToken()
        trustedComputers[request.deviceID] = WirelessTransferTrustedComputer(
            id: request.deviceID,
            name: request.name,
            platform: request.platform,
            token: token,
            approvedAt: Date()
        )
        WirelessTransferTrustedComputerKeychain.save(trustedComputers)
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
    func revokeComputer(deviceID: String) {
        trustedComputers.removeValue(forKey: deviceID)
        WirelessTransferTrustedComputerKeychain.save(trustedComputers)
        touch()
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
            lastActivityAt: lastActivityAt
        )
    }

    /// 校验桌面请求携带的设备 ID 和访问令牌。
    private func authorize(deviceID: String?, token: String?) -> Bool {
        guard let deviceID, let token, let computer = trustedComputers[deviceID] else { return false }
        return computer.token == token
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

    /// 从 Keychain 读取已确认电脑，损坏数据按空列表处理且不修改原媒体数据。
    static func load() -> [String: WirelessTransferTrustedComputer] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let computers = try? JSONDecoder().decode(
                [String: WirelessTransferTrustedComputer].self,
                from: data
              ) else { return [:] }
        return computers
    }

    /// 原子替换 Keychain 中的可信电脑列表。
    static func save(_ computers: [String: WirelessTransferTrustedComputer]) {
        guard let data = try? JSONEncoder().encode(computers) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
