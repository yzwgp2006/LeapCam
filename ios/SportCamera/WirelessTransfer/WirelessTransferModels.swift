import Foundation

enum WirelessTransferMode: String, CaseIterable, Identifiable, Sendable {
    case browser
    case desktop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .browser:
            return "浏览器传输"
        case .desktop:
            return "电脑接收端"
        }
    }
}

struct WirelessTransferVideo: Identifiable, Sendable {
    let id: UUID
    let fileURL: URL
    let thumbnailURL: URL?
    let createdAt: Date
    let duration: TimeInterval
    let fileSize: Int64
    let resolution: String
    let fps: Int
    let preRecordDuration: TimeInterval
    let markers: [WirelessTransferMarker]
    let etag: String

    /// 返回对外接口使用的只读媒体信息。
    var payload: WirelessTransferVideoPayload {
        WirelessTransferVideoPayload(
            id: id,
            fileName: downloadFileName,
            createdAt: createdAt,
            duration: duration,
            fileSize: fileSize,
            resolution: resolution,
            fps: fps,
            preRecordDuration: preRecordDuration,
            markers: markers,
            etag: etag,
            thumbnailPath: thumbnailURL == nil ? nil : "/api/v2/videos/\(id.uuidString)/thumbnail",
            downloadPath: "/api/v2/videos/\(id.uuidString)/file"
        )
    }

    /// 生成跨 macOS 和 Windows 均安全可读的下载文件名。
    var downloadFileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let suffix = id.uuidString.prefix(8)
        let fileExtension = fileURL.pathExtension.isEmpty ? "mov" : fileURL.pathExtension.lowercased()
        return "SportCamera_\(formatter.string(from: createdAt))_\(resolution)_\(fps)fps_\(suffix).\(fileExtension)"
    }
}

struct WirelessTransferVideoPayload: Codable, Identifiable, Sendable {
    let id: UUID
    let fileName: String
    let createdAt: Date
    let duration: TimeInterval
    let fileSize: Int64
    let resolution: String
    let fps: Int
    let preRecordDuration: TimeInterval
    let markers: [WirelessTransferMarker]
    let etag: String
    let thumbnailPath: String?
    let downloadPath: String
}

struct WirelessTransferSessionPayload: Codable, Sendable {
    let apiVersion: Int
    let deviceName: String
    let mode: String
    let videos: [WirelessTransferVideoPayload]
}

struct WirelessTransferHealthPayload: Codable, Sendable {
    let status: String
    let apiVersion: Int
    let deviceID: String
    let deviceName: String
    let platform: String

    private enum CodingKeys: String, CodingKey {
        case status
        case apiVersion
        case deviceID = "deviceId"
        case deviceName
        case platform
    }
}

struct WirelessTransferPairingRequest: Codable, Equatable, Sendable {
    let requestID: String
    let deviceID: String
    let name: String
    let platform: String
    let token: String?

    private enum CodingKeys: String, CodingKey {
        case requestID = "requestId"
        case deviceID = "deviceId"
        case name
        case platform
        case token
    }
}

struct WirelessTransferPairingStatus: Codable, Sendable {
    enum State: String, Codable, Sendable {
        case pending
        case approved
        case denied
    }

    let state: State
    let token: String?
    let message: String
}

struct WirelessTransferTrustedComputer: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let platform: String
    let token: String
    let approvedAt: Date

    /// 返回不包含访问令牌的界面展示数据。
    var displayValue: WirelessTransferTrustedComputerDisplay {
        WirelessTransferTrustedComputerDisplay(
            id: id,
            name: name,
            platform: platform,
            approvedAt: approvedAt
        )
    }
}

struct WirelessTransferTrustedComputerDisplay: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let platform: String
    let approvedAt: Date
}

struct WirelessTransferPairingDisplay: Identifiable, Equatable, Sendable {
    let id: String
    let deviceID: String
    let name: String
    let platform: String
}

enum WirelessTransferPathPolicy {
    /// 校验文件必须是受控根目录中的直接普通文件，拒绝路径穿越和符号链接逃逸。
    static func validatedDirectChild(_ url: URL, of root: URL) -> URL? {
        let standardizedURL = url.standardizedFileURL
        let standardizedRoot = root.standardizedFileURL
        guard standardizedURL.deletingLastPathComponent() == standardizedRoot else { return nil }

        let resolvedURL = standardizedURL.resolvingSymlinksInPath()
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath()
        guard resolvedURL.deletingLastPathComponent() == resolvedRoot else { return nil }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return standardizedURL
    }
}

