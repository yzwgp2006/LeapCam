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
    let markerCount: Int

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
            markerCount: markerCount,
            thumbnailPath: thumbnailURL == nil ? nil : "/api/v1/videos/\(id.uuidString)/thumbnail",
            downloadPath: "/api/v1/videos/\(id.uuidString)/file"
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
    let markerCount: Int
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
    /// 从媒体仓库生成不可变传输快照，只接纳仍位于受控目录中的现有文件。
    @MainActor
    static func make(
        recordings: [RecordingMetadata],
        repository: RecordingRepository
    ) -> [WirelessTransferVideo] {
        recordings.compactMap { recording in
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
            let actualSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                .map(Int64.init) ?? recording.fileSize

            return WirelessTransferVideo(
                id: recording.id,
                fileURL: fileURL,
                thumbnailURL: thumbnailURL,
                createdAt: recording.createdAt,
                duration: recording.duration,
                fileSize: actualSize,
                resolution: recording.resolution,
                fps: recording.fps,
                preRecordDuration: recording.preRecordDuration,
                markerCount: recording.markers.count
            )
        }
    }
}
