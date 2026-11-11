import Foundation
import XCTest
@testable import SportCamera

final class RecordingMetadataTests: XCTestCase {
    private struct LegacyMetadata: Encodable {
        let id: UUID
        let fileName: String
        let fileURL: URL
        let thumbnailURL: URL?
        let createdAt: Date
        let duration: TimeInterval
        let fileSize: Int64
        let resolution: String
        let fps: Int
        let preRecordDuration: TimeInterval
        let cameraPosition: String
        let exportedToPhotoLibrary: Bool
    }

    /// 验证升级前媒体记录会得到确定的标记和相册导出状态。
    func testDecodesLegacyMetadata() throws {
        let legacy = LegacyMetadata(
            id: UUID(),
            fileName: "legacy.mov",
            fileURL: URL(fileURLWithPath: "/tmp/legacy.mov"),
            thumbnailURL: nil,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 12,
            fileSize: 1024,
            resolution: "1080p",
            fps: 30,
            preRecordDuration: 15,
            cameraPosition: "back",
            exportedToPhotoLibrary: false
        )

        let decoded = try JSONDecoder().decode(
            RecordingMetadata.self,
            from: JSONEncoder().encode(legacy)
        )

        XCTAssertEqual(decoded.fileName, legacy.fileName)
        XCTAssertEqual(decoded.photoLibraryExportState, .notExported)
        XCTAssertTrue(decoded.markers.isEmpty)
    }
}