enum WirelessTransferFileMetadata {
    /// 基于修改时间与文件大小生成稳定强 ETag，供断点续传校验文件版本。
    static func entityTag(for url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modificationDate = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber else {
            return nil
        }
        let timestamp = Int64(modificationDate.timeIntervalSince1970)
        return String(format: "\"%llx-%llx\"", timestamp, size.uint64Value)
    }
}

enum WirelessTransferCatalog {
    /// 列表选择和实际发布共用同一检查，避免可恢复或已变化的文件被当作完整原片。
    static func unavailableReason(
        for recording: RecordingMetadata,
        in videoDirectory: URL,
        recoveringID: UUID?
    ) -> String? {
        if let recoveringID,
           recording.id == recoveringID
            || recording.fileURL.deletingPathExtension().lastPathComponent.lowercased() == recoveringID.uuidString.lowercased() {
            return "录像等待恢复，暂不可发送"
        }
        guard recording.duration.isFinite, recording.duration > 0 else {
            return "录像尚未完成，暂不可发送"
        }
        guard let url = WirelessTransferPathPolicy.validatedDirectChild(recording.fileURL, of: videoDirectory),
              FileManager.default.isReadableFile(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            return "源文件不可读取"
        }
        guard Int64(size) == recording.fileSize else { return "文件已变化，等待媒体信息更新" }
        return nil
    }

    /// 按设备本地日期分组；同一时间用稳定标识排序，选择不依赖列表位置。
    static func dateGroups(
        _ recordings: [RecordingMetadata],
        calendar: Calendar = .current
    ) -> [(date: Date, recordings: [RecordingMetadata])] {
        Dictionary(grouping: recordings, by: { calendar.startOfDay(for: $0.createdAt) })
            .map { date, items in
                (date: date, recordings: items.sorted {
                    $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
                })
            }
            .sorted { $0.date > $1.date }
    }

    /// 从媒体仓库生成不可变传输快照，只接纳仍位于受控目录中的现有文件。
    @MainActor
    static func make(
        recordings: [RecordingMetadata],
        repository: RecordingRepository
    ) throws -> [WirelessTransferVideo] {
        let recoveringID = try RecordingRecoveryStore.shared.load()?.id
        return recordings.compactMap { recording in
            guard unavailableReason(for: recording, in: repository.videoDirectory, recoveringID: recoveringID) == nil else {
                return nil
            }
            guard let fileURL = WirelessTransferPathPolicy.validatedDirectChild(
                recording.fileURL,
                of: repository.videoDirectory
            ) else { return nil }

            let thumbnailURL = recording.thumbnailURL.flatMap {
                WirelessTransferPathPolicy.validatedDirectChild(
                    $0,
                    of: repository.thumbnailDirectory
                )
            }
            guard let etag = WirelessTransferFileMetadata.entityTag(for: fileURL) else { return nil }

            return WirelessTransferVideo(
                id: recording.id,
                fileURL: fileURL,
                thumbnailURL: thumbnailURL,
                createdAt: recording.createdAt,
                duration: recording.duration,
                fileSize: recording.fileSize,
                resolution: recording.resolution,
                fps: recording.fps,
                preRecordDuration: recording.preRecordDuration,
                markers: recording.markers.filter { $0.offset.isFinite && $0.offset >= 0 && $0.offset <= recording.duration }
                    .map { WirelessTransferMarker(id: $0.id, offset: $0.offset, createdAt: $0.createdAt) },
                etag: etag
            )
        }
    }
}

struct WirelessTransferMarker: Codable, Sendable {
    let id: UUID
    let offset: TimeInterval
    let createdAt: Date
}

