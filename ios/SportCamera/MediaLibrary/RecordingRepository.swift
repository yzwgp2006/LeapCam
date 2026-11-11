import AVFoundation
import Combine
import Foundation
import UIKit

@MainActor
final class RecordingRepository: ObservableObject {
    private enum StorageRoot: String, Codable {
        case videos
        case thumbnails
    }

    private struct DeleteTransaction: Codable {
        let recordingID: UUID
        let entries: [DeleteTransactionEntry]
    }

    private struct DeleteTransactionEntry: Codable {
        let sourceRoot: StorageRoot
        let sourceFileName: String
        let trashFileName: String
    }

    @Published private(set) var recordings: [RecordingMetadata] = []

    private let fileManager: FileManager
    private let metadataURL: URL
    private let thumbnailGenerator = ThumbnailGenerator()
    private let trashDirectory: URL
    private let deleteManifestName = "transaction.json"
    private let diagnosticLogger = DiagnosticLogger.shared

    let rootDirectory: URL
    let videoDirectory: URL
    let thumbnailDirectory: URL

    /// 初始化目录、恢复未完成删除事务并启动孤儿视频扫描。
    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        rootDirectory = URL.applicationSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
        videoDirectory = rootDirectory.appendingPathComponent("videos", isDirectory: true)
        thumbnailDirectory = rootDirectory.appendingPathComponent("thumbnails", isDirectory: true)
        trashDirectory = rootDirectory.appendingPathComponent("trash", isDirectory: true)
        metadataURL = rootDirectory.appendingPathComponent("metadata.json")

