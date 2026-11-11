import Combine
import Darwin
import FlyingFox
import Foundation
import Network
import UIKit

enum WirelessTransferError: LocalizedError {
    case wifiUnavailable
    case noSelectedVideos
    case noTransferableVideos
    case cannotStartServer

    var errorDescription: String? {
        switch self {
        case .wifiUnavailable:
            return "请先让手机和电脑连接到同一个 Wi-Fi。"
        case .noSelectedVideos:
            return "请先在资源库选择需要传输的视频。"
        case .noTransferableVideos:
            return "没有可传输的完整视频文件。"
        case .cannotStartServer:
            return "无线传输服务启动失败，请稍后重试。"
        }
    }
}

@MainActor
final class LocalNetworkMonitor: ObservableObject {
    @Published private(set) var isWiFiAvailable = false
    @Published private(set) var addresses: [String] = []

    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let queue = DispatchQueue(label: "com.sportcamera.wireless-transfer.network")

    /// 启动 Wi-Fi 路径监听并持续刷新当前可访问地址。
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let interfaceNames = Set(
                path.availableInterfaces
                    .filter { $0.type == .wifi }
                    .map(\.name)
            )
            let addresses = LocalNetworkAddressResolver.ipv4Addresses(
                interfaceNames: interfaceNames
            )
            Task { @MainActor [weak self] in
                self?.isWiFiAvailable = path.status == .satisfied
                    && path.usesInterfaceType(.wifi)
                    && !addresses.isEmpty
                self?.addresses = addresses
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

private enum LocalNetworkAddressResolver {
    /// 枚举系统报告的 Wi-Fi 接口地址，不依赖固定的 `en0` 名称。
    static func ipv4Addresses(interfaceNames: Set<String>) -> [String] {
        guard !interfaceNames.isEmpty else { return [] }
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }

        var result: [String] = []
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addressPointer = interface.pointee.ifa_addr,
                  addressPointer.pointee.sa_family == UInt8(AF_INET),
                  let namePointer = interface.pointee.ifa_name else { continue }

            let name = String(cString: namePointer)
            guard interfaceNames.contains(name) else { continue }
            let flags = interface.pointee.ifa_flags
            guard flags & UInt32(IFF_UP) != 0,
                  flags & UInt32(IFF_RUNNING) != 0,
                  flags & UInt32(IFF_LOOPBACK) == 0 else { continue }

            var address = UnsafeRawPointer(addressPointer)
                .assumingMemoryBound(to: sockaddr_in.self)
                .pointee
                .sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            result.append(String(cString: buffer))
        }
        return Array(Set(result)).sorted()
    }
}

private enum WirelessTransferDeviceIdentity {
    private static let defaultsKey = "wirelessTransferDeviceID"

    /// 返回安装内稳定的服务标识，用于 Bonjour 去重。
    static var identifier: String {
        if let saved = UserDefaults.standard.string(forKey: defaultsKey), !saved.isEmpty {
            return saved
        }
        let value = UUID().uuidString.lowercased()
        UserDefaults.standard.set(value, forKey: defaultsKey)
        return value
    }
}