struct WirelessTransferQueue: Codable, Sendable {
    enum State: String, Codable, Sendable { case ready, receiving, interrupted, completed, cancelled }
    struct Item: Codable, Identifiable, Sendable {
        enum State: String, Codable, Sendable { case pending, downloading, completed, failed }
        var id: UUID { video.id }
        let video: WirelessTransferVideoPayload
        var state: State = .pending
        var transferred: Int64 = 0
        var sequence: Int64 = 0
        var message: String?
    }
    let queueId: UUID
    let deviceId: String
    let receiverId: String
    let createdAt: Date
    var state: State = .ready
    var attemptId: UUID?
    var claimRequestId: UUID?
    var items: [Item]
    var isActive: Bool { state != .completed && state != .cancelled }
    var title: String {
        switch state {
        case .ready: return "等待电脑确认接收"
        case .receiving: return "电脑正在接收"
        case .interrupted: return "接收中断，可继续"
        case .completed: return "电脑已接收完成"
        case .cancelled: return "本次发送已取消"
        }
    }
}

struct WirelessTransferProgress: Codable, Sendable {
    let attemptId: UUID
    let sequence: Int64
    let state: WirelessTransferQueue.Item.State
    let transferred: Int64
    let message: String?
}

struct WirelessTransferQueueError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// 清单独立于 HTTP 服务存活；每次状态变更先原子落盘再发布，失败不冒充成功。
actor WirelessTransferQueueStore {
    private let url: URL
    private var queue: WirelessTransferQueue?
    private var lastProgressAt = Date()

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            queue = try JSONDecoder().decode(WirelessTransferQueue.self, from: Data(contentsOf: url))
            if queue?.state == .receiving {
                queue?.state = .interrupted
                for index in queue!.items.indices where queue!.items[index].state == .downloading {
                    queue!.items[index].state = .pending
                    queue!.items[index].message = "上次接收已中断，恢复服务后继续"
                }
                try JSONEncoder().encode(queue!).write(to: url, options: .atomic)
            }
        }
    }

    func snapshot() -> WirelessTransferQueue? { queue }

    func create(deviceId: String, receiverId: String, videos: [WirelessTransferVideoPayload]) throws -> WirelessTransferQueue {
        guard queue?.isActive != true else { throw conflict("请先继续或取消现有清单") }
        guard !videos.isEmpty else { throw conflict("请先选择视频") }
        let next = WirelessTransferQueue(queueId: UUID(), deviceId: deviceId, receiverId: receiverId,
            createdAt: Date(), items: videos.map { .init(video: $0) })
        try save(next)
        return next
    }

    func visible(to receiverId: String) throws -> WirelessTransferQueue? {
        guard queue == nil || queue?.receiverId == receiverId else {
            throw WirelessTransferQueueError(status: 403, message: "此清单发给另一台电脑")
        }
        return queue
    }

    func claim(queueId: UUID, receiverId: String, requestId: UUID) throws -> WirelessTransferQueue {
        guard var next = try visible(to: receiverId), next.queueId == queueId else {
            throw WirelessTransferQueueError(status: 404, message: "发送清单不存在")
        }
        guard next.state != .cancelled else { throw conflict("清单已取消") }
        if next.claimRequestId == requestId { return next }
        guard next.state == .ready || next.state == .interrupted else { throw conflict("当前清单不能建立新接收轮次") }
        next.state = .receiving
        next.claimRequestId = requestId
        next.attemptId = UUID()
        for index in next.items.indices where next.items[index].state != .completed {
            next.items[index].state = .pending
            next.items[index].sequence = 0
            next.items[index].message = nil
        }
        try save(next)
        lastProgressAt = Date()
        return next
    }

    func progress(queueId: UUID, receiverId: String, videoId: UUID, update: WirelessTransferProgress) throws -> WirelessTransferQueue {
        guard var next = try visible(to: receiverId), next.queueId == queueId,
              let index = next.items.firstIndex(where: { $0.id == videoId }) else {
            throw WirelessTransferQueueError(status: 404, message: "清单或视频不存在")
        }
        guard next.state != .cancelled, next.attemptId == update.attemptId else { throw conflict("接收轮次已失效") }
        let item = next.items[index]
        if update.sequence <= item.sequence { return next }
        guard next.state == .receiving, item.state != .completed, item.state != .failed else {
            throw conflict("此文件已结束，请在新轮次重试未完成项")
        }
        guard update.sequence > 0, update.transferred >= 0, update.transferred <= item.video.fileSize,
              update.state != .pending,
              update.state != .completed || update.transferred == item.video.fileSize else {
            throw conflict("接收进度与文件长度不一致")
        }
        next.items[index].state = update.state
        next.items[index].sequence = update.sequence
        next.items[index].transferred = update.transferred
        next.items[index].message = update.message.map { String($0.prefix(500)) }
        if update.state == .failed { next.state = .interrupted }
        else if next.items.allSatisfy({ $0.state == .completed }) { next.state = .completed }
        try save(next)
        lastProgressAt = Date()
        return next
    }

    func interrupt(message: String) throws {
        guard var next = queue, next.isActive else { return }
        next.state = .interrupted
        for index in next.items.indices where next.items[index].state != .completed {
            next.items[index].message = message
        }
        try save(next)
    }

    func expireStalledAttempt() throws {
        if queue?.state == .receiving, Date().timeIntervalSince(lastProgressAt) > 30 {
            try interrupt(message: "电脑接收进度超过30秒未更新，请从电脑继续")
        }
    }

    func cancel() throws {
        guard var next = queue, next.isActive else { return }
        next.state = .cancelled
        try save(next)
    }

    private func conflict(_ message: String) -> WirelessTransferQueueError {
        WirelessTransferQueueError(status: 409, message: message)
    }

    private func save(_ next: WirelessTransferQueue) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        queue = next
    }
}

