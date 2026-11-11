import Foundation
import XCTest
@testable import SportCamera

final class WirelessTransferTests: XCTestCase {
    /// 传输路径只允许媒体根目录中的直接普通文件。
    func testValidatedDirectChildRejectsOutsideAndNestedFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        let outsideRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outsideRoot)
        }

        let directFile = root.appendingPathComponent("direct.mov")
        let nestedFile = nested.appendingPathComponent("nested.mov")
        let outsideFile = outsideRoot.appendingPathComponent("outside.mov")
        try Data("direct".utf8).write(to: directFile)
        try Data("nested".utf8).write(to: nestedFile)
        try Data("outside".utf8).write(to: outsideFile)

        XCTAssertEqual(
            WirelessTransferPathPolicy.validatedDirectChild(directFile, of: root),
            directFile.standardizedFileURL
        )
        XCTAssertNil(WirelessTransferPathPolicy.validatedDirectChild(nestedFile, of: root))
        XCTAssertNil(WirelessTransferPathPolicy.validatedDirectChild(outsideFile, of: root))
    }

    /// 指向根目录外的符号链接不能借用合法文件名进入传输范围。
    func testValidatedDirectChildRejectsEscapingSymlink() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let outsideRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outsideRoot)
        }

        let outsideFile = outsideRoot.appendingPathComponent("outside.mov")
        let link = root.appendingPathComponent("link.mov")
        try Data("outside".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFile)

        XCTAssertNil(WirelessTransferPathPolicy.validatedDirectChild(link, of: root))
    }

    /// 下载文件名保持跨平台安全，并保留原始容器扩展名。
    func testDownloadFileNameUsesStableSafeFormat() {
        let video = WirelessTransferVideo(
            id: UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!,
            fileURL: URL(fileURLWithPath: "/tmp/source.mov"),
            thumbnailURL: nil,
            createdAt: Date(timeIntervalSince1970: 0),
            duration: 12,
            fileSize: 1024,
            resolution: "1080p",
            fps: 50,
            preRecordDuration: 15,
            markerCount: 0
        )

        XCTAssertEqual(
            video.downloadFileName,
            "SportCamera_19700101_000000_1080p_50fps_00112233.mov"
        )
        XCTAssertFalse(video.downloadFileName.contains("/"))
        XCTAssertFalse(video.downloadFileName.contains(":"))
    }

    /// 健康接口使用跨平台协议约定的 lowerCamelCase 设备字段。
    func testHealthPayloadUsesProtocolDeviceIDKey() throws {
        let payload = WirelessTransferHealthPayload(
            status: "ok",
            apiVersion: 1,
            deviceID: "phone-id",
            deviceName: "SportCamera",
            platform: "ios"
        )

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        )
        XCTAssertEqual(object["deviceId"] as? String, "phone-id")
        XCTAssertNil(object["deviceID"])
    }

    /// 配对请求按共同协议读取 Rust 接收端发送的 lowerCamelCase 缩写字段。
    func testPairingRequestDecodesProtocolKeys() throws {
        let data = Data(
            #"{"requestId":"request-id","deviceId":"receiver-id","name":"Mac","platform":"macos","token":null}"#.utf8
        )

        let request = try JSONDecoder().decode(WirelessTransferPairingRequest.self, from: data)
        XCTAssertEqual(request.requestID, "request-id")
        XCTAssertEqual(request.deviceID, "receiver-id")
    }

    /// 文件 ETag 对同一版本保持稳定，并在文件大小变化后更新。
    func testEntityTagTracksFileVersion() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        try Data("first".utf8).write(to: fileURL)
        let firstTag = try XCTUnwrap(WirelessTransferFileMetadata.entityTag(for: fileURL))
        XCTAssertTrue(firstTag.hasPrefix("\"") && firstTag.hasSuffix("\""))
        XCTAssertEqual(firstTag, WirelessTransferFileMetadata.entityTag(for: fileURL))

        try Data("second-version".utf8).write(to: fileURL)
        XCTAssertNotEqual(firstTag, WirelessTransferFileMetadata.entityTag(for: fileURL))
    }
}