@MainActor
final class WirelessTransferCoordinator: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var mode: WirelessTransferMode = .browser
    @Published private(set) var browserURLs: [URL] = []
    @Published private(set) var selectedVideos: [WirelessTransferVideoPayload] = []
    @Published private(set) var pendingPairings: [WirelessTransferPairingDisplay] = []
    @Published private(set) var trustedComputers: [WirelessTransferTrustedComputerDisplay] = []
    @Published private(set) var lastActivityAt: Date?
    @Published var errorMessage: String?

    let networkMonitor = LocalNetworkMonitor()

    private var server: HTTPServer?
    private var serverTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var accessController: WirelessTransferAccessController?
    private var bonjourService: NetService?
    private var previousIdleTimerDisabled = false
    private let idleTimeout: TimeInterval = 60 * 60
    private let diagnosticLogger = DiagnosticLogger.shared

    /// 使用当前媒体快照启动浏览器或桌面传输服务。
    func start(
        mode: WirelessTransferMode,
        selectedIDs: Set<UUID>,
        repository: RecordingRepository
    ) async {
        await stop()
        errorMessage = nil

        var operation = "waitForWiFi"
        var underlyingStartError: Error?
        do {
            try await waitForWiFi()
            operation = "prepareTransferCatalog"
            let allVideos = WirelessTransferCatalog.make(
                recordings: repository.recordings,
                repository: repository
            )
            guard !allVideos.isEmpty else { throw WirelessTransferError.noTransferableVideos }
            let browserVideos = allVideos.filter { selectedIDs.contains($0.id) }
            if mode == .browser, browserVideos.isEmpty {
                throw WirelessTransferError.noSelectedVideos
            }

            let access = WirelessTransferAccessController(
                mode: mode,
                browserVideos: browserVideos,
                allVideos: allVideos
            )
            let port = UInt16.random(in: 49152...62000)
            let server = HTTPServer(port: port, timeout: 120, logger: .disabled)
            await Self.configureRoutes(
                on: server,
                access: access,
                deviceID: WirelessTransferDeviceIdentity.identifier,
                deviceName: UIDevice.current.name
            )

            let task = Task { [weak self] in
                do {
                    try await server.run()
                } catch {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self, self.isRunning else { return }
                        self.diagnosticLogger.record(
                            .wirelessOperationFailed,
                            error: error,
                            context: [
                                "operation": "runTransferServer",
                                "mode": self.mode.rawValue
                            ],
                            throttleInterval: 30
                        )
                        self.errorMessage = "无线传输连接已中断：\(error.localizedDescription)"
                    }
                }
            }
            operation = "startTransferServer"
            do {
                try await server.waitUntilListening(timeout: 3)
            } catch {
                underlyingStartError = error
                task.cancel()
                await server.stop()
                throw WirelessTransferError.cannotStartServer
            }

            self.mode = mode
            self.server = server
            serverTask = task
            accessController = access
            browserURLs = networkMonitor.addresses.compactMap {
                URL(string: "http://\($0):\(port)")
            }
            selectedVideos = browserVideos.map(\.payload)
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            isRunning = true

            if mode == .desktop {
                publishBonjour(port: port)
            }
            startStatusUpdates(access: access)
            diagnosticLogger.record(
                .wirelessServiceStarted,
                context: ["mode": mode.rawValue]
            )
        } catch {
            let reasonCode: String
            switch error as? WirelessTransferError {
            case .wifiUnavailable: reasonCode = "wifiUnavailable"
            case .noSelectedVideos: reasonCode = "noSelectedVideos"
            case .noTransferableVideos: reasonCode = "noTransferableVideos"
            case .cannotStartServer: reasonCode = "cannotStartServer"
            case nil: reasonCode = "unknown"
            }
            diagnosticLogger.record(
                .wirelessOperationFailed,
                error: underlyingStartError ?? error,
                context: [
                    "operation": operation,
                    "mode": mode.rawValue,
                    "reasonCode": reasonCode
                ]
            )
            errorMessage = error.localizedDescription
        }
    }

    /// 停止监听并撤销本次临时媒体访问范围。
    func stop() async {
        let wasRunning = isRunning
        let stoppedMode = mode
        statusTask?.cancel()
        statusTask = nil
        bonjourService?.stop()
        bonjourService = nil

        if let server {
            await server.stop(timeout: 1)
        }
        serverTask?.cancel()
        serverTask = nil
        self.server = nil
        accessController = nil

        if isRunning {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        }
        isRunning = false
        browserURLs = []
        selectedVideos = []
        pendingPairings = []
        lastActivityAt = nil
        if wasRunning {
            diagnosticLogger.record(
                .wirelessServiceStopped,
                context: ["mode": stoppedMode.rawValue]
            )
        }
    }

    /// 同意电脑配对并立即刷新可信设备列表。
    func approvePairing(_ pairing: WirelessTransferPairingDisplay) async {
        guard let accessController else { return }
        await accessController.approvePairing(requestID: pairing.id)
        await refreshStatus(from: accessController)
    }

    /// 拒绝当前电脑配对请求。
    func denyPairing(_ pairing: WirelessTransferPairingDisplay) async {
        guard let accessController else { return }
        await accessController.denyPairing(requestID: pairing.id)
        await refreshStatus(from: accessController)
    }

    /// 撤销电脑的持久访问权限。
    func revokeComputer(_ computer: WirelessTransferTrustedComputerDisplay) async {
        guard let accessController else { return }
        await accessController.revokeComputer(deviceID: computer.id)
        await refreshStatus(from: accessController)
    }

    /// 等待系统路径监听提供稳定的 Wi-Fi 地址。
    private func waitForWiFi() async throws {
        for _ in 0..<15 {
            if networkMonitor.isWiFiAvailable, !networkMonitor.addresses.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        throw WirelessTransferError.wifiUnavailable
    }

    /// 轮询轻量状态，并在长时间无有效请求时自动关闭服务。
    private func startStatusUpdates(access: WirelessTransferAccessController) {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshStatus(from: access)
                if let lastActivityAt = self.lastActivityAt,
                   Date().timeIntervalSince(lastActivityAt) > self.idleTimeout {
                    self.errorMessage = "无线传输长时间无活动，已自动关闭。"
                    await self.stop()
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// 将传输 actor 的状态同步到手机界面。
    private func refreshStatus(from access: WirelessTransferAccessController) async {
        let snapshot = await access.snapshot()
        pendingPairings = snapshot.pendingPairings
        trustedComputers = snapshot.trustedComputers
        lastActivityAt = snapshot.lastActivityAt
    }

    /// 发布固定类型的 Bonjour 服务供电脑接收端自动发现。
    private func publishBonjour(port: UInt16) {
        let service = NetService(
            domain: "local.",
            type: "_sportcamera._tcp.",
            name: "SportCamera",
            port: Int32(port)
        )
        let txt: [String: Data] = [
            "api": Data("1".utf8),
            "platform": Data("ios".utf8),
            "deviceID": Data(WirelessTransferDeviceIdentity.identifier.utf8),
            "auth": Data("pairing".utf8)
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: txt))
        service.publish()
        bonjourService = service
    }

    /// 注册只读 API、配对 API 和大文件流式下载路由。
    nonisolated private static func configureRoutes(
        on server: HTTPServer,
        access: WirelessTransferAccessController,
        deviceID: String,
        deviceName: String
    ) async {
        await server.appendRoute("GET /") { _ in
            HTTPResponse(
                statusCode: .ok,
                headers: [
                    .contentType: "text/html; charset=utf-8",
                    .cacheControl: "no-store"
                ],
                body: Data(WirelessTransferWebPage.html.utf8)
            )
        }

        await server.appendRoute("GET /api/v1/health") { _ in
            Self.jsonResponse(
                WirelessTransferHealthPayload(
                    status: "ok",
                    apiVersion: 1,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: "ios"
                )
            )
        }

        await server.appendRoute("GET /api/v1/session") { _ in
            guard let payload = await access.browserSession(deviceName: deviceName) else {
                return HTTPResponse(statusCode: .forbidden)
            }
            return Self.jsonResponse(payload)
        }

        await server.appendRoute("GET /api/v1/library") { request in
            let credentials = Self.desktopCredentials(from: request)
            guard let payload = await access.desktopLibrary(
                deviceID: credentials.deviceID,
                token: credentials.token,
                deviceName: deviceName
            ) else {
                return HTTPResponse(statusCode: .unauthorized)
            }
            return Self.jsonResponse(payload)
        }

        await server.appendRoute("POST /api/v1/pairing/request") { (request: HTTPRequest) in
            do {
                let data = try await request.bodyData
                guard data.count <= 16 * 1024 else {
                    return HTTPResponse(statusCode: .payloadTooLarge)
                }
                let pairing = try JSONDecoder().decode(WirelessTransferPairingRequest.self, from: data)
                return Self.jsonResponse(await access.requestPairing(pairing))
            } catch {
                return HTTPResponse(statusCode: .badRequest)
            }
        }

        await server.appendRoute("GET /api/v1/pairing/status/:requestID") { request in
            guard let requestID = request.routeParameters["requestID"] else {
                return HTTPResponse(statusCode: .badRequest)
            }
            return Self.jsonResponse(await access.pairingStatus(requestID: requestID))
        }

        await server.appendRoute("GET,HEAD /api/v1/videos/:id/thumbnail") { request in
            guard let idString = request.routeParameters["id"],
                  let id = UUID(uuidString: idString) else {
                return HTTPResponse(statusCode: .badRequest)
            }
            let credentials = Self.desktopCredentials(from: request)
            guard let video = await access.video(
                id: id,
                deviceID: credentials.deviceID,
                token: credentials.token
            ), let thumbnailURL = video.thumbnailURL else {
                return HTTPResponse(statusCode: .notFound)
            }
            var response = try await FileHTTPHandler(
                path: thumbnailURL,
                contentType: "image/jpeg",
                cacheControl: [.private, .maxAge(300)]
            ).handleRequest(request)
            response.headers[.eTag] = WirelessTransferFileMetadata.entityTag(for: thumbnailURL)
            return response
        }

        await server.appendRoute("GET,HEAD /api/v1/videos/:id/file") { request in
            guard let idString = request.routeParameters["id"],
                  let id = UUID(uuidString: idString) else {
                return HTTPResponse(statusCode: .badRequest)
            }
            let credentials = Self.desktopCredentials(from: request)
            guard let video = await access.video(
                id: id,
                deviceID: credentials.deviceID,
                token: credentials.token
            ) else {
                return HTTPResponse(statusCode: .notFound)
            }

            var response = try await FileHTTPHandler(
                path: video.fileURL,
                contentType: video.fileURL.pathExtension.lowercased() == "mp4"
                    ? "video/mp4"
                    : "video/quicktime",
                cacheControl: [.private]
            ).handleRequest(request)
            response.headers[.contentDisposition] = "attachment; filename=\"\(video.downloadFileName)\""
            response.headers[.eTag] = WirelessTransferFileMetadata.entityTag(for: video.fileURL)
            return response
        }
    }

    /// 从标准头部提取已配对电脑身份。
    nonisolated private static func desktopCredentials(
        from request: HTTPRequest
    ) -> (deviceID: String?, token: String?) {
        let deviceID = request.headers[HTTPHeader("X-SportCamera-Device-ID")]
        let authorization = request.headers[.authorization]
        let token: String?
        if let authorization, authorization.lowercased().hasPrefix("bearer ") {
            token = String(authorization.dropFirst(7))
        } else {
            token = nil
        }
        return (deviceID, token)
    }

    /// 编码 JSON 并禁止浏览器缓存传输清单和配对状态。
    nonisolated private static func jsonResponse<T: Encodable & Sendable>(_ value: T) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else {
            return HTTPResponse(statusCode: .internalServerError)
        }
        return HTTPResponse(
            statusCode: .ok,
            headers: [
                .contentType: "application/json; charset=utf-8",
                .cacheControl: "no-store"
            ],
            body: data
        )
    }
}