/// 电脑端配对二维码解析模型，用于扫码后主动握手信任并拉起传输。
struct DesktopPairingQRPayload: Codable, Equatable, Sendable {
    let schema: String
    let endpoint: String
    let code: String
    let receiverId: String
    let receiverName: String
    let platform: String
    let expiresAtMs: Int64

    static func parse(_ raw: String, now: Date = Date()) throws -> DesktopPairingQRPayload {
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8) else {
            throw WirelessTransferQueueError(status: 400, message: "二维码内容无法识别")
        }
        let decoded: DesktopPairingQRPayload
        do {
            decoded = try JSONDecoder().decode(DesktopPairingQRPayload.self, from: data)
        } catch {
            throw WirelessTransferQueueError(status: 400, message: "请扫描 LeapCam Studio 电脑端显示的配对二维码")
        }
        guard decoded.schema == "leapcam-pair-v2",
              !decoded.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !decoded.receiverId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: decoded.endpoint),
              url.scheme == "http",
              url.host != nil,
              url.path == "/api/v2/desktop/handshake" else {
            throw WirelessTransferQueueError(status: 400, message: "二维码格式无效或版本不匹配，请同步升级双端")
        }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        if nowMs > decoded.expiresAtMs {
            throw WirelessTransferQueueError(status: 410, message: "电脑二维码已过期，请在电脑端刷新二维码后重扫")
        }
        return decoded
    }
}

struct WirelessTransferHistoryEntry: Codable, Equatable, Sendable {
    let etag: String
    let transferredAt: Date
    let reused: Bool
}

/// 按目标电脑维度持久化已传成功记录（与录像原数据解耦），用于媒体库展示「已传」与「选未传」。
actor WirelessTransferHistoryStore {
    private struct FilePayload: Codable {
        var entries: [String: [String: WirelessTransferHistoryEntry]]
    }

    private let url: URL
    private var entries: [String: [String: WirelessTransferHistoryEntry]] = [:]

    init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            entries = try JSONDecoder().decode(FilePayload.self, from: data).entries
        }
    }

    func snapshot() -> [String: [String: WirelessTransferHistoryEntry]] {
        entries
    }

    func recordCompleted(
        receiverId: String,
        videoId: UUID,
        etag: String,
        reused: Bool,
        at date: Date = Date()
    ) throws -> [String: [String: WirelessTransferHistoryEntry]] {
        var perComputer = entries[receiverId] ?? [:]
        let key = videoId.uuidString.lowercased()
        if let existing = perComputer[key], existing.etag == etag {
            return entries
        }
        perComputer[key] = WirelessTransferHistoryEntry(etag: etag, transferredAt: date, reused: reused)
        entries[receiverId] = perComputer
        try save()
        return entries
    }

    func removeComputer(receiverId: String) throws -> [String: [String: WirelessTransferHistoryEntry]] {
        entries.removeValue(forKey: receiverId)
        try save()
        return entries
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(FilePayload(entries: entries)).write(to: url, options: .atomic)
    }
}
