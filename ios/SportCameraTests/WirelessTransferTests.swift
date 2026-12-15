import Foundation
import FlyingFox
import XCTest
@testable import SportCamera

final class WirelessTransferTests: XCTestCase {
    func testQueueClaimReplayAndProgressAreIdempotent() async throws {
        let store = try queueFixture()
        let video = queueVideo()
        let created = try await store.create(deviceId: "phone", receiverId: "receiver", videos: [video])
        let request = UUID()
        let claimed = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: request)
        let replay = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: request)
        XCTAssertEqual(claimed.attemptId, replay.attemptId)
        let update = WirelessTransferProgress(attemptId: claimed.attemptId!, sequence: 1, state: .completed, transferred: 3, message: nil)
        _ = try await store.progress(queueId: created.queueId, receiverId: "receiver", videoId: video.id, update: update)
        let completed = try await store.progress(queueId: created.queueId, receiverId: "receiver", videoId: video.id, update: update)
        XCTAssertEqual(completed.state, .completed)
        XCTAssertEqual(completed.items.count, 1)
    }

    func testQueueRejectsWrongReceiverAndOldAttempt() async throws {
        let store = try queueFixture()
        let video = queueVideo()
        let created = try await store.create(deviceId: "phone", receiverId: "receiver", videos: [video])
        do { _ = try await store.visible(to: "other"); XCTFail("其他可信电脑不能控制清单") }
        catch let error as WirelessTransferQueueError { XCTAssertEqual(error.status, 403) }
        let first = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: UUID())
        try await store.interrupt(message: "测试中断")
        let next = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: UUID())
        XCTAssertNotEqual(first.attemptId, next.attemptId)
        do {
            _ = try await store.progress(queueId: created.queueId, receiverId: "receiver", videoId: video.id,
                update: .init(attemptId: first.attemptId!, sequence: 99, state: .completed, transferred: 3, message: nil))
            XCTFail("旧轮次不能写入")
        } catch let error as WirelessTransferQueueError { XCTAssertEqual(error.status, 409) }
        try await store.cancel()
        do { _ = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: UUID()); XCTFail("取消不能复活") }
        catch let error as WirelessTransferQueueError { XCTAssertEqual(error.status, 409) }
    }

    func testQueuePartialFailureAndReloadPreserveCompletedItems() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json")
        let store = try WirelessTransferQueueStore(url: url)
        let a = queueVideo(), b = queueVideo()
        let created = try await store.create(deviceId: "phone", receiverId: "receiver", videos: [a, b])
        let first = try await store.claim(queueId: created.queueId, receiverId: "receiver", requestId: UUID())
        _ = try await store.progress(queueId: created.queueId, receiverId: "receiver", videoId: a.id,
            update: .init(attemptId: first.attemptId!, sequence: 1, state: .completed, transferred: 3, message: nil))
        let failed = try await store.progress(queueId: created.queueId, receiverId: "receiver", videoId: b.id,
            update: .init(attemptId: first.attemptId!, sequence: 1, state: .failed, transferred: 1, message: "网络中断"))
        XCTAssertEqual(failed.state, .interrupted)
        let reloaded = try WirelessTransferQueueStore(url: url)
        let next = try await reloaded.claim(queueId: created.queueId, receiverId: "receiver", requestId: UUID())
        XCTAssertEqual(next.items[0].state, .completed)
        XCTAssertEqual(next.items[1].state, .pending)
        _ = try await reloaded.progress(queueId: created.queueId, receiverId: "receiver", videoId: b.id,
            update: .init(attemptId: next.attemptId!, sequence: 1, state: .downloading, transferred: 2, message: nil))
        let restarted = try WirelessTransferQueueStore(url: url)
        let snapshot = await restarted.snapshot()
        XCTAssertEqual(snapshot?.state, .interrupted)
        XCTAssertEqual(snapshot?.items[1].state, .pending)
        XCTAssertEqual(snapshot?.items[1].transferred, 2)
        XCTAssertEqual(snapshot?.items[0].video.markers.first?.offset, 2)
    }

    func testQueueRejectsIncompleteSuccessAndActiveReplacement() async throws {
        let store = try queueFixture()
        let video = queueVideo()
        let queue = try await store.create(deviceId: "phone", receiverId: "receiver", videos: [video])
        do { _ = try await store.create(deviceId: "phone", receiverId: "other", videos: [video]); XCTFail("不能覆盖活动清单") }
        catch let error as WirelessTransferQueueError { XCTAssertEqual(error.status, 409) }
        let claim = try await store.claim(queueId: queue.queueId, receiverId: "receiver", requestId: UUID())
        do {
            _ = try await store.progress(queueId: queue.queueId, receiverId: "receiver", videoId: video.id,
                update: .init(attemptId: claim.attemptId!, sequence: 1, state: .completed, transferred: 2, message: nil))
            XCTFail("不完整文件不能标完成")
        } catch let error as WirelessTransferQueueError { XCTAssertEqual(error.status, 409) }
    }

    private func queueFixture() throws -> WirelessTransferQueueStore {
        try WirelessTransferQueueStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json"))
    }

    private func queueVideo() -> WirelessTransferVideoPayload {
        WirelessTransferVideoPayload(id: UUID(), fileName: "sample.mp4", createdAt: Date(), duration: 24,
            fileSize: 3, resolution: "640x360", fps: 24, preRecordDuration: 0,
            markers: [.init(id: UUID(), offset: 2, createdAt: Date())], etag: "\"etag\"", thumbnailPath: nil, downloadPath: "/api/v2/videos/test/file")
    }

    /// UTC 日期相同的录像在本地跨午夜时必须分组，组内按真实拍摄时间倒序。
    func testMediaDateGroupsUseLocalDayAndNewestFirst() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let parser = ISO8601DateFormatter()
        let previous = mediaFixture(date: parser.date(from: "2026-11-10T15:59:00Z")!)
        let first = mediaFixture(date: parser.date(from: "2026-11-10T16:01:00Z")!)
        let latest = mediaFixture(date: parser.date(from: "2026-11-10T18:00:00Z")!)
        let groups = WirelessTransferCatalog.dateGroups([first, previous, latest], calendar: calendar)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(calendar.component(.day, from: groups[0].date), 11)
        XCTAssertEqual(groups[0].recordings.map(\.id), [latest.id, first.id])
        XCTAssertEqual(groups[1].recordings.map(\.id), [previous.id])
    }

    /// 同一可读文件的恢复状态和大小变化，都必须阻止发布，而不是只在界面提示。
    func testTransferEligibilityRejectsRecoveringAndChangedMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var recording = mediaFixture(date: Date())
        recording.fileURL = root.appendingPathComponent("\(recording.id.uuidString).mov")
        try Data("abc".utf8).write(to: recording.fileURL)
        recording.fileSize = 3
        XCTAssertNil(WirelessTransferCatalog.unavailableReason(for: recording, in: root, recoveringID: nil))
        XCTAssertNotNil(WirelessTransferCatalog.unavailableReason(for: recording, in: root, recoveringID: recording.id))
        try Data("changed".utf8).write(to: recording.fileURL)
        XCTAssertNotNil(WirelessTransferCatalog.unavailableReason(for: recording, in: root, recoveringID: nil))
    }

    /// 无文件、零时长、非有限时长都不能进入发送清单。
    func testTransferEligibilityRejectsMissingAndUnfinishedMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var recording = mediaFixture(date: Date())
        recording.fileURL = root.appendingPathComponent("missing.mov")
        XCTAssertNotNil(WirelessTransferCatalog.unavailableReason(for: recording, in: root, recoveringID: nil))
        try Data("abc".utf8).write(to: recording.fileURL)
        recording.fileSize = 3
        for duration in [0.0, -.infinity, .nan] {
            recording.duration = duration
            XCTAssertNotNil(WirelessTransferCatalog.unavailableReason(for: recording, in: root, recoveringID: nil))
        }
    }

    private func mediaFixture(date: Date) -> RecordingMetadata {
        RecordingMetadata(
            id: UUID(), fileName: "sample.mov", fileURL: URL(fileURLWithPath: "/sample.mov"),
            thumbnailURL: nil, createdAt: date, duration: 24, fileSize: 3,
            resolution: "640x360", fps: 24, preRecordDuration: 0, cameraPosition: "back",
            exportedToPhotoLibrary: false
        )
    }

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
            markers: [],
            etag: "\"test\""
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

    /// 电脑端二维码载荷解析必须校验协议版本、路径与有效期。
    func testDesktopPairingQRPayloadValidationAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let validJSON = #"{"schema":"leapcam-pair-v2","endpoint":"http://192.168.31.102:53210/api/v2/desktop/handshake","code":"849201","receiverId":"mac-1","receiverName":"Studio-MacBook","platform":"macos","expiresAtMs":1700000300000}"#
        let parsed = try DesktopPairingQRPayload.parse(validJSON, now: now)
        XCTAssertEqual(parsed.receiverId, "mac-1")
        XCTAssertEqual(parsed.code, "849201")

        let expiredJSON = #"{"schema":"leapcam-pair-v2","endpoint":"http://192.168.31.102:53210/api/v2/desktop/handshake","code":"849201","receiverId":"mac-1","receiverName":"Studio-MacBook","platform":"macos","expiresAtMs":1699999999000}"#
        XCTAssertThrowsError(try DesktopPairingQRPayload.parse(expiredJSON, now: now))

        let badPathJSON = #"{"schema":"leapcam-pair-v2","endpoint":"https://evil.example/other","code":"849201","receiverId":"mac-1","receiverName":"Studio-MacBook","platform":"macos","expiresAtMs":1700000300000}"#
        XCTAssertThrowsError(try DesktopPairingQRPayload.parse(badPathJSON, now: now))
    }

    /// 已传历史按电脑与视频维度独立持久化，互不串扰。
    func testTransferHistoryTracksPerComputerAndPersists() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("history.json")
        let store = try WirelessTransferHistoryStore(url: url)
        let vidA = UUID()
        let vidB = UUID()

        _ = try await store.recordCompleted(receiverId: "mac-a", videoId: vidA, etag: "\"e1\"", reused: false)
        _ = try await store.recordCompleted(receiverId: "mac-b", videoId: vidB, etag: "\"e2\"", reused: true)

        let reloaded = try WirelessTransferHistoryStore(url: url)
        let snap = await reloaded.snapshot()
        XCTAssertEqual(snap["mac-a"]?[vidA.uuidString.lowercased()]?.etag, "\"e1\"")
        XCTAssertNil(snap["mac-a"]?[vidB.uuidString.lowercased()])
        XCTAssertEqual(snap["mac-b"]?[vidB.uuidString.lowercased()]?.reused, true)
    }

    /// 端到端测试：电脑浏览器直接下载模式（网页、所选清单隔离、完整下载、Range 206 断点切片、拒绝未选视频与桌面全库接口）。
    func testBrowserDownloadModeServesSelectedVideosWithRangeAndIsolation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let selectedURL = dir.appendingPathComponent("selected.mov")
        let unselectedURL = dir.appendingPathComponent("unselected.mov")
        let selectedBytes = Data("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        let unselectedBytes = Data("PRIVATE-UNSELECTED-DATA".utf8)
        try selectedBytes.write(to: selectedURL)
        try unselectedBytes.write(to: unselectedURL)

        let selectedID = UUID()
        let unselectedID = UUID()
        let makeItem = { (id: UUID, url: URL, bytes: Data) -> WirelessTransferVideo in
            let etag = WirelessTransferFileMetadata.entityTag(for: url) ?? "\"fallback\""
            return WirelessTransferVideo(
                id: id,
                fileURL: url,
                thumbnailURL: nil,
                createdAt: Date(),
                duration: 15,
                fileSize: Int64(bytes.count),
                resolution: "1080p",
                fps: 60,
                preRecordDuration: 10,
                markers: [],
                etag: etag
            )
        }

        let itemA = makeItem(selectedID, selectedURL, selectedBytes)
        let itemB = makeItem(unselectedID, unselectedURL, unselectedBytes)
        let queueStore = try WirelessTransferQueueStore(url: dir.appendingPathComponent("queue.json"))
        let historyStore = try WirelessTransferHistoryStore(url: dir.appendingPathComponent("history.json"))
        let access = try WirelessTransferAccessController(
            mode: .browser,
            browserVideos: [itemA],
            allVideos: [itemA, itemB],
            queueStore: queueStore,
            historyStore: historyStore
        )

        let port = UInt16.random(in: 54000...61000)
        let server = HTTPServer(port: port, timeout: 15, logger: .disabled)
        await WirelessTransferCoordinator.configureRoutes(
            on: server,
            access: access,
            deviceID: "iphone-e2e-browser",
            deviceName: "Crimey"
        )
        let serverTask = Task { try? await server.run() }
        defer {
            serverTask.cancel()
            Task { await server.stop() }
        }
        try await server.waitUntilListening(timeout: 3)

        let base = URL(string: "http://127.0.0.1:\(port)")!
        // 1. 网页首页返回静速 HTML
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: base)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: htmlData, as: UTF8.self).contains("LEAPCAM"))

        // 2. /api/v2/session 只包含已选视频
        let (sessionData, sessionResp) = try await URLSession.shared.data(from: base.appendingPathComponent("api/v2/session"))
        XCTAssertEqual((sessionResp as? HTTPURLResponse)?.statusCode, 200)
        let sessionJSON = String(decoding: sessionData, as: UTF8.self)
        XCTAssertTrue(sessionJSON.contains(selectedID.uuidString))
        XCTAssertFalse(sessionJSON.contains(unselectedID.uuidString))

        // 3. 下载已选视频（完整 + Range 206）
        let fileURL = base.appendingPathComponent("api/v2/videos/\(selectedID.uuidString)/file")
        let (fullData, fullResp) = try await URLSession.shared.data(from: fileURL)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, selectedBytes)

        var rangeReq = URLRequest(url: fileURL)
        rangeReq.setValue("bytes=4-11", forHTTPHeaderField: "Range")
        let (partData, partResp) = try await URLSession.shared.data(for: rangeReq)
        XCTAssertEqual((partResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(partData, selectedBytes.subdata(in: 4..<12))

        // 4. 拒绝下载未选视频，拒绝桌面全库接口
        let (_, unselectedResp) = try await URLSession.shared.data(from: base.appendingPathComponent("api/v2/videos/\(unselectedID.uuidString)/file"))
        XCTAssertEqual((unselectedResp as? HTTPURLResponse)?.statusCode, 404)

        let (_, libResp) = try await URLSession.shared.data(from: base.appendingPathComponent("api/v2/library"))
        XCTAssertEqual((libResp as? HTTPURLResponse)?.statusCode, 401)
    }

    /// 端到端测试：桌面模式全周期（扫码直信 -> 电脑直拉回执 /received -> 手机建单上传 -> 电脑认领与完成 -> 取消与再建单不卡死）。
    func testDesktopModeFullTransferPullReceiptCancelAndRequeue() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url1 = dir.appendingPathComponent("clip1.mov")
        let url2 = dir.appendingPathComponent("clip2.mov")
        let data1 = Data(repeating: 0x41, count: 4096)
        let data2 = Data(repeating: 0x42, count: 8192)
        try data1.write(to: url1)
        try data2.write(to: url2)

        let id1 = UUID()
        let id2 = UUID()
        let makeItem = { (id: UUID, url: URL, bytes: Data) -> WirelessTransferVideo in
            let etag = WirelessTransferFileMetadata.entityTag(for: url) ?? "\"fallback\""
            return WirelessTransferVideo(
                id: id,
                fileURL: url,
                thumbnailURL: nil,
                createdAt: Date(),
                duration: 20,
                fileSize: Int64(bytes.count),
                resolution: "1080p",
                fps: 60,
                preRecordDuration: 15,
                markers: [],
                etag: etag
            )
        }
        let item1 = makeItem(id1, url1, data1)
        let item2 = makeItem(id2, url2, data2)

        let queueStore = try WirelessTransferQueueStore(url: dir.appendingPathComponent("queue.json"))
        let historyStore = try WirelessTransferHistoryStore(url: dir.appendingPathComponent("history.json"))
        let access = try WirelessTransferAccessController(
            mode: .desktop,
            browserVideos: [],
            allVideos: [item1, item2],
            queueStore: queueStore,
            historyStore: historyStore
        )

        let receiverID = "mac-e2e-\(UUID().uuidString.prefix(8))"
        let token = try await access.approveScannedComputer(
            deviceID: receiverID,
            name: "Studio-MacBook",
            platform: "macos"
        )
        defer { try? WirelessTransferAccessController.revokeSavedComputer(deviceID: receiverID) }

        let port = UInt16.random(in: 54000...61000)
        let server = HTTPServer(port: port, timeout: 15, logger: .disabled)
        await WirelessTransferCoordinator.configureRoutes(
            on: server,
            access: access,
            deviceID: "iphone-e2e-desktop",
            deviceName: "Crimey"
        )
        let serverTask = Task { try? await server.run() }
        defer {
            serverTask.cancel()
            Task { await server.stop() }
        }
        try await server.waitUntilListening(timeout: 3)

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let authReq = { (path: String, method: String, body: Data?) -> URLRequest in
            var req = URLRequest(url: base.appendingPathComponent(path))
            req.httpMethod = method
            req.setValue(receiverID, forHTTPHeaderField: "X-SportCamera-Device-ID")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }
            return req
        }

        // 1. 未鉴权访问桌面全库返回 401；鉴权后返回完整媒体库
        let (_, unauthResp) = try await URLSession.shared.data(from: base.appendingPathComponent("api/v2/library"))
        XCTAssertEqual((unauthResp as? HTTPURLResponse)?.statusCode, 401)
        let (libData, libResp) = try await URLSession.shared.data(for: authReq("api/v2/library", "GET", nil))
        XCTAssertEqual((libResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: libData, as: UTF8.self).contains(id1.uuidString))
        XCTAssertTrue(String(decoding: libData, as: UTF8.self).contains(id2.uuidString))

        // 2. 模拟电脑主动拉取 clip1 并调用 /api/v2/videos/{id}/received 回执 -> 手机历史立刻记录已传
        let receiptBody = try JSONSerialization.data(withJSONObject: ["etag": item1.etag, "reused": false])
        let (_, receiptResp) = try await URLSession.shared.data(for: authReq("api/v2/videos/\(id1.uuidString)/received", "POST", receiptBody))
        XCTAssertEqual((receiptResp as? HTTPURLResponse)?.statusCode, 200)
        let snapAfterPull = await historyStore.snapshot()
        XCTAssertEqual(snapAfterPull[receiverID]?[id1.uuidString.lowercased()]?.etag, item1.etag)

        // 3. 模拟手机端主动建单上传 clip2 -> 电脑认领 -> 汇报 downloading & completed -> 清单完成
        let q1 = try await access.createQueue(receiverID: receiverID, selectedIDs: [id2], deviceID: "iphone-e2e-desktop")
        let claimBody = try JSONSerialization.data(withJSONObject: ["requestId": UUID().uuidString])
        let (claimData, claimResp) = try await URLSession.shared.data(for: authReq("api/v2/queue/\(q1.queueId.uuidString)/claim", "POST", claimBody))
        XCTAssertEqual((claimResp as? HTTPURLResponse)?.statusCode, 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let claimed = try decoder.decode(WirelessTransferQueue.self, from: claimData)
        let attemptID = try XCTUnwrap(claimed.attemptId)

        let progBody = try JSONSerialization.data(withJSONObject: [
            "attemptId": attemptID.uuidString,
            "sequence": 1,
            "state": "completed",
            "transferred": data2.count,
            "message": "已完成"
        ])
        let (doneData, doneResp) = try await URLSession.shared.data(for: authReq("api/v2/queue/\(q1.queueId.uuidString)/items/\(id2.uuidString)/progress", "POST", progBody))
        XCTAssertEqual((doneResp as? HTTPURLResponse)?.statusCode, 200)
        let doneQueue = try decoder.decode(WirelessTransferQueue.self, from: doneData)
        XCTAssertEqual(doneQueue.state, .completed)

        // 4. 手机再发起新一批发送 -> 中途手机取消 -> 电脑再上报进度收到 409 -> 手机随后可顺利再次建单不卡死
        let q2 = try await access.createQueue(receiverID: receiverID, selectedIDs: [id1, id2], deviceID: "iphone-e2e-desktop")
        let claimBody2 = try JSONSerialization.data(withJSONObject: ["requestId": UUID().uuidString])
        let (claimData2, _) = try await URLSession.shared.data(for: authReq("api/v2/queue/\(q2.queueId.uuidString)/claim", "POST", claimBody2))
        let claimed2 = try decoder.decode(WirelessTransferQueue.self, from: claimData2)
        let attempt2 = try XCTUnwrap(claimed2.attemptId)

        try await queueStore.cancel()
        let lateProg = try JSONSerialization.data(withJSONObject: [
            "attemptId": attempt2.uuidString,
            "sequence": 1,
            "state": "downloading",
            "transferred": 1024
        ])
        let (_, cancelResp) = try await URLSession.shared.data(for: authReq("api/v2/queue/\(q2.queueId.uuidString)/items/\(id1.uuidString)/progress", "POST", lateProg))
        XCTAssertEqual((cancelResp as? HTTPURLResponse)?.statusCode, 409)

        // 取消后可立刻发起新一轮发送不卡死
        let q3 = try await access.createQueue(receiverID: receiverID, selectedIDs: [id1], deviceID: "iphone-e2e-desktop")
        XCTAssertEqual(q3.state, .ready)
    }
}
