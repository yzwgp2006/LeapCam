import AVFoundation
import Combine
@preconcurrency import Foundation

struct RecordingRecoverySegment: Codable, Equatable {
    let id: UUID
    let fileName: String
    let startedAt: Date
    let endedAt: Date

    /// 使用当前 App 容器路径重建可合并片段。
    func makeRecordingSegment() throws -> RecordingSegment {
        RecordingSegment(
            id: id,
            url: try RecordingRecoveryStore.validatedChildURL(
                fileName: fileName,
                in: RecordingRecoveryStore.segmentDirectory
            ),
            startedAt: startedAt,
            endedAt: endedAt
        )
    }
}

struct RecordingRecoveryManifest: Codable, Equatable {
    enum Mode: String, Codable {
        case segmented
        case regular
    }

    let id: UUID
    let mode: Mode
    let createdAt: Date
    let preRecordDuration: TimeInterval
    let resolution: String
    let fps: Int
    let cameraPosition: String
    var segments: [RecordingRecoverySegment]
    var regularFileName: String?
    var markers: [RecordingMarker]

    private enum CodingKeys: String, CodingKey {
        case id
        case mode
        case createdAt
        case preRecordDuration
        case resolution
        case fps
        case cameraPosition
        case segments
        case regularFileName
        case markers
    }

    /// 创建一条可原子更新的录像恢复清单。
    init(
        id: UUID,
        mode: Mode,
        createdAt: Date,
        preRecordDuration: TimeInterval,
        resolution: String,
        fps: Int,
        cameraPosition: String,
        segments: [RecordingRecoverySegment],
        regularFileName: String?,
        markers: [RecordingMarker]
    ) {
        self.id = id
        self.mode = mode
        self.createdAt = createdAt
        self.preRecordDuration = preRecordDuration
        self.resolution = resolution
        self.fps = fps
        self.cameraPosition = cameraPosition
        self.segments = segments
        self.regularFileName = regularFileName
        self.markers = markers
    }

    /// 读取恢复清单；未包含标记字段的清单按无标记处理。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        mode = try container.decode(Mode.self, forKey: .mode)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        preRecordDuration = try container.decode(TimeInterval.self, forKey: .preRecordDuration)
        resolution = try container.decode(String.self, forKey: .resolution)
        fps = try container.decode(Int.self, forKey: .fps)
        cameraPosition = try container.decode(String.self, forKey: .cameraPosition)
        segments = try container.decode([RecordingRecoverySegment].self, forKey: .segments)
        regularFileName = try container.decodeIfPresent(String.self, forKey: .regularFileName)
        markers = try container.decodeIfPresent([RecordingMarker].self, forKey: .markers) ?? []
    }
}

struct InterruptedRecordingRecovery {
    let metadata: RecordingMetadata
    let discardedTrailingSegmentCount: Int
    let repairedManifest: Bool
}

/// 所有恢复清单读写均由内部锁保护。
final class RecordingRecoveryStore: @unchecked Sendable {
    enum RecoveryError: LocalizedError {
        case existingRecovery
        case invalidManifest
        case missingSource(String)
        case unplayableSource(String)
        case noRepairableSource
        case ambiguousRepairSource

        var errorDescription: String? {
            switch self {
            case .existingRecovery:
                return "存在尚未恢复的录像，请先完成恢复或删除残留。"
            case .invalidManifest:
                return "异常录像恢复信息已损坏。"
            case let .missingSource(fileName):
                return "恢复源文件缺失：\(fileName)。已保留全部恢复文件。"
            case let .unplayableSource(fileName):
                return "恢复源文件无法播放：\(fileName)。已保留全部恢复文件。"
            case .noRepairableSource:
                return "没有找到可安全修复的完整录像片段，已保留全部恢复文件。"
            case .ambiguousRepairSource:
                return "恢复目录中存在无法确定归属的文件，已保留全部恢复文件。"
            }
        }
    }

    static let shared = RecordingRecoveryStore()
    static let rootDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("Recordings/recovery", isDirectory: true)
    static let segmentDirectory = rootDirectory.appendingPathComponent("segments", isDirectory: true)
    static let regularDirectory = rootDirectory.appendingPathComponent("regular", isDirectory: true)

