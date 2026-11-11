import Foundation
import OSLog

enum DiagnosticLogLevel: String, Codable, Sendable {
    case info
    case warning
    case error
}

enum DiagnosticEvent: String, Codable, Sendable {
    case appLaunch = "app.launch"
    case appForeground = "app.foreground"
    case appBackground = "app.background"
    case cameraPermissionDenied = "camera.permission.denied"
    case cameraSessionInterrupted = "camera.session.interrupted"
    case cameraOperationFailed = "camera.operation.failed"
    case recordingStarted = "recording.started"
    case recordingSaved = "recording.saved"
    case recordingFailed = "recording.failed"
    case recoveryStarted = "recovery.started"
    case recoveryCompleted = "recovery.completed"
    case recoveryFailed = "recovery.failed"
    case mediaPersistenceFailed = "media.persistence.failed"
    case mediaDeleteFailed = "media.delete.failed"
    case mediaExportFailed = "media.export.failed"
    case energyPersistenceFailed = "energy.persistence.failed"
    case deviceStorageCritical = "device.storage.critical"
    case deviceThermalWarning = "device.thermal.warning"
    case wirelessServiceStarted = "wireless.service.started"
    case wirelessServiceStopped = "wireless.service.stopped"
    case wirelessOperationFailed = "wireless.operation.failed"
    case speechOperationFailed = "speech.operation.failed"
    case voiceprintOperationFailed = "voiceprint.operation.failed"

    var category: String {
        rawValue.split(separator: ".", maxSplits: 1).first.map(String.init) ?? "app"
    }

    var defaultLevel: DiagnosticLogLevel {
        switch self {
        case .appLaunch, .appForeground, .appBackground,
             .recordingStarted, .recordingSaved,
             .recoveryStarted, .recoveryCompleted,
             .wirelessServiceStarted, .wirelessServiceStopped:
            return .info
        case .cameraPermissionDenied, .cameraSessionInterrupted,
             .deviceStorageCritical, .deviceThermalWarning:
            return .warning
        default:
            return .error
        }
    }

    var message: String {
        switch self {
        case .appLaunch: return "App 已启动"
        case .appForeground: return "App 已进入前台"
        case .appBackground: return "App 已进入后台"
        case .cameraPermissionDenied: return "相机或麦克风权限被拒绝"
        case .cameraSessionInterrupted: return "相机会话已中断"
        case .cameraOperationFailed: return "相机操作失败"
        case .recordingStarted: return "录像已开始"
        case .recordingSaved: return "录像已保存"
        case .recordingFailed: return "录像失败"
        case .recoveryStarted: return "异常录像恢复已开始"
        case .recoveryCompleted: return "异常录像恢复已完成"
        case .recoveryFailed: return "异常录像恢复失败"
        case .mediaPersistenceFailed: return "媒体数据保存失败"
        case .mediaDeleteFailed: return "媒体删除失败"
        case .mediaExportFailed: return "媒体导出失败"
        case .energyPersistenceFailed: return "能耗数据保存失败"
        case .deviceStorageCritical: return "设备存储空间严重不足"
        case .deviceThermalWarning: return "设备温度过高"
        case .wirelessServiceStarted: return "无线传输服务已启动"
        case .wirelessServiceStopped: return "无线传输服务已停止"
        case .wirelessOperationFailed: return "无线传输操作失败"
        case .speechOperationFailed: return "语音识别操作失败"
        case .voiceprintOperationFailed: return "声纹操作失败"
        }
    }
}

struct DiagnosticLogEntry: Codable, Equatable, Sendable {
    let timestamp: Date
    let level: DiagnosticLogLevel
    let category: String
    let event: DiagnosticEvent
    let message: String
    let errorDomain: String?
    let errorCode: Int?
    let context: [String: String]
    let sessionID: UUID
}

/// 串行持久化业务诊断事件，并同步写入 Apple 统一日志。
final class DiagnosticLogger: @unchecked Sendable {
    static let shared = DiagnosticLogger()

