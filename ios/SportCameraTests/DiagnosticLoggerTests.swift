import Foundation
import XCTest
@testable import SportCamera

final class DiagnosticLoggerTests: XCTestCase {
    private var rootURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticLoggerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
        rootURL = nil
    }

    /// 验证结构化错误字段会持久化，而原始错误文本和非法上下文不会进入 JSONL。
    func testRecordPersistsSafeStructuredFields() async throws {
        let sessionID = UUID()
        let logger = makeLogger(sessionID: sessionID)
        let error = NSError(
            domain: "DiagnosticTests",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Bearer secret at /private/user/video.mov"]
        )

        logger.record(
            .recordingFailed,
            error: error,
            context: [
                "operation": "save",
                "recordingID": "recording-1",
                "fileName": "/private/user/video.mov",
                "unknown": "should-not-persist"
            ],
            timestamp: Date(timeIntervalSince1970: 1_000)
        )
        await logger.flush()

        let entries = try await logger.recentEntries()
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.event, .recordingFailed)
        XCTAssertEqual(entry.level, .error)
        XCTAssertEqual(entry.errorDomain, "DiagnosticTests")
        XCTAssertEqual(entry.errorCode, 42)
        XCTAssertEqual(entry.context, ["operation": "save", "recordingID": "recording-1"])
        XCTAssertEqual(entry.sessionID, sessionID)

        let rawLog = try String(contentsOf: logger.logFileURL, encoding: .utf8)
        XCTAssertFalse(rawLog.contains("Bearer secret"))
        XCTAssertFalse(rawLog.contains("/private/user"))
        XCTAssertFalse(rawLog.contains("unknown"))
    }

    /// 验证多个线程同时提交时仍生成完整且不丢失的日志行。
    func testConcurrentRecordsRemainComplete() async throws {
        let logger = makeLogger()

        DispatchQueue.concurrentPerform(iterations: 100) { index in
            logger.record(
                .recordingSaved,
                context: ["recordingID": "recording-\(index)"],
                timestamp: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        await logger.flush()

        let entries = try await logger.recentEntries()
        XCTAssertEqual(entries.count, 100)
        XCTAssertEqual(Set(entries.compactMap { $0.context["recordingID"] }).count, 100)

        let data = try Data(contentsOf: logger.logFileURL)
        let lines = data.split(separator: 0x0A)
        XCTAssertEqual(lines.count, 100)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNoThrow(try lines.forEach { _ = try decoder.decode(DiagnosticLogEntry.self, from: Data($0)) })
    }

    /// 验证读取接口只返回最近指定数量的日志。
    func testRecentEntriesReturnsNewestLimit() async throws {
        let logger = makeLogger()
        for index in 0..<205 {
            logger.record(
                .recordingSaved,
                context: ["recordingID": "recording-\(index)"],
                timestamp: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        await logger.flush()

        let entries = try await logger.recentEntries(limit: 200)
        XCTAssertEqual(entries.count, 200)
        XCTAssertEqual(entries.first?.context["recordingID"], "recording-5")
        XCTAssertEqual(entries.last?.context["recordingID"], "recording-204")
    }

    /// 验证同类高频事件会限频，不同事件不互相影响。
    func testThrottleUsesStableEventKey() async throws {
        let logger = makeLogger()
        let start = Date(timeIntervalSince1970: 2_000)

        logger.record(.cameraOperationFailed, throttleInterval: 60, timestamp: start)
        logger.record(.cameraOperationFailed, throttleInterval: 60, timestamp: start.addingTimeInterval(1))
        logger.record(.cameraSessionInterrupted, throttleInterval: 60, timestamp: start.addingTimeInterval(1))
        logger.record(.cameraOperationFailed, throttleInterval: 60, timestamp: start.addingTimeInterval(61))
        await logger.flush()

        let entries = try await logger.recentEntries()
        XCTAssertEqual(entries.map(\.event), [
            .cameraOperationFailed,
            .cameraSessionInterrupted,
            .cameraOperationFailed
        ])
    }

    /// 验证文件末尾损坏时，此前完整日志仍可读取。
    func testCorruptTailDoesNotHideValidEntries() async throws {
        let logger = makeLogger()
        logger.record(.appLaunch, timestamp: Date(timeIntervalSince1970: 3_000))
        logger.record(.appForeground, timestamp: Date(timeIntervalSince1970: 3_001))
        await logger.flush()

        let handle = try FileHandle(forWritingTo: logger.logFileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"event\":\"broken".utf8))
        try handle.close()

        let entries = try await logger.recentEntries()
        XCTAssertEqual(entries.map(\.event), [.appLaunch, .appForeground])
    }

    /// 验证导出请求会排在此前写入之后，并复制完整日志。
    func testExportSnapshotIncludesPendingRecord() async throws {
        let logger = makeLogger()
        logger.record(.recoveryStarted, timestamp: Date(timeIntervalSince1970: 4_000))

        let previousExportURL = try await logger.exportSnapshot(at: Date(timeIntervalSince1970: 4_001))
        let exportURL = try await logger.exportSnapshot(at: Date(timeIntervalSince1970: 4_002))
        let exported = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(exported.contains(DiagnosticEvent.recoveryStarted.rawValue))
        XCTAssertEqual(exportURL.pathExtension, "jsonl")
        XCTAssertFalse(FileManager.default.fileExists(atPath: previousExportURL.path))
    }

    /// 验证手动清空后可继续创建并写入日志。
    func testClearRemovesLogAndAllowsNewWrites() async throws {
        let logger = makeLogger()
        logger.record(.appLaunch)
        await logger.flush()
        let initialSize = try await logger.logFileSize()
        XCTAssertGreaterThan(initialSize, 0)
        let exportURL = try await logger.exportSnapshot()
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportURL.path))

        try await logger.clear()
        let clearedSize = try await logger.logFileSize()
        XCTAssertEqual(clearedSize, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exportURL.path))

        logger.record(.appForeground)
        await logger.flush()
        let newEntries = try await logger.recentEntries()
        XCTAssertEqual(newEntries.map(\.event), [.appForeground])
    }

    /// 验证日志目录不可创建时，异步写入会安全失败且不产生递归文件。
    func testUnwritableDirectoryDoesNotCrashBusinessCaller() async throws {
        let blockedURL = rootURL.appendingPathComponent("blocked")
        try Data("not-a-directory".utf8).write(to: blockedURL)
        let logger = DiagnosticLogger(
            directoryURL: blockedURL,
            exportDirectoryURL: rootURL.appendingPathComponent("exports", isDirectory: true)
        )

        logger.record(.recordingFailed)
        await logger.flush()

        XCTAssertFalse(FileManager.default.fileExists(atPath: logger.logFileURL.path))
        let entries = try await logger.recentEntries()
        XCTAssertEqual(entries, [])
    }

    /// 创建使用独立临时目录的日志器，避免测试之间共享持久文件。
    private func makeLogger(sessionID: UUID = UUID()) -> DiagnosticLogger {
        DiagnosticLogger(
            directoryURL: rootURL.appendingPathComponent("logs", isDirectory: true),
            exportDirectoryURL: rootURL.appendingPathComponent("exports", isDirectory: true),
            sessionID: sessionID
        )
    }
}