    private let fileManager: FileManager
    private let manifestURL: URL
    private let lock = NSLock()

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        manifestURL = Self.rootDirectory.appendingPathComponent("active.json")
        try? fileManager.createDirectory(at: Self.segmentDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: Self.regularDirectory, withIntermediateDirectories: true)
        cleanupUnreferencedRecoveryFiles()
    }

    /// 为预录制正式录像创建原子恢复清单。
    func beginSegmented(
        segments: [RecordingSegment],
        preRecordDuration: TimeInterval,
        resolution: String,
        fps: Int,
        cameraPosition: String
    ) throws {
        let manifest = RecordingRecoveryManifest(
            id: UUID(),
            mode: .segmented,
            createdAt: Date(),
            preRecordDuration: preRecordDuration,
            resolution: resolution,
            fps: fps,
            cameraPosition: cameraPosition,
            segments: segments.map(Self.makeRecoverySegment),
            regularFileName: nil,
            markers: []
        )
        try create(manifest)
    }

    /// 为普通录像登记稳定目录中的临时文件。
    func beginRegular(
        fileURL: URL,
        resolution: String,
        fps: Int,
        cameraPosition: String
    ) throws {
        let manifest = RecordingRecoveryManifest(
            id: UUID(),
            mode: .regular,
            createdAt: Date(),
            preRecordDuration: 0,
            resolution: resolution,
            fps: fps,
            cameraPosition: cameraPosition,
            segments: [],
            regularFileName: fileURL.lastPathComponent,
            markers: []
        )
        try create(manifest)
    }

    /// 将新完成的受保护片段追加到当前恢复清单。
    func append(_ segment: RecordingSegment) throws {
        lock.lock()
        defer { lock.unlock() }
        var manifest = try loadUnlocked()
        guard manifest.mode == .segmented else { throw RecoveryError.invalidManifest }
        let recoverySegment = Self.makeRecoverySegment(segment)
        if let index = manifest.segments.firstIndex(where: { $0.id == segment.id }) {
            manifest.segments[index] = recoverySegment
        } else {
            manifest.segments.append(recoverySegment)
        }
        manifest.segments.sort { $0.startedAt < $1.startedAt }
        try saveUnlocked(manifest)
    }

    /// 将停止录制后的完整受保护片段快照一次性核对并原子写入清单。
    func reconcileCompletedSegments(_ segments: [RecordingSegment]) throws {
        lock.lock()
        defer { lock.unlock() }
        var manifest = try loadUnlocked()
        guard manifest.mode == .segmented else { throw RecoveryError.invalidManifest }

        let completedIDs = Set(segments.map(\.id))
        let completedFileNames = Set(segments.map { $0.url.lastPathComponent })
        guard completedIDs.count == segments.count,
              completedFileNames.count == segments.count else {
            throw RecoveryError.invalidManifest
        }

        var reconciled = Dictionary(uniqueKeysWithValues: manifest.segments.map { ($0.id, $0) })
        for segment in segments {
            let recoverySegment = Self.makeRecoverySegment(segment)
            let sourceURL = try Self.validatedChildURL(
                fileName: recoverySegment.fileName,
                in: Self.segmentDirectory
            )
            guard segment.url.standardizedFileURL == sourceURL else {
                throw RecoveryError.invalidManifest
            }
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                throw RecoveryError.missingSource(recoverySegment.fileName)
            }
            reconciled[recoverySegment.id] = recoverySegment
        }
        manifest.segments = reconciled.values.sorted { $0.startedAt < $1.startedAt }
        try saveUnlocked(manifest)
    }

    /// 将录像中的精彩时间点同步写入恢复清单。
    func appendMarker(_ marker: RecordingMarker) throws {
        lock.lock()
        defer { lock.unlock() }
        var manifest = try loadUnlocked()
        guard !manifest.markers.contains(where: { $0.id == marker.id }) else { return }
        manifest.markers.append(marker)
        manifest.markers.sort { $0.offset < $1.offset }
        try saveUnlocked(manifest)
    }

    /// 读取当前待恢复录像。
    func load() throws -> RecordingRecoveryManifest? {
        lock.lock()
        defer { lock.unlock() }
        guard fileManager.fileExists(atPath: manifestURL.path) else { return nil }
        return try loadUnlocked()
    }

    /// 正常入库完成后删除恢复清单，源文件由录制流程清理。
    func complete() throws {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: manifestURL.path) {
            try fileManager.removeItem(at: manifestURL)
        }
    }

    /// 删除恢复清单及其仍然存在的源文件。
    func discardPendingRecovery() throws {
        lock.lock()
        defer { lock.unlock() }
        guard fileManager.fileExists(atPath: manifestURL.path) else { return }

        if let manifest = try? loadUnlocked() {
            for segment in manifest.segments {
                guard let url = try? Self.validatedChildURL(
                    fileName: segment.fileName,
                    in: Self.segmentDirectory
                ) else { continue }
                if fileManager.fileExists(atPath: url.path) {
                    try? fileManager.removeItem(at: url)
                }
            }
            if let regularFileName = manifest.regularFileName {
                guard let url = try? Self.validatedChildURL(
                    fileName: regularFileName,
                    in: Self.regularDirectory
                ) else { throw RecoveryError.invalidManifest }
                if fileManager.fileExists(atPath: url.path) {
                    try? fileManager.removeItem(at: url)
                }
            }
        } else {
            // 用户已明确选择删除损坏恢复资料，此时清空无法逐项解析的受控目录。
            try removeContents(of: Self.segmentDirectory)
            try removeContents(of: Self.regularDirectory)
        }
        try fileManager.removeItem(at: manifestURL)
    }

    /// 返回损坏清单修复所需的受控 MOV 文件，不接受目录外文件或符号链接。
    func sourceFilesForManifestRepair() throws -> (segments: [URL], regular: [URL]) {
        lock.lock()
        defer { lock.unlock() }
        return (
            try repairSourceFiles(in: Self.segmentDirectory),
            try repairSourceFiles(in: Self.regularDirectory)
        )
    }

    /// 备份无法解码的原清单，并以重建清单原子替换。
    func replaceCorruptManifest(with manifest: RecordingRecoveryManifest) throws {
        lock.lock()
        defer { lock.unlock() }
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            throw RecoveryError.invalidManifest
        }
        if (try? loadUnlocked()) != nil {
            return
        }

        let originalData = try Data(contentsOf: manifestURL)
        let backupURL = Self.rootDirectory
            .appendingPathComponent("active-corrupt-\(UUID().uuidString)")
            .appendingPathExtension("json")
        try originalData.write(to: backupURL, options: .atomic)
        try saveUnlocked(manifest)
    }

    private func create(_ manifest: RecordingRecoveryManifest) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !fileManager.fileExists(atPath: manifestURL.path) else {
            throw RecoveryError.existingRecovery
        }
        try saveUnlocked(manifest)
    }

    private func loadUnlocked() throws -> RecordingRecoveryManifest {
        do {
            let data = try Data(contentsOf: manifestURL)
            let manifest = try JSONDecoder().decode(RecordingRecoveryManifest.self, from: data)
            try validate(manifest)
            return manifest
        } catch {
            throw RecoveryError.invalidManifest
        }
    }

    private func saveUnlocked(_ manifest: RecordingRecoveryManifest) throws {
        try validate(manifest)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL, options: .atomic)
    }

    /// 校验清单结构以及所有源文件名均为预期目录下的 MOV 直接子项。
    private func validate(_ manifest: RecordingRecoveryManifest) throws {
        let segmentIDs = Set(manifest.segments.map(\.id))
        let segmentFileNames = Set(manifest.segments.map(\.fileName))
        guard segmentIDs.count == manifest.segments.count,
              segmentFileNames.count == manifest.segments.count else {
            throw RecoveryError.invalidManifest
        }
        for segment in manifest.segments {
            _ = try Self.validatedChildURL(fileName: segment.fileName, in: Self.segmentDirectory)
        }
        switch manifest.mode {
        case .segmented:
            guard manifest.regularFileName == nil else { throw RecoveryError.invalidManifest }
        case .regular:
            guard manifest.segments.isEmpty, let regularFileName = manifest.regularFileName else {
                throw RecoveryError.invalidManifest
            }
            _ = try Self.validatedChildURL(fileName: regularFileName, in: Self.regularDirectory)
        }
    }

    /// 只接受指定目录中的单层 MOV 文件名，拒绝路径分隔符和路径穿越。
    static func validatedChildURL(fileName: String, in directory: URL) throws -> URL {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.contains("/"),
              !fileName.contains("\\"),
              (fileName as NSString).lastPathComponent == fileName,
              URL(fileURLWithPath: fileName).pathExtension.lowercased() == "mov",
              !URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent.isEmpty else {
            throw RecoveryError.invalidManifest
        }
        let parent = directory.standardizedFileURL
        let child = parent.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
        guard child.deletingLastPathComponent() == parent else {
            throw RecoveryError.invalidManifest
        }
        let resolvedParent = parent.resolvingSymlinksInPath()
        let resolvedChild = child.resolvingSymlinksInPath()
        guard resolvedChild.deletingLastPathComponent() == resolvedParent else {
            throw RecoveryError.invalidManifest
        }
        return child
    }

    /// 清空无法从损坏清单中精确定位的恢复目录。
    private func removeContents(of directory: URL) throws {
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        for url in contents {
            try? fileManager.removeItem(at: url)
        }
    }

    /// 枚举恢复目录中的直属 MOV；遇到越界链接时停止修复而不是忽略。
    private func repairSourceFiles(in directory: URL) throws -> [URL] {
        let contents = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return try contents.compactMap { url in
            guard url.pathExtension.lowercased() == "mov" else { return nil }
            let validatedURL = try Self.validatedChildURL(
                fileName: url.lastPathComponent,
                in: directory
            )
            let values = try validatedURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else {
                throw RecoveryError.ambiguousRepairSource
            }
            return validatedURL
        }
    }

    /// 启动时清理上次仅缓存阶段强退遗留、且未被恢复清单引用的文件。
    private func cleanupUnreferencedRecoveryFiles() {
        guard fileManager.fileExists(atPath: manifestURL.path) else {
            try? removeContents(of: Self.segmentDirectory)
            try? removeContents(of: Self.regularDirectory)
            return
        }
        guard let manifest = try? loadUnlocked() else { return }

        let protectedSegments = Set(manifest.segments.map(\.fileName))
        if let files = try? fileManager.contentsOfDirectory(
            at: Self.segmentDirectory,
            includingPropertiesForKeys: nil
        ) {
            for file in files where !protectedSegments.contains(file.lastPathComponent) {
                try? fileManager.removeItem(at: file)
            }
        }

        let protectedRegularFile = manifest.regularFileName
        if let files = try? fileManager.contentsOfDirectory(
            at: Self.regularDirectory,
            includingPropertiesForKeys: nil
        ) {
            for file in files where file.lastPathComponent != protectedRegularFile {
                try? fileManager.removeItem(at: file)
            }
        }
    }

    private static func makeRecoverySegment(_ segment: RecordingSegment) -> RecordingRecoverySegment {
        RecordingRecoverySegment(
            id: segment.id,
            fileName: segment.url.lastPathComponent,
            startedAt: segment.startedAt,
            endedAt: segment.endedAt
        )
    }
}