    private static let allowedContextKeys: Set<String> = [
        "operation", "recordingID", "fileName", "mode", "quality", "frameRate",
        "state", "segmentCount", "reasonCode", "retryCount", "availableBytes",
        "thermalState", "appVersion", "buildNumber", "osVersion", "deviceModel"
    ]
    private static let maximumContextValueLength = 256
    private static let tailReadByteLimit: UInt64 = 2 * 1_024 * 1_024
    private static let exportFilePrefix = "SportCamera-Diagnostics-"

    private let fileManager: FileManager
    private let directoryURL: URL
    private let exportDirectoryURL: URL
    private let sessionID: UUID
    private let queue = DispatchQueue(label: "com.sportcamera.diagnostics", qos: .utility)
    private let systemLogger = Logger(subsystem: "SportCamera", category: "Diagnostics")
    private var lastAcceptedAt: [DiagnosticEvent: Date] = [:]

    let logFileURL: URL

    init(
        directoryURL: URL? = nil,
        exportDirectoryURL: URL? = nil,
        sessionID: UUID = UUID(),
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        let resolvedDirectory = directoryURL
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Diagnostics", isDirectory: true)
        self.directoryURL = resolvedDirectory
        self.exportDirectoryURL = exportDirectoryURL ?? fileManager.temporaryDirectory
        self.sessionID = sessionID
        logFileURL = resolvedDirectory.appendingPathComponent("diagnostic-log.jsonl")
    }

    /// 非阻塞提交一条固定事件；任意错误原文只以私有字段进入系统日志。
    func record(
        _ event: DiagnosticEvent,
        level: DiagnosticLogLevel? = nil,
        error: Error? = nil,
        context: [String: String] = [:],
        throttleInterval: TimeInterval? = nil,
        timestamp: Date = Date()
    ) {
        let nsError = error.map { $0 as NSError }
        let privateErrorDescription = nsError?.localizedDescription
        let entry = DiagnosticLogEntry(
            timestamp: timestamp,
            level: level ?? event.defaultLevel,
            category: event.category,
            event: event,
            message: event.message,
            errorDomain: nsError?.domain,
            errorCode: nsError?.code,
            context: Self.sanitizedContext(context),
            sessionID: sessionID
        )

        queue.async {
            if let throttleInterval,
               throttleInterval > 0,
               let lastDate = self.lastAcceptedAt[event] {
                let elapsed = timestamp.timeIntervalSince(lastDate)
                if elapsed >= 0, elapsed < throttleInterval {
                    return
                }
            }
            self.lastAcceptedAt[event] = timestamp
            self.writeSystemLog(entry, privateErrorDescription: privateErrorDescription)
            do {
                try self.append(entry)
            } catch {
                self.systemLogger.error(
                    "diagnostic.persistence.failed: \(error.localizedDescription, privacy: .private)"
                )
            }
        }
    }

