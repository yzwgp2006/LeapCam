import Foundation
import XCTest
@testable import SportCamera

final class RecordingSafetyTests: XCTestCase {
    /// 验证锁定竖屏界面后，拍摄方向仍由设备物理方向决定。
    func testCameraOrientationUsesPhysicalDeviceOrientation() {
        XCTAssertEqual(CameraOrientation(deviceOrientation: .portrait), .portrait)
        XCTAssertEqual(CameraOrientation(deviceOrientation: .landscapeLeft), .landscapeLeft)
        XCTAssertEqual(CameraOrientation(deviceOrientation: .landscapeRight), .landscapeRight)
        XCTAssertNil(CameraOrientation(deviceOrientation: .faceUp))
        XCTAssertNil(CameraOrientation(deviceOrientation: .faceDown))
        XCTAssertNil(CameraOrientation(deviceOrientation: .unknown))
    }

    /// 验证缓存过期清理不会删除正式录像已经保护的分段。
    func testExpiredCleanupPreservesProtectedSegment() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let protectedURL = directory.appendingPathComponent("protected.mov")
        let removableURL = directory.appendingPathComponent("removable.mov")
        try Data([1]).write(to: protectedURL)
        try Data([2]).write(to: removableURL)

        let now = Date()
        let protectedSegment = RecordingSegment(
            id: UUID(),
            url: protectedURL,
            startedAt: now.addingTimeInterval(-4),
            endedAt: now.addingTimeInterval(-3)
        )
        let removableSegment = RecordingSegment(
            id: UUID(),
            url: removableURL,
            startedAt: now.addingTimeInterval(-2),
            endedAt: now.addingTimeInterval(-1)
        )
        let store = SegmentStore()
        store.add(protectedSegment)
        store.add(removableSegment)
        store.protect([protectedSegment])

        store.removeExpired(olderThan: 0, now: now)

        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: removableURL.path))
        XCTAssertEqual(store.allProtectedSegments(), [protectedSegment])
    }

    /// 验证恢复清单只能引用恢复目录中的单层 MOV 文件名。
    func testRecoveryPathRejectsTraversal() throws {
        XCTAssertThrowsError(
            try RecordingRecoveryStore.validatedChildURL(
                fileName: "../metadata.json",
                in: RecordingRecoveryStore.segmentDirectory
            )
        )
        let url = try RecordingRecoveryStore.validatedChildURL(
            fileName: "segment.mov",
            in: RecordingRecoveryStore.segmentDirectory
        )
        XCTAssertEqual(url.lastPathComponent, "segment.mov")
    }

    /// 验证恢复文件不能通过符号链接逃离指定目录。
    func testRecoveryPathRejectsEscapingSymlink() throws {
        let parentDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let outsideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: parentDirectory)
            try? FileManager.default.removeItem(at: outsideDirectory)
        }

        let outsideFile = outsideDirectory.appendingPathComponent("outside.mov")
        try Data([1]).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: parentDirectory.appendingPathComponent("linked.mov"),
            withDestinationURL: outsideFile
        )

        XCTAssertThrowsError(
            try RecordingRecoveryStore.validatedChildURL(
                fileName: "linked.mov",
                in: parentDirectory
            )
        )
    }

    /// 验证异常恢复只舍弃连续坏尾段，不跨过中间坏段拼接不完整录像。
    func testInterruptedRecoveryOnlyAllowsInvalidTrailingSegments() {
        XCTAssertEqual(
            RecordingCoordinator.recoverablePrefixLength(for: [true, true, false]),
            2
        )
        XCTAssertEqual(
            RecordingCoordinator.recoverablePrefixLength(for: [true, true]),
            2
        )
        XCTAssertNil(RecordingCoordinator.recoverablePrefixLength(for: [true, false, true]))
        XCTAssertNil(RecordingCoordinator.recoverablePrefixLength(for: [false]))
        XCTAssertNil(RecordingCoordinator.recoverablePrefixLength(for: []))
    }

    /// 验证损坏清单只能从唯一且明确的恢复目录推断录像模式。
    func testCorruptManifestRepairRequiresUnambiguousSourceMode() {
        XCTAssertEqual(
            RecordingCoordinator.inferredRepairMode(segmentFileCount: 3, regularFileCount: 0),
            .segmented
        )
        XCTAssertEqual(
            RecordingCoordinator.inferredRepairMode(segmentFileCount: 0, regularFileCount: 1),
            .regular
        )
        XCTAssertNil(RecordingCoordinator.inferredRepairMode(segmentFileCount: 1, regularFileCount: 1))
        XCTAssertNil(RecordingCoordinator.inferredRepairMode(segmentFileCount: 0, regularFileCount: 2))
        XCTAssertNil(RecordingCoordinator.inferredRepairMode(segmentFileCount: 0, regularFileCount: 0))
    }

    /// 验证损坏恢复清单会留下可按顺序回溯的开始和失败事件。
    @MainActor
    func testCorruptRecoveryWritesStartedAndFailedDiagnostics() async throws {
        _ = RecordingRecoveryStore.shared
        try resetRecoveryArtifacts()
        defer { try? resetRecoveryArtifacts() }

        let logger = DiagnosticLogger.shared
        try await logger.clear()
        let manifestURL = RecordingRecoveryStore.rootDirectory.appendingPathComponent("active.json")
        try Data("{invalid".utf8).write(to: manifestURL, options: .atomic)

        let coordinator = RecordingCoordinator()
        let repository = RecordingRepository()
        do {
            _ = try await coordinator.recoverInterruptedRecording(repository: repository)
            XCTFail("损坏且没有可修复来源的清单不应恢复成功")
        } catch {
            // 预期失败，下面验证业务边界生成的诊断事件。
        }

        await logger.flush()
        let entries = try await logger.recentEntries()
        let recoveryEntries = entries.filter {
            $0.event == .recoveryStarted || $0.event == .recoveryFailed
        }
        XCTAssertEqual(recoveryEntries.map(\.event), [.recoveryStarted, .recoveryFailed])
        XCTAssertEqual(recoveryEntries.first?.context["reasonCode"], "invalidManifest")
        XCTAssertEqual(recoveryEntries.last?.context["operation"], "repairManifest")
        XCTAssertEqual(recoveryEntries.last?.context["reasonCode"], "noRepairableSource")
    }

    /// 清空测试 App 容器中的恢复清单与两类恢复素材。
    private func resetRecoveryArtifacts() throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: RecordingRecoveryStore.segmentDirectory,
            withIntermediateDirectories: true
        )
        try fileManager.createDirectory(
            at: RecordingRecoveryStore.regularDirectory,
            withIntermediateDirectories: true
        )
        let manifestURL = RecordingRecoveryStore.rootDirectory.appendingPathComponent("active.json")
        if fileManager.fileExists(atPath: manifestURL.path) {
            try fileManager.removeItem(at: manifestURL)
        }
        for directory in [RecordingRecoveryStore.segmentDirectory, RecordingRecoveryStore.regularDirectory] {
            let files = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
            for file in files {
                try fileManager.removeItem(at: file)
            }
        }
    }
}