@MainActor
final class RecordingCoordinator: ObservableObject {
    @Published private(set) var state: RecordingState = .idle

    private let videoMerger = VideoMerger()
    private let recoveryStore = RecordingRecoveryStore.shared
    private let diagnosticLogger = DiagnosticLogger.shared

    func transition(to newState: RecordingState) {
        state = newState
    }

    func triggerRecording(
        rollingBufferRecorder: RollingBufferRecorder,
        preRecordDuration: TimeInterval,
        resolution: String,
        fps: Int,
        cameraPosition: String
    ) throws -> TimeInterval {
        do {
            let capture = try rollingBufferRecorder.capturePreRecordSegments { segments in
                try self.recoveryStore.beginSegmented(
                    segments: segments,
                    preRecordDuration: preRecordDuration,
                    resolution: resolution,
                    fps: fps,
                    cameraPosition: cameraPosition
                )
            }
            state = .recording
            diagnosticLogger.record(
                .recordingStarted,
                context: [
                    "mode": "segmented",
                    "quality": resolution,
                    "frameRate": String(fps),
                    "segmentCount": String(capture.segments.count)
                ]
            )
            return capture.timelineOffset
        } catch {
            diagnosticLogger.record(
                .recordingFailed,
                error: error,
                context: [
                    "operation": "beginSegmented",
                    "mode": "segmented",
                    "quality": resolution,
                    "frameRate": String(fps)
                ]
            )
            throw error
        }
    }