    /// 等待此前提交的写入完成，主要用于测试和即将导出时同步队列。
    func flush() async {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    /// 从文件尾部读取最近的有效日志，返回顺序与文件写入顺序一致。
    func recentEntries(limit: Int = 200) async throws -> [DiagnosticLogEntry] {
        guard limit > 0 else { return [] }
        return try await perform {
            try self.readRecentEntries(limit: limit)
        }
    }

    /// 返回当前持久日志文件字节数；尚未创建时返回零。
    func logFileSize() async throws -> Int64 {
        try await perform {
            guard self.fileManager.fileExists(atPath: self.logFileURL.path) else { return 0 }
            let attributes = try self.fileManager.attributesOfItem(atPath: self.logFileURL.path)
            return (attributes[.size] as? NSNumber)?.int64Value ?? 0
        }
    }

    /// 在临时目录创建完整日志快照，不修改正在使用的原日志。
    func exportSnapshot(at date: Date = Date()) async throws -> URL {
        try await perform {
            try self.makeExportSnapshot(at: date)
        }
    }

    /// 删除持久日志和临时分享快照，并重置当前进程的限频状态。
    func clear() async throws {
        try await perform {
            try self.removeExportSnapshots()
            if self.fileManager.fileExists(atPath: self.logFileURL.path) {
                try self.fileManager.removeItem(at: self.logFileURL)
            }
            self.lastAcceptedAt.removeAll()
        }
    }

    /// 将异步调用统一排入日志队列，避免读取、导出与写入交叉。
    private func perform<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// 追加一条完整 JSONL 记录，每次写入后关闭句柄以尽快交给系统落盘。
    private func append(_ entry: DiagnosticLogEntry) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var data = try Self.makeEncoder().encode(entry)
        data.append(0x0A)

        if !fileManager.fileExists(atPath: logFileURL.path) {
            guard fileManager.createFile(atPath: logFileURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }

        let handle = try FileHandle(forWritingTo: logFileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// 有界读取文件尾部，并舍弃窗口首尾可能存在的不完整行。
    private func readRecentEntries(limit: Int) throws -> [DiagnosticLogEntry] {
        guard fileManager.fileExists(atPath: logFileURL.path) else { return [] }

        let handle = try FileHandle(forReadingFrom: logFileURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let startOffset = fileSize > Self.tailReadByteLimit
            ? fileSize - Self.tailReadByteLimit
            : 0
        try handle.seek(toOffset: startOffset)
        let data = try handle.readToEnd() ?? Data()
        guard !data.isEmpty else { return [] }

        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if startOffset > 0, !lines.isEmpty {
            lines.removeFirst()
        }
        if data.last != 0x0A, !lines.isEmpty {
            lines.removeLast()
        }

        let decoder = Self.makeDecoder()
        let entries = lines.compactMap { line in
            try? decoder.decode(DiagnosticLogEntry.self, from: Data(line))
        }
        return Array(entries.suffix(limit))
    }

    /// 复制完整日志为用户可分享的临时快照。
    private func makeExportSnapshot(at date: Date) throws -> URL {
        try fileManager.createDirectory(at: exportDirectoryURL, withIntermediateDirectories: true)
        try removeExportSnapshots()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let fileName = "\(Self.exportFilePrefix)\(formatter.string(from: date)).jsonl"
        let exportURL = exportDirectoryURL.appendingPathComponent(fileName)

        if fileManager.fileExists(atPath: exportURL.path) {
            try fileManager.removeItem(at: exportURL)
        }
        if fileManager.fileExists(atPath: logFileURL.path) {
            try fileManager.copyItem(at: logFileURL, to: exportURL)
        } else {
            guard fileManager.createFile(atPath: exportURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        return exportURL
    }

    /// 删除由日志器创建的临时分享快照，不处理临时目录中的其他文件。
    private func removeExportSnapshots() throws {
        guard fileManager.fileExists(atPath: exportDirectoryURL.path) else { return }
        let files = try fileManager.contentsOfDirectory(
            at: exportDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        for fileURL in files where fileURL.lastPathComponent.hasPrefix(Self.exportFilePrefix)
            && fileURL.pathExtension == "jsonl" {
            try fileManager.removeItem(at: fileURL)
        }
    }

    /// 丢弃未知、过长或明显包含路径和凭据的上下文字段。
    private static func sanitizedContext(_ context: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in context where allowedContextKeys.contains(key) {
            let normalized = value
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lowercaseValue = normalized.lowercased()
            guard !normalized.isEmpty,
                  !normalized.hasPrefix("/"),
                  !lowercaseValue.contains("://"),
                  !lowercaseValue.contains("bearer "),
                  !lowercaseValue.contains("authorization") else {
                continue
            }
            result[key] = String(normalized.prefix(maximumContextValueLength))
        }
        return result
    }

    /// 按持久日志级别写入 OSLog，原始错误说明始终标记为私有。
    private func writeSystemLog(
        _ entry: DiagnosticLogEntry,
        privateErrorDescription: String?
    ) {
        let event = entry.event.rawValue
        let message = entry.message
        switch entry.level {
        case .info:
            systemLogger.info("\(event, privacy: .public): \(message, privacy: .public)")
        case .warning:
            if let privateErrorDescription {
                systemLogger.warning(
                    "\(event, privacy: .public): \(message, privacy: .public); \(privateErrorDescription, privacy: .private)"
                )
            } else {
                systemLogger.warning("\(event, privacy: .public): \(message, privacy: .public)")
            }
        case .error:
            if let privateErrorDescription {
                systemLogger.error(
                    "\(event, privacy: .public): \(message, privacy: .public); \(privateErrorDescription, privacy: .private)"
                )
            } else {
                systemLogger.error("\(event, privacy: .public): \(message, privacy: .public)")
            }
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