        createDirectoriesIfNeeded()
        let metadataChanged = load()
        let hasUnresolvedDeleteTransaction = recoverDeleteTransactions()
        if (!hasUnresolvedDeleteTransaction && removeMissingAndDuplicateRecordings()) || metadataChanged {
            do {
                try save()
            } catch {
                diagnosticLogger.record(
                    .mediaPersistenceFailed,
                    error: error,
                    context: ["operation": "normalizeMetadata"]
                )
            }
        }
        Task { [weak self] in
            await self?.rebuildMetadataForOrphanedVideos()
        }
    }

    /// 持久化新增录像，保存失败时回滚内存记录并保留视频文件。
    func add(_ recording: RecordingMetadata) throws {
        guard validatedVideoURL(fileName: recording.fileName) == recording.fileURL.standardizedFileURL,
              recording.thumbnailURL.map({
                  validatedThumbnailURL(fileName: $0.lastPathComponent) == $0.standardizedFileURL
               }) ?? true,
               !recordings.contains(where: { $0.fileName == recording.fileName }) else {
            let error = CocoaError(.fileWriteInvalidFileName)
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: diagnosticContext(operation: "addMetadata", recording: recording)
            )
            throw error
        }
        recordings.insert(recording, at: 0)
        do {
            try save()
        } catch {
            recordings.removeAll { $0.id == recording.id }
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: diagnosticContext(operation: "addMetadata", recording: recording)
            )
            throw error
        }
        Task { [weak self] in
            await self?.generateThumbnailIfNeeded(for: recording.id)
        }
    }

    /// 通过持久化事务清单删除录像，使崩溃后的恢复或清理保持确定性。
    func delete(_ recording: RecordingMetadata) throws {
        do {
            try performDelete(recording)
        } catch {
            diagnosticLogger.record(
                .mediaDeleteFailed,
                error: error,
                context: diagnosticContext(operation: "deleteRecording", recording: recording)
            )
            throw error
        }
    }

    /// 执行可回滚删除事务，错误统一由公开入口记录一次。
    private func performDelete(_ recording: RecordingMetadata) throws {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        let storedRecording = recordings[index]
        let transactionDirectory = trashDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard isDirectChild(transactionDirectory, of: trashDirectory) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }

        var sources: [(url: URL, root: StorageRoot)] = [
            (storedRecording.fileURL, .videos),
            (VideoMerger.completionMarkerURL(for: storedRecording.fileURL), .videos)
        ]
        if let thumbnailURL = storedRecording.thumbnailURL {
            sources.append((thumbnailURL, .thumbnails))
        }
        let entries = try sources.map { source in
            try makeDeleteEntry(sourceURL: source.url, root: source.root)
        }
        try fileManager.createDirectory(at: transactionDirectory, withIntermediateDirectories: true)
        let transaction = DeleteTransaction(recordingID: storedRecording.id, entries: entries)
        let manifestURL = transactionDirectory.appendingPathComponent(deleteManifestName)
        do {
            try JSONEncoder().encode(transaction).write(to: manifestURL, options: .atomic)
        } catch {
            try? fileManager.removeItem(at: transactionDirectory)
            throw error
        }

        do {
            for entry in entries {
                let sourceURL = try sourceURL(for: entry)
                let trashURL = try trashURL(for: entry, transactionDirectory: transactionDirectory)
                guard fileManager.fileExists(atPath: sourceURL.path) else { continue }
                try fileManager.moveItem(at: sourceURL, to: trashURL)
            }
        } catch {
            let moveError = error
            do {
                try restoreDeleteTransaction(transaction, in: transactionDirectory)
                try? fileManager.removeItem(at: transactionDirectory)
            } catch let rollbackError {
                throw rollbackError
            }
            throw moveError
        }

        recordings.remove(at: index)
        do {
            try save()
        } catch {
            let saveError = error
            recordings.insert(storedRecording, at: index)
            do {
                try restoreDeleteTransaction(transaction, in: transactionDirectory)
                try? fileManager.removeItem(at: transactionDirectory)
            } catch let rollbackError {
                throw rollbackError
            }
            throw saveError
        }
        do {
            try fileManager.removeItem(at: transactionDirectory)
        } catch {
            diagnosticLogger.record(
                .mediaDeleteFailed,
                error: error,
                context: diagnosticContext(
                    operation: "cleanupDeleteTransaction",
                    recording: storedRecording
                )
            )
        }
    }

    /// 在调用系统相册前持久化待确认状态，阻止崩溃后重复创建资源。
    func beginPhotoLibraryExport(_ recording: RecordingMetadata) throws -> Bool {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }),
              recordings[index].photoLibraryExportState == .notExported else { return false }
        let previousRecording = recordings[index]
        recordings[index].photoLibraryExportState = .pendingConfirmation
        do {
            try save()
        } catch {
            recordings[index] = previousRecording
            diagnosticLogger.record(
                .mediaExportFailed,
                error: error,
                context: diagnosticContext(operation: "beginPhotoLibraryExport", recording: recording)
            )
            throw error
        }
        return true
    }

    /// Photos 明确返回失败时撤销待确认状态，允许用户修正原因后重试。
    func cancelPhotoLibraryExport(_ recording: RecordingMetadata) throws {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }),
              recordings[index].photoLibraryExportState == .pendingConfirmation else { return }
        let previousRecording = recordings[index]
        recordings[index].photoLibraryExportState = .notExported
        do {
            try save()
        } catch {
            recordings[index] = previousRecording
            diagnosticLogger.record(
                .mediaExportFailed,
                error: error,
                context: diagnosticContext(operation: "cancelPhotoLibraryExport", recording: recording)
            )
            throw error
        }
    }

    /// 持久化相册资源标识；保存失败时恢复待确认状态。
    func markExported(_ recording: RecordingMetadata, localIdentifier: String?) throws {
        guard let index = recordings.firstIndex(where: { $0.id == recording.id }) else { return }
        let previousRecording = recordings[index]
        recordings[index].exportedToPhotoLibrary = true
        recordings[index].photoLibraryLocalIdentifier = localIdentifier
        recordings[index].photoLibraryExportState = .exported
        do {
            try save()
        } catch {
            recordings[index] = previousRecording
            diagnosticLogger.record(
                .mediaExportFailed,
                error: error,
                context: diagnosticContext(operation: "markPhotoLibraryExported", recording: recording)
            )
            throw error
        }
    }

    /// 从受控视频文件生成经过时长和标记校验的元数据。
    func makeMetadata(
        for fileURL: URL,
        preRecordDuration: TimeInterval,
        resolution: String,
        fps: Int,
        cameraPosition: String,
        duration: TimeInterval = 0,
        markers: [RecordingMarker] = []
    ) throws -> RecordingMetadata {
        guard let safeFileURL = validatedVideoURL(fileName: fileURL.lastPathComponent),
              safeFileURL == fileURL.standardizedFileURL else {
            let error = CocoaError(.fileReadInvalidFileName)
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: [
                    "operation": "makeMetadata",
                    "fileName": fileURL.lastPathComponent
                ]
            )
            throw error
        }
        do {
            let values = try safeFileURL.resourceValues(forKeys: [.fileSizeKey])
            let outputDuration = duration.isFinite ? max(0, duration) : 0
            let validMarkers = markers
                .filter { $0.offset.isFinite }
                .map { marker in
                    RecordingMarker(
                        id: marker.id,
                        offset: min(max(marker.offset, 0), outputDuration),
                        createdAt: marker.createdAt
                    )
                }
                .sorted { $0.offset < $1.offset }
            return RecordingMetadata(
                id: UUID(),
                fileName: safeFileURL.lastPathComponent,
                fileURL: safeFileURL,
                thumbnailURL: nil,
                createdAt: Date(),
                duration: duration,
                fileSize: Int64(values.fileSize ?? 0),
                resolution: resolution,
                fps: fps,
                preRecordDuration: preRecordDuration,
                cameraPosition: cameraPosition,
                exportedToPhotoLibrary: false,
                photoLibraryLocalIdentifier: nil,
                markers: validMarkers
            )
        } catch {
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: [
                    "operation": "makeMetadata",
                    "fileName": safeFileURL.lastPathComponent
                ]
            )
            throw error
        }
    }

    /// 用重建后的成片信息替换同一条恢复记录，并保留原相册导出状态。
    func replace(_ existing: RecordingMetadata, with rebuilt: RecordingMetadata) throws {
        guard validatedVideoURL(fileName: rebuilt.fileName) == rebuilt.fileURL.standardizedFileURL else {
            let error = CocoaError(.fileReadInvalidFileName)
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: diagnosticContext(operation: "replaceMetadata", recording: rebuilt)
            )
            throw error
        }
        guard let index = recordings.firstIndex(where: { $0.id == existing.id }) else {
            try add(rebuilt)
            return
        }
        let replacement = RecordingMetadata(
            id: existing.id,
            fileName: rebuilt.fileName,
            fileURL: rebuilt.fileURL,
            thumbnailURL: nil,
            createdAt: existing.createdAt,
            duration: rebuilt.duration,
            fileSize: rebuilt.fileSize,
            resolution: rebuilt.resolution,
            fps: rebuilt.fps,
            preRecordDuration: rebuilt.preRecordDuration,
            cameraPosition: rebuilt.cameraPosition,
            exportedToPhotoLibrary: existing.exportedToPhotoLibrary,
            photoLibraryLocalIdentifier: existing.photoLibraryLocalIdentifier,
            photoLibraryExportState: existing.photoLibraryExportState,
            markers: rebuilt.markers
        )
        recordings[index] = replacement
        do {
            try save()
        } catch {
            recordings[index] = existing
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: diagnosticContext(operation: "replaceMetadata", recording: rebuilt)
            )
            throw error
        }
        if let thumbnailURL = existing.thumbnailURL {
            try? fileManager.removeItem(at: thumbnailURL)
        }
        Task { [weak self] in
            await self?.generateThumbnailIfNeeded(for: replacement.id)
        }
    }

    /// 按成片文件名查找已经持久化的录像，供异常恢复幂等重试使用。
    func recording(fileName: String) -> RecordingMetadata? {
        guard validatedVideoURL(fileName: fileName) != nil else { return nil }
        return recordings.first { $0.fileName == fileName }
    }

    /// 后台为旧录像和生成失败的记录补齐缩略图。
    func generateMissingThumbnails() async {
        let candidates = recordings.map { ($0.id, $0.thumbnailURL) }
        for (id, thumbnailURL) in candidates {
            if let thumbnailURL, await thumbnailGenerator.isValidThumbnail(at: thumbnailURL) {
                continue
            }
            await generateThumbnailIfNeeded(for: id)
        }
    }

    /// 清除文件已经不存在的元数据记录。
    func cleanupMissingFiles() {
        if removeMissingAndDuplicateRecordings() {
            do {
                try save()
            } catch {
                diagnosticLogger.record(
                    .mediaPersistenceFailed,
                    error: error,
                    context: ["operation": "cleanupMetadata"]
                )
            }
        }
    }

    /// 创建媒体库使用的受控目录。
    private func createDirectoriesIfNeeded() {
        try? fileManager.createDirectory(at: videoDirectory, withIntermediateDirectories: true, attributes: nil)
        try? fileManager.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true, attributes: nil)
        try? fileManager.createDirectory(at: trashDirectory, withIntermediateDirectories: true, attributes: nil)
    }

    /// 读取并规范化元数据，损坏时备份原文件且丢弃越界条目。
    private func load() -> Bool {
        guard let data = try? Data(contentsOf: metadataURL) else { return false }
        let decoder = JSONDecoder()
        var metadataWasCorrupt = false
        if let decoded = try? decoder.decode([RecordingMetadata].self, from: data) {
            recordings = decoded
        } else if let objects = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            recordings = objects.compactMap { object in
                guard let itemData = try? JSONSerialization.data(withJSONObject: object) else { return nil }
                return try? decoder.decode(RecordingMetadata.self, from: itemData)
            }
            metadataWasCorrupt = true
        } else {
            recordings = []
            metadataWasCorrupt = true
        }
        if metadataWasCorrupt {
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                level: .warning,
                context: [
                    "operation": "loadMetadata",
                    "reasonCode": "corruptMetadata"
                ]
            )
            guard backupCorruptMetadata(data) else { return false }
        }

        let decodedCount = recordings.count
        recordings = recordings.compactMap { recording in
            guard let fileURL = validatedVideoURL(fileName: recording.fileName) else { return nil }
            var updatedRecording = recording
            updatedRecording.fileName = fileURL.lastPathComponent
            updatedRecording.fileURL = fileURL
            if let thumbnailURL = recording.thumbnailURL {
                updatedRecording.thumbnailURL = validatedThumbnailURL(fileName: thumbnailURL.lastPathComponent)
            }
            return updatedRecording
        }
        return metadataWasCorrupt || recordings.count != decodedCount
    }

    /// 原子保存当前媒体元数据。
    private func save() throws {
        let data = try JSONEncoder().encode(recordings)
        try data.write(to: metadataURL, options: [.atomic])
    }

    /// 为指定录像生成缩略图，完成时再次确认记录仍存在。
    private func generateThumbnailIfNeeded(for id: UUID) async {
        guard let recording = recordings.first(where: { $0.id == id }) else { return }
        if let thumbnailURL = recording.thumbnailURL,
           await thumbnailGenerator.isValidThumbnail(at: thumbnailURL) {
            return
        }

        guard let outputURL = validatedThumbnailURL(fileName: "\(id.uuidString).jpg"),
              validatedVideoURL(fileName: recording.fileName) == recording.fileURL.standardizedFileURL else {
            return
        }
        do {
            let thumbnailURL = try await thumbnailGenerator.generateThumbnail(
                for: recording.fileURL,
                outputURL: outputURL
            )
            guard let index = recordings.firstIndex(where: { $0.id == id }) else {
                try? fileManager.removeItem(at: thumbnailURL)
                return
            }
            let previousRecording = recordings[index]
            recordings[index].thumbnailURL = thumbnailURL
            do {
                try save()
            } catch {
                recordings[index] = previousRecording
                throw error
            }
        } catch {
            try? fileManager.removeItem(at: outputURL)
        }
    }

    /// 将损坏元数据原样保存到独立备份，随后由视频目录扫描重建缺失记录。
    private func backupCorruptMetadata(_ data: Data) -> Bool {
        let backupURL = rootDirectory
            .appendingPathComponent("metadata-corrupt-\(UUID().uuidString)")
            .appendingPathExtension("json")
        do {
            try data.write(to: backupURL, options: .atomic)
            return true
        } catch {
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: ["operation": "backupCorruptMetadata"]
            )
            return false
        }
    }

    /// 扫描可播放的孤儿 MOV，并以轨道信息重建最小元数据。
    private func rebuildMetadataForOrphanedVideos() async {
        let knownFileNames = Set(recordings.map(\.fileName))
        let scannedRecordings = await Self.scanOrphanedVideos(
            in: videoDirectory,
            excluding: knownFileNames
        )

        var currentFileNames = Set(recordings.map(\.fileName))
        var currentIDs = Set(recordings.map(\.id))
        let rebuiltRecordings = scannedRecordings.filter { recording in
            guard validatedVideoURL(fileName: recording.fileName) == recording.fileURL.standardizedFileURL,
                  currentFileNames.insert(recording.fileName).inserted,
                  currentIDs.insert(recording.id).inserted else { return false }
            return true
        }
        guard !rebuiltRecordings.isEmpty else {
            if !fileManager.fileExists(atPath: metadataURL.path) {
                try? save()
            }
            return
        }

        let previousRecordings = recordings
        recordings.append(contentsOf: rebuiltRecordings)
        recordings.sort { $0.createdAt > $1.createdAt }
        do {
            try save()
        } catch {
            recordings = previousRecordings
            diagnosticLogger.record(
                .mediaPersistenceFailed,
                error: error,
                context: ["operation": "rebuildOrphanMetadata"]
            )
            return
        }
        for recording in rebuiltRecordings {
            await generateThumbnailIfNeeded(for: recording.id)
        }
    }

    /// 在后台枚举并检查视频，避免目录和轨道读取阻塞主线程。
    nonisolated private static func scanOrphanedVideos(
        in videoDirectory: URL,
        excluding knownFileNames: Set<String>
    ) async -> [RecordingMetadata] {
        await Task.detached(priority: .utility) {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: videoDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return [] }

            var rebuiltRecordings: [RecordingMetadata] = []
            for fileURL in files where fileURL.pathExtension.lowercased() == "mov" {
                guard Self.isDirectChildURL(fileURL, of: videoDirectory),
                      !knownFileNames.contains(fileURL.lastPathComponent),
                      let videoInfo = await Self.inspectVideo(at: fileURL) else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                rebuiltRecordings.append(
                    RecordingMetadata(
                        id: UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent) ?? UUID(),
                        fileName: fileURL.lastPathComponent,
                        fileURL: fileURL.standardizedFileURL,
                        thumbnailURL: nil,
                        createdAt: values?.contentModificationDate ?? Date(),
                        duration: videoInfo.duration,
                        fileSize: Int64(values?.fileSize ?? 0),
                        resolution: videoInfo.resolution,
                        fps: videoInfo.fps,
                        preRecordDuration: 0,
                        cameraPosition: "unknown",
                        exportedToPhotoLibrary: false,
                        photoLibraryLocalIdentifier: nil,
                        markers: []
                    )
                )
            }
            return rebuiltRecordings
        }.value
    }

    /// 异步读取视频轨道并返回恢复元数据所需信息。
    nonisolated private static func inspectVideo(at url: URL) async -> (duration: TimeInterval, resolution: String, fps: Int)? {
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let timeRange = try await track.load(.timeRange)
            guard timeRange.duration.isNumeric,
                  CMTimeCompare(timeRange.duration, .zero) > 0 else { return nil }
            let naturalSize = try await track.load(.naturalSize)
            let preferredTransform = try await track.load(.preferredTransform)
            let size = naturalSize.applying(preferredTransform)
            let frameRate = try await track.load(.nominalFrameRate)
            return (
                timeRange.duration.seconds,
                "\(Int(abs(size.width).rounded()))x\(Int(abs(size.height).rounded()))",
                max(0, Int(frameRate.rounded()))
            )
        } catch {
            return nil
        }
    }

    /// 启动时按元数据是否仍存在来恢复文件或完成事务清理。
    private func recoverDeleteTransactions() -> Bool {
        let directories: [URL]
        do {
            directories = try fileManager.contentsOfDirectory(
                at: trashDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            diagnosticLogger.record(
                .mediaDeleteFailed,
                error: error,
                context: ["operation": "listDeleteTransactions"]
            )
            return true
        }

        var hasUnresolvedTransaction = false

        for transactionDirectory in directories where isDirectChild(transactionDirectory, of: trashDirectory) {
            let manifestURL = transactionDirectory.appendingPathComponent(deleteManifestName)
            let transaction: DeleteTransaction
            do {
                let data = try Data(contentsOf: manifestURL)
                transaction = try JSONDecoder().decode(DeleteTransaction.self, from: data)
            } catch {
                diagnosticLogger.record(
                    .mediaDeleteFailed,
                    error: error,
                    context: [
                        "operation": "loadDeleteTransaction",
                        "fileName": deleteManifestName,
                        "reasonCode": "invalidManifest"
                    ]
                )
                hasUnresolvedTransaction = true
                continue
            }
            if recordings.contains(where: { $0.id == transaction.recordingID }) {
                do {
                    try restoreDeleteTransaction(transaction, in: transactionDirectory)
                } catch {
                    diagnosticLogger.record(
                        .mediaDeleteFailed,
                        error: error,
                        context: [
                            "operation": "restoreDeleteTransaction",
                            "recordingID": transaction.recordingID.uuidString
                        ]
                    )
                    hasUnresolvedTransaction = true
                    continue
                }
            }
            do {
                try fileManager.removeItem(at: transactionDirectory)
            } catch {
                diagnosticLogger.record(
                    .mediaDeleteFailed,
                    error: error,
                    context: [
                        "operation": "cleanupDeleteTransaction",
                        "recordingID": transaction.recordingID.uuidString
                    ]
                )
            }
        }
        return hasUnresolvedTransaction
    }

    /// 构造媒体日志使用的固定操作、录像标识和安全文件名。
    private func diagnosticContext(
        operation: String,
        recording: RecordingMetadata
    ) -> [String: String] {
        [
            "operation": operation,
            "recordingID": recording.id.uuidString,
            "fileName": (recording.fileName as NSString).lastPathComponent
        ]
    }

    /// 根据事务清单把已移动文件恢复到各自受控根目录。
    private func restoreDeleteTransaction(
        _ transaction: DeleteTransaction,
        in transactionDirectory: URL
    ) throws {
        for entry in transaction.entries.reversed() {
            let sourceURL = try sourceURL(for: entry)
            let trashURL = try trashURL(for: entry, transactionDirectory: transactionDirectory)
            guard fileManager.fileExists(atPath: trashURL.path) else { continue }
            if fileManager.fileExists(atPath: sourceURL.path) {
                continue
            }
            try fileManager.moveItem(at: trashURL, to: sourceURL)
        }
    }

    /// 为受控源文件创建不冲突的事务条目。
    private func makeDeleteEntry(sourceURL: URL, root: StorageRoot) throws -> DeleteTransactionEntry {
        let expectedURL: URL?
        switch root {
        case .videos:
            expectedURL = validatedVideoURL(fileName: sourceURL.lastPathComponent)
        case .thumbnails:
            expectedURL = validatedThumbnailURL(fileName: sourceURL.lastPathComponent)
        }
        guard expectedURL == sourceURL.standardizedFileURL else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return DeleteTransactionEntry(
            sourceRoot: root,
            sourceFileName: sourceURL.lastPathComponent,
            trashFileName: UUID().uuidString
        )
    }

    /// 将事务条目解析为经过根目录约束的源路径。
    private func sourceURL(for entry: DeleteTransactionEntry) throws -> URL {
        let url: URL?
        switch entry.sourceRoot {
        case .videos:
            url = validatedVideoURL(fileName: entry.sourceFileName)
        case .thumbnails:
            url = validatedThumbnailURL(fileName: entry.sourceFileName)
        }
        guard let url else { throw CocoaError(.fileReadInvalidFileName) }
        return url
    }

    /// 将事务条目解析为当前事务目录内的安全回收路径。
    private func trashURL(
        for entry: DeleteTransactionEntry,
        transactionDirectory: URL
    ) throws -> URL {
        guard isDirectChild(transactionDirectory, of: trashDirectory),
              isValidPathComponent(entry.trashFileName) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let url = transactionDirectory.appendingPathComponent(entry.trashFileName).standardizedFileURL
        guard isDirectChild(url, of: transactionDirectory) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return url
    }

    /// 构造视频根目录下的安全直属文件路径。
    private func validatedVideoURL(fileName: String) -> URL? {
        validatedURL(fileName: fileName, root: videoDirectory)
    }

    /// 构造缩略图根目录下的安全直属文件路径。
    private func validatedThumbnailURL(fileName: String) -> URL? {
        validatedURL(fileName: fileName, root: thumbnailDirectory)
    }

    /// 验证文件名并限制结果为指定根目录的直属文件。
    private func validatedURL(fileName: String, root: URL) -> URL? {
        guard isValidPathComponent(fileName) else { return nil }
        let url = root.appendingPathComponent(fileName).standardizedFileURL
        return isDirectChild(url, of: root) ? url : nil
    }

    /// 判断字符串能否安全用作单个路径组件。
    private func isValidPathComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\\")
            && !value.contains("\0")
    }

    /// 验证路径在词法与符号链接解析后都属于指定根目录直属文件。
    private func isDirectChild(_ url: URL, of root: URL) -> Bool {
        Self.isDirectChildURL(url, of: root)
    }

    /// 提供不依赖主线程状态的安全直属路径判断。
    nonisolated private static func isDirectChildURL(_ url: URL, of root: URL) -> Bool {
        let standardizedURL = url.standardizedFileURL
        let standardizedRoot = root.standardizedFileURL
        guard standardizedURL.deletingLastPathComponent() == standardizedRoot else { return false }
        let resolvedURL = standardizedURL.resolvingSymlinksInPath()
        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath()
        return resolvedURL.deletingLastPathComponent() == resolvedRoot
    }

    /// 删除缺失、越界或文件名重复的记录并返回是否发生变化。
    private func removeMissingAndDuplicateRecordings() -> Bool {
        let previousRecordings = recordings
        var fileNames = Set<String>()
        recordings.removeAll { recording in
            guard validatedVideoURL(fileName: recording.fileName) == recording.fileURL.standardizedFileURL,
                  fileNames.insert(recording.fileName).inserted else { return true }
            return !fileManager.fileExists(atPath: recording.fileURL.path)
        }
        return recordings != previousRecordings
    }
}