    func stopAndExport(
        rollingBufferRecorder: RollingBufferRecorder,
        repository: RecordingRepository,
        preRecordDuration _: TimeInterval,
        resolution _: String,
        fps _: Int,
        markers _: [RecordingMarker]
    ) async throws -> RecordingMetadata {
        await MainActor.run {
            state = .finishing
        }

        let completedSegments = await rollingBufferRecorder.finishAndDrain()
        let manifest: RecordingRecoveryManifest
        let mergedURL: URL
        let duration: TimeInterval
        do {
            try recoveryStore.reconcileCompletedSegments(completedSegments)

            await MainActor.run {
                state = .exporting
            }

            guard let loadedManifest = try recoveryStore.load(), loadedManifest.mode == .segmented else {
                throw RecordingRecoveryStore.RecoveryError.invalidManifest
            }
            manifest = loadedManifest
            let segments = try await validatedSegments(from: manifest.segments)
            let outputURL = await MainActor.run {
                repository.videoDirectory
                    .appendingPathComponent(manifest.id.uuidString)
                    .appendingPathExtension("mov")
            }
            if await VideoMerger.isCompletedOutput(at: outputURL) {
                mergedURL = outputURL
            } else {
                mergedURL = try await videoMerger.merge(segments: segments, outputURL: outputURL)
            }
            duration = try await videoDuration(for: mergedURL)
        } catch {
            diagnosticLogger.record(
                .recordingFailed,
                error: error,
                context: [
                    "operation": "exportSegmented",
                    "mode": "segmented",
                    "segmentCount": String(completedSegments.count)
                ]
            )
            throw error
        }

        let metadata = try await MainActor.run {
            var metadata = try repository.makeMetadata(
                for: mergedURL,
                preRecordDuration: manifest.preRecordDuration,
                resolution: manifest.resolution,
                fps: manifest.fps,
                cameraPosition: manifest.cameraPosition,
                duration: duration,
                markers: manifest.markers
            )
            metadata.createdAt = manifest.createdAt
            return metadata
        }

        try await MainActor.run {
            if let existingRecording = repository.recording(fileName: metadata.fileName) {
                try repository.replace(existingRecording, with: metadata)
            } else {
                try repository.add(metadata)
            }
            state = .idle
        }

        do {
            try recoveryStore.discardPendingRecovery()
        } catch {
            diagnosticLogger.record(
                .recordingFailed,
                error: error,
                context: [
                    "operation": "cleanupSegmentedRecovery",
                    "recordingID": manifest.id.uuidString,
                    "fileName": metadata.fileName,
                    "mode": "segmented"
                ]
            )
            throw error
        }
        rollingBufferRecorder.clear(force: true)
        diagnosticLogger.record(
            .recordingSaved,
            context: [
                "recordingID": manifest.id.uuidString,
                "fileName": metadata.fileName,
                "mode": "segmented",
                "quality": manifest.resolution,
                "frameRate": String(manifest.fps),
                "segmentCount": String(manifest.segments.count)
            ]
        )
        return metadata
    }

    /// 自动恢复完整片段；只允许舍弃异常退出时未封口的末尾片段。
    func recoverInterruptedRecording(repository: RecordingRepository) async throws -> InterruptedRecordingRecovery? {
        let manifest: RecordingRecoveryManifest
        let repairedManifest: Bool
        do {
            guard let loadedManifest = try recoveryStore.load() else { return nil }
            manifest = loadedManifest
            repairedManifest = false
            diagnosticLogger.record(
                .recoveryStarted,
                context: [
                    "recordingID": manifest.id.uuidString,
                    "mode": manifest.mode.rawValue,
                    "segmentCount": String(manifest.segments.count)
                ]
            )
        } catch RecordingRecoveryStore.RecoveryError.invalidManifest {
            diagnosticLogger.record(
                .recoveryStarted,
                context: ["reasonCode": "invalidManifest"]
            )
            do {
                manifest = try await rebuildCorruptManifest()
                try recoveryStore.replaceCorruptManifest(with: manifest)
                repairedManifest = true
            } catch {
                diagnosticLogger.record(
                    .recoveryFailed,
                    error: error,
                    context: recoveryFailureContext(
                        operation: "repairManifest",
                        error: error
                    )
                )
                throw error
            }
        } catch {
            diagnosticLogger.record(
                .recoveryFailed,
                error: error,
                context: recoveryFailureContext(operation: "loadManifest", error: error)
            )
            throw error
        }
        let outputURL = await MainActor.run {
            repository.videoDirectory
                .appendingPathComponent(manifest.id.uuidString)
                .appendingPathExtension("mov")
        }
        let recoveredURL: URL
        var discardedTrailingSegmentCount = 0
        let duration: TimeInterval
        do {
            switch manifest.mode {
            case .segmented:
                if await VideoMerger.isCompletedOutput(at: outputURL) {
                    recoveredURL = outputURL
                } else {
                    let recovery = try await recoverableInterruptedSegments(from: manifest.segments)
                    discardedTrailingSegmentCount = recovery.discardedTrailingSegmentCount
                    recoveredURL = try await videoMerger.merge(
                        segments: recovery.segments,
                        outputURL: outputURL
                    )
                }
            case .regular:
                if await isPlayableVideo(at: outputURL) {
                    recoveredURL = outputURL
                } else {
                    guard let regularFileName = manifest.regularFileName else {
                        throw RecordingRecoveryStore.RecoveryError.invalidManifest
                    }
                    let sourceURL = try RecordingRecoveryStore.validatedChildURL(
                        fileName: regularFileName,
                        in: RecordingRecoveryStore.regularDirectory
                    )
                    guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                        throw RecordingRecoveryStore.RecoveryError.missingSource(regularFileName)
                    }
                    guard await isPlayableVideo(at: sourceURL) else {
                        throw RecordingRecoveryStore.RecoveryError.unplayableSource(regularFileName)
                    }
                    if FileManager.default.fileExists(atPath: outputURL.path) {
                        _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: sourceURL)
                    } else {
                        try FileManager.default.moveItem(at: sourceURL, to: outputURL)
                    }
                    recoveredURL = outputURL
                }
            }
            duration = try await videoDuration(for: recoveredURL)
        } catch {
            diagnosticLogger.record(
                .recoveryFailed,
                error: error,
                context: recoveryFailureContext(
                    operation: "recoverMedia",
                    manifest: manifest,
                    error: error
                )
            )
            throw error
        }

        let metadata = try await MainActor.run {
            var metadata = try repository.makeMetadata(
                for: recoveredURL,
                preRecordDuration: manifest.preRecordDuration,
                resolution: manifest.resolution,
                fps: manifest.fps,
                cameraPosition: manifest.cameraPosition,
                duration: duration,
                markers: manifest.markers
            )
            metadata.createdAt = manifest.createdAt
            return metadata
        }
        try await MainActor.run {
            if let existingRecording = repository.recording(fileName: outputURL.lastPathComponent) {
                try repository.replace(existingRecording, with: metadata)
            } else {
                try repository.add(metadata)
            }
        }
        do {
            try recoveryStore.discardPendingRecovery()
        } catch {
            diagnosticLogger.record(
                .recoveryFailed,
                error: error,
                context: recoveryFailureContext(
                    operation: "cleanupRecovery",
                    manifest: manifest,
                    error: error
                )
            )
            throw error
        }
        await MainActor.run { state = .idle }
        var completionContext = [
            "recordingID": manifest.id.uuidString,
            "fileName": metadata.fileName,
            "mode": manifest.mode.rawValue,
            "segmentCount": String(manifest.segments.count)
        ]
        if repairedManifest {
            completionContext["reasonCode"] = "manifestRepaired"
        } else if discardedTrailingSegmentCount > 0 {
            completionContext["reasonCode"] = "trailingSegmentsDiscarded"
        }
        diagnosticLogger.record(.recoveryCompleted, context: completionContext)
        return InterruptedRecordingRecovery(
            metadata: metadata,
            discardedTrailingSegmentCount: discardedTrailingSegmentCount,
            repairedManifest: repairedManifest
        )
    }

    /// 为恢复错误补充固定操作、模式和安全文件名上下文。
    private func recoveryFailureContext(
        operation: String,
        manifest: RecordingRecoveryManifest? = nil,
        error: Error
    ) -> [String: String] {
        var context = ["operation": operation]
        if let manifest {
            context["recordingID"] = manifest.id.uuidString
            context["mode"] = manifest.mode.rawValue
            context["segmentCount"] = String(manifest.segments.count)
        }
        guard let recoveryError = error as? RecordingRecoveryStore.RecoveryError else {
            return context
        }
        switch recoveryError {
        case .existingRecovery:
            context["reasonCode"] = "existingRecovery"
        case .invalidManifest:
            context["reasonCode"] = "invalidManifest"
        case .missingSource(let fileName):
            context["reasonCode"] = "missingSource"
            context["fileName"] = fileName
        case .unplayableSource(let fileName):
            context["reasonCode"] = "unplayableSource"
            context["fileName"] = fileName
        case .noRepairableSource:
            context["reasonCode"] = "noRepairableSource"
        case .ambiguousRepairSource:
            context["reasonCode"] = "ambiguousRepairSource"
        }
        return context
    }

    private func videoDuration(for url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        return try await asset.load(.duration).seconds
    }

    /// 恢复必须完整包含清单中的每个分段，任何缺失或损坏都立即失败。
    private func validatedSegments(
        from recoverySegments: [RecordingRecoverySegment]
    ) async throws -> [RecordingSegment] {
        guard !recoverySegments.isEmpty else {
            throw RecordingRecoveryStore.RecoveryError.invalidManifest
        }
        var segments: [RecordingSegment] = []
        for recoverySegment in recoverySegments.sorted(by: { $0.startedAt < $1.startedAt }) {
            let segment = try recoverySegment.makeRecordingSegment()
            guard FileManager.default.fileExists(atPath: segment.url.path) else {
                throw RecordingRecoveryStore.RecoveryError.missingSource(recoverySegment.fileName)
            }
            guard await isPlayableVideo(at: segment.url) else {
                throw RecordingRecoveryStore.RecoveryError.unplayableSource(recoverySegment.fileName)
            }
            segments.append(segment)
        }
        return segments
    }

    /// 恢复异常中断录像时，可舍弃连续的未完成尾段，但绝不跨过中间坏段拼接。
    private func recoverableInterruptedSegments(
        from recoverySegments: [RecordingRecoverySegment]
    ) async throws -> (segments: [RecordingSegment], discardedTrailingSegmentCount: Int) {
        let sortedRecoverySegments = recoverySegments.sorted { $0.startedAt < $1.startedAt }
        guard !sortedRecoverySegments.isEmpty else {
            throw RecordingRecoveryStore.RecoveryError.invalidManifest
        }

        var segments: [RecordingSegment] = []
        var playableStates: [Bool] = []
        var firstError: RecordingRecoveryStore.RecoveryError?
        for recoverySegment in sortedRecoverySegments {
            let segment = try recoverySegment.makeRecordingSegment()
            segments.append(segment)
            if !FileManager.default.fileExists(atPath: segment.url.path) {
                playableStates.append(false)
                if firstError == nil {
                    firstError = .missingSource(recoverySegment.fileName)
                }
            } else if await isPlayableVideo(at: segment.url) {
                playableStates.append(true)
            } else {
                playableStates.append(false)
                if firstError == nil {
                    firstError = .unplayableSource(recoverySegment.fileName)
                }
            }
        }

        guard let prefixLength = Self.recoverablePrefixLength(for: playableStates) else {
            throw firstError ?? RecordingRecoveryStore.RecoveryError.invalidManifest
        }
        return (
            Array(segments.prefix(prefixLength)),
            segments.count - prefixLength
        )
    }

    /// 返回连续可播放前缀长度；坏段后再次出现好段时拒绝产生中间缺口。
    nonisolated static func recoverablePrefixLength(for playableStates: [Bool]) -> Int? {
        guard !playableStates.isEmpty else { return nil }
        guard let firstInvalidIndex = playableStates.firstIndex(of: false) else {
            return playableStates.count
        }
        guard firstInvalidIndex > 0,
              !playableStates[firstInvalidIndex...].contains(true) else {
            return nil
        }
        return firstInvalidIndex
    }

    /// 从受控恢复目录推断唯一录像模式；混合来源或多个普通文件均拒绝猜测。
    nonisolated static func inferredRepairMode(
        segmentFileCount: Int,
        regularFileCount: Int
    ) -> RecordingRecoveryManifest.Mode? {
        if segmentFileCount > 0, regularFileCount == 0 {
            return .segmented
        }
        if segmentFileCount == 0, regularFileCount == 1 {
            return .regular
        }
        return nil
    }

    /// 根据恢复目录中的完整视频重建最小清单，未知标记和预录时长不做猜测。
    private func rebuildCorruptManifest() async throws -> RecordingRecoveryManifest {
        let sourceFiles = try recoveryStore.sourceFilesForManifestRepair()
        guard let mode = Self.inferredRepairMode(
            segmentFileCount: sourceFiles.segments.count,
            regularFileCount: sourceFiles.regular.count
        ) else {
            if sourceFiles.segments.isEmpty, sourceFiles.regular.isEmpty {
                throw RecordingRecoveryStore.RecoveryError.noRepairableSource
            }
            throw RecordingRecoveryStore.RecoveryError.ambiguousRepairSource
        }

        switch mode {
        case .regular:
            let sourceURL = sourceFiles.regular[0]
            guard let videoInfo = await recoveryVideoInfo(at: sourceURL) else {
                throw RecordingRecoveryStore.RecoveryError.unplayableSource(sourceURL.lastPathComponent)
            }
            return RecordingRecoveryManifest(
                id: UUID(),
                mode: .regular,
                createdAt: recoveryFileDate(for: sourceURL),
                preRecordDuration: 0,
                resolution: videoInfo.resolution,
                fps: videoInfo.fps,
                cameraPosition: "back",
                segments: [],
                regularFileName: sourceURL.lastPathComponent,
                markers: []
            )
        case .segmented:
            return try await rebuildSegmentedManifest(from: sourceFiles.segments)
        }
    }

    /// 按文件时间重建分段顺序，并继续沿用只允许坏尾段的安全规则。
    private func rebuildSegmentedManifest(from sourceURLs: [URL]) async throws -> RecordingRecoveryManifest {
        let sortedURLs = sourceURLs.sorted { lhs, rhs in
            let leftDate = recoveryFileDate(for: lhs)
            let rightDate = recoveryFileDate(for: rhs)
            return leftDate == rightDate
                ? lhs.lastPathComponent < rhs.lastPathComponent
                : leftDate < rightDate
        }
        var videoInfos: [(duration: TimeInterval, resolution: String, fps: Int)?] = []
        for sourceURL in sortedURLs {
            videoInfos.append(await recoveryVideoInfo(at: sourceURL))
        }
        guard Self.recoverablePrefixLength(for: videoInfos.map { $0 != nil }) != nil,
              let firstVideoInfo = videoInfos.compactMap({ $0 }).first else {
            throw RecordingRecoveryStore.RecoveryError.noRepairableSource
        }

        var cursor = recoveryFileDate(for: sortedURLs[0])
        let segments = zip(sortedURLs, videoInfos).map { sourceURL, videoInfo in
            let startedAt = cursor
            let endedAt = cursor.addingTimeInterval(videoInfo?.duration ?? 0)
            cursor = endedAt
            return RecordingRecoverySegment(
                id: UUID(uuidString: sourceURL.deletingPathExtension().lastPathComponent) ?? UUID(),
                fileName: sourceURL.lastPathComponent,
                startedAt: startedAt,
                endedAt: endedAt
            )
        }
        return RecordingRecoveryManifest(
            id: UUID(),
            mode: .segmented,
            createdAt: segments[0].startedAt,
            preRecordDuration: 0,
            resolution: firstVideoInfo.resolution,
            fps: firstVideoInfo.fps,
            cameraPosition: "back",
            segments: segments,
            regularFileName: nil,
            markers: []
        )
    }

    /// 读取恢复文件时间；缺失属性时使用固定值，保证排序结果稳定。
    private func recoveryFileDate(for url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return values?.creationDate ?? values?.contentModificationDate ?? .distantPast
    }

    /// 提取重建清单需要的视频时长、画面尺寸和帧率。
    private func recoveryVideoInfo(
        at url: URL
    ) async -> (duration: TimeInterval, resolution: String, fps: Int)? {
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let timeRange = try await track.load(.timeRange)
            guard timeRange.duration.isNumeric,
                  CMTimeCompare(timeRange.duration, .zero) > 0,
                  timeRange.duration.seconds.isFinite else { return nil }
            let naturalSize = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let displayedSize = naturalSize.applying(transform)
            let nominalFrameRate = try await track.load(.nominalFrameRate)
            return (
                timeRange.duration.seconds,
                "\(Int(abs(displayedSize.width).rounded()))x\(Int(abs(displayedSize.height).rounded()))",
                max(0, Int(nominalFrameRate.rounded()))
            )
        } catch {
            return nil
        }
    }

    /// 验证文件包含可读取的正时长视频轨。
    private func isPlayableVideo(at url: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            let asset = AVURLAsset(url: url)
            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                return false
            }
            let timeRange = try await videoTrack.load(.timeRange)
            return timeRange.duration.isNumeric && CMTimeCompare(timeRange.duration, .zero) > 0
        } catch {
            return false
        }
    }

}
