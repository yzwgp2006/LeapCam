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
    case selectionChanged
    case cannotStartServer

    var errorDescription: String? {
        switch self {
        case .wifiUnavailable:
            return "请先让手机和电脑连接到同一个 Wi-Fi。"
        case .noSelectedVideos:
            return "请先在资源库选择需要传输的视频。"
        case .noTransferableVideos:
            return "没有可传输的完整视频文件。"
        case .selectionChanged:
            return "已选视频包含不可读取或恢复中的文件，请回到媒体库重新选择。"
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
    @Published private(set) var isStarting = false
    @Published private(set) var isStopping = false
    @Published private(set) var mode: WirelessTransferMode = .browser
    @Published private(set) var browserURLs: [URL] = []
    @Published private(set) var selectedVideos: [WirelessTransferVideoPayload] = []
    @Published private(set) var pendingPairings: [WirelessTransferPairingDisplay] = []
    @Published private(set) var trustedComputers: [WirelessTransferTrustedComputerDisplay] = []
    @Published private(set) var lastActivityAt: Date?
    @Published private(set) var isComputerConnected = false
    @Published var errorMessage: String?
    @Published private(set) var transferQueue: WirelessTransferQueue?
    @Published var activeComputerID: String? {
        didSet {
            if let activeComputerID, !activeComputerID.isEmpty {
                UserDefaults.standard.set(activeComputerID, forKey: Self.activeComputerKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.activeComputerKey)
            }
        }
    }
    @Published private(set) var transferredHistory: [String: [String: WirelessTransferHistoryEntry]] = [:]
    @Published private(set) var lastHandshakeSummary: String?
    private var queueStore: WirelessTransferQueueStore?
    private var historyStore: WirelessTransferHistoryStore?
    private var etagCache: [UUID: (fileSize: Int64, etag: String)] = [:]
    private static let activeComputerKey = "wirelessTransferActiveComputerID"
    private static let preferredPortKey = "wirelessTransferPreferredPort"

    let networkMonitor = LocalNetworkMonitor()

    private var server: HTTPServer?
    private var serverTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var accessController: WirelessTransferAccessController?
    private var bonjourService: NetService?
    private var previousIdleTimerDisabled = false
    private var sessionID: UUID?
    private var publishedAddresses: [String] = []
    private let idleTimeout: TimeInterval = 60 * 60
    private let diagnosticLogger = DiagnosticLogger.shared

    init() {
        activeComputerID = UserDefaults.standard.string(forKey: Self.activeComputerKey)
        do {
            let store = try WirelessTransferQueueStore(url: URL.applicationSupportDirectory.appendingPathComponent("wireless-send-queue.json"))
            queueStore = store
            Task { transferQueue = await store.snapshot() }
        } catch { errorMessage = "发送清单无法读取，请保留原文件并检查：\(error.localizedDescription)" }
        do {
            let history = try WirelessTransferHistoryStore(url: URL.applicationSupportDirectory.appendingPathComponent("wireless-transfer-history.json"))
            historyStore = history
            Task { transferredHistory = await history.snapshot() }
        } catch {
            // 历史读取失败不阻断核心传输。
        }
        refreshTrustedComputers()
    }

    var activeComputer: WirelessTransferTrustedComputerDisplay? {
        if let activeComputerID,
           let matched = trustedComputers.first(where: { $0.id == activeComputerID }) {
            return matched
        }
        return trustedComputers.first
    }

    func selectActiveComputer(_ computerID: String?) {
        activeComputerID = computerID
    }

    /// 媒体库删除视频后，同步从运行中的传输快照移除，避免电脑端看到已删视频。
    func notifyVideoDeleted(id: UUID) async {
        selectedVideos.removeAll { $0.id == id }
        etagCache.removeValue(forKey: id)
        if let accessController {
            await accessController.removeVideo(id: id)
        }
    }

    /// 检查某段录像是否已向指定电脑成功传输过（带内存 ETag 缓存，避免列表重绘反复读盘卡顿）。
    func isTransferred(_ recording: RecordingMetadata, to computerID: String?) -> Bool {
        guard let computerID,
              let perComputer = transferredHistory[computerID],
              let entry = perComputer[recording.id.uuidString.lowercased()] else {
            return false
        }
        let currentETag: String
        if let cached = etagCache[recording.id], cached.fileSize == recording.fileSize {
            currentETag = cached.etag
        } else if let computed = WirelessTransferFileMetadata.entityTag(for: recording.fileURL) {
            etagCache[recording.id] = (recording.fileSize, computed)
            currentETag = computed
        } else {
            return false
        }
        return entry.etag == currentETag
    }

    /// 供媒体库主界面一键直传：若桌面服务未启动则启动，若已启动直接建单（新拍视频未在旧快照中时自动重启刷新一次）。
    func sendDirectly(
        selectedIDs: Set<UUID>,
        to receiverID: String,
        repository: RecordingRepository
    ) async -> Bool {
        guard !selectedIDs.isEmpty else {
            errorMessage = "请先选择要传输的视频。"
            return false
        }
        errorMessage = nil
        activeComputerID = receiverID
        if isRunning && mode != .desktop {
            await stop()
        }
        if !isRunning {
            await start(mode: .desktop, selectedIDs: selectedIDs, repository: repository)
        }
        guard isRunning else { return false }
        await createQueue(receiverID: receiverID, selectedIDs: selectedIDs)
        if transferQueue?.isActive != true, errorMessage?.contains("重新启动服务") == true {
            await stop()
            await start(mode: .desktop, selectedIDs: selectedIDs, repository: repository)
            if isRunning {
                await createQueue(receiverID: receiverID, selectedIDs: selectedIDs)
            }
        }
        return transferQueue?.isActive == true && errorMessage == nil
    }

    /// 扫描电脑端配对二维码：信任电脑、可选建单，并主动向电脑握手接口提交令牌以立即开始接收。
    func connectByScanningQR(
        rawPayload: String,
        selectedIDs: Set<UUID>,
        repository: RecordingRepository
    ) async -> Bool {
        errorMessage = nil
        lastHandshakeSummary = nil
        do {
            let payload = try DesktopPairingQRPayload.parse(rawPayload)
            if isRunning && mode != .desktop {
                await stop()
            }
            if !isRunning {
                await start(mode: .desktop, selectedIDs: selectedIDs, repository: repository)
            }
            guard isRunning, let accessController, let phoneBaseURL = browserURLs.first?.absoluteString else {
                throw WirelessTransferError.cannotStartServer
            }
            let token = try await accessController.approveScannedComputer(
                deviceID: payload.receiverId,
                name: payload.receiverName,
                platform: payload.platform
            )
            activeComputerID = payload.receiverId
            await refreshStatus(from: accessController)

            var queueIdString: String?
            if !selectedIDs.isEmpty, transferQueue?.isActive != true {
                await createQueue(receiverID: payload.receiverId, selectedIDs: selectedIDs)
                if let created = transferQueue, created.isActive {
                    queueIdString = created.queueId.uuidString
                }
            } else if let existing = transferQueue, existing.isActive, existing.receiverId == payload.receiverId {
                queueIdString = existing.queueId.uuidString
            }

            struct HandshakeBody: Encodable {
                let code: String
                let phoneDeviceId: String
                let phoneName: String
                let phonePlatform: String
                let phoneBaseUrl: String
                let token: String
                let queueId: String?
            }
            struct HandshakeReply: Decodable {
                let accepted: Bool
                let receiverName: String
                let collectionName: String?
                let folderRelPath: String?
                let autoStarted: Bool
                let message: String
            }

            guard let endpointURL = URL(string: payload.endpoint) else {
                throw WirelessTransferQueueError(status: 400, message: "电脑握手地址无效")
            }
            var request = URLRequest(url: endpointURL)
            request.httpMethod = "POST"
            request.timeoutInterval = 8
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(HandshakeBody(
                code: payload.code,
                phoneDeviceId: WirelessTransferDeviceIdentity.identifier,
                phoneName: UIDevice.current.name,
                phonePlatform: "ios",
                phoneBaseUrl: phoneBaseURL,
                token: token,
                queueId: queueIdString
            ))

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw WirelessTransferQueueError(status: 500, message: "未收到电脑端有效响应")
            }
            let reply = try? JSONDecoder().decode(HandshakeReply.self, from: data)
            guard (200..<300).contains(http.statusCode), reply?.accepted == true else {
                throw WirelessTransferQueueError(
                    status: http.statusCode,
                    message: reply?.message ?? "电脑端拒绝握手（\(http.statusCode)），请刷新电脑二维码重试"
                )
            }
            if let col = reply?.collectionName, !col.isEmpty {
                let folder = (reply?.folderRelPath?.isEmpty == false) ? " / \(reply!.folderRelPath!)" : ""
                lastHandshakeSummary = reply?.autoStarted == true
                    ? "已连接 \(payload.receiverName)，正在自动存入「\(col)\(folder)」"
                    : "已连接 \(payload.receiverName)（目标：\(col)\(folder)）"
            } else {
                lastHandshakeSummary = reply?.message ?? "已连接 \(payload.receiverName)"
            }
            await accessController.recordDesktopContact()
            isComputerConnected = true
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    var hasSession: Bool { isRunning || isStarting || isStopping || transferQueue != nil || !selectedVideos.isEmpty || errorMessage != nil }

    var statusText: String {
        if isStarting { return "正在启动传输服务" }
        if isStopping { return "正在停止传输服务" }
        if isRunning, !pendingPairings.isEmpty { return "有电脑等待批准连接" }
        if let transferQueue, mode == .desktop || transferQueue.isActive { return transferQueue.title + (isRunning ? "" : " · 服务已停止") }
        if isRunning { return pendingPairings.isEmpty ? "\(mode.title)服务运行中" : "有电脑等待批准连接" }
        return errorMessage == nil ? "传输服务已停止" : "传输已中断，请查看原因"
    }

    /// 使用当前媒体快照启动浏览器或桌面传输服务。
    func start(
        mode: WirelessTransferMode,
        selectedIDs: Set<UUID>,
        repository: RecordingRepository
    ) async {
        guard !isRunning, !isStarting, !isStopping else { return }
        let currentSession = UUID()
        sessionID = currentSession
        isStarting = true
        self.mode = mode
        defer { if sessionID == currentSession { isStarting = false } }
        errorMessage = nil

        var operation = "waitForWiFi"
        var underlyingStartError: Error?
        do {
            guard let queueStore else { throw WirelessTransferQueueError(status: 500, message: "发送清单存储不可用，请检查原文件") }
            let hasActiveQueue = await queueStore.snapshot()?.isActive == true
            if mode == .browser, hasActiveQueue {
                throw WirelessTransferQueueError(status: 409, message: "请先继续或取消当前电脑发送清单")
            }
            try await waitForWiFi()
            guard sessionID == currentSession else { return }
            operation = "prepareTransferCatalog"
            let allVideos = try WirelessTransferCatalog.make(
                recordings: repository.recordings,
                repository: repository
            )
            guard !allVideos.isEmpty else { throw WirelessTransferError.noTransferableVideos }
            let browserVideos = allVideos.filter { selectedIDs.contains($0.id) }
            if mode == .browser || !hasActiveQueue {
                guard Set(browserVideos.map(\.id)) == selectedIDs else { throw WirelessTransferError.selectionChanged }
            }
            if mode == .browser, browserVideos.isEmpty {
                throw WirelessTransferError.noSelectedVideos
            }

            let access = try WirelessTransferAccessController(
                mode: mode,
                browserVideos: browserVideos,
                allVideos: allVideos,
                queueStore: queueStore,
                historyStore: historyStore
            )
            let preferredPort = UInt16(UserDefaults.standard.integer(forKey: Self.preferredPortKey))
            let candidatePorts: [UInt16] = (preferredPort >= 49152 && preferredPort <= 62000)
                ? [preferredPort, UInt16.random(in: 49152...62000)]
                : [UInt16.random(in: 49152...62000)]

            var startedServer: HTTPServer?
            var startedTask: Task<Void, Never>?
            var activePort: UInt16 = candidatePorts[0]

            operation = "startTransferServer"
            for candidatePort in candidatePorts {
                let candidateServer = HTTPServer(port: candidatePort, timeout: 120, logger: .disabled)
                await Self.configureRoutes(
                    on: candidateServer,
                    access: access,
                    deviceID: WirelessTransferDeviceIdentity.identifier,
                    deviceName: UIDevice.current.name
                )
                guard sessionID == currentSession else { return }

                let candidateTask = Task { [weak self] in
                    do {
                        try await candidateServer.run()
                    } catch {
                        guard !Task.isCancelled else { return }
                        guard let self, self.sessionID == currentSession else { return }
                        self.diagnosticLogger.record(
                            .wirelessOperationFailed,
                            error: error,
                            context: [
                                "operation": "runTransferServer",
                                "mode": self.mode.rawValue
                            ],
                            throttleInterval: 30
                        )
                        await self.interrupt(reason: "无线传输连接已中断：\(error.localizedDescription)")
                    }
                }
                do {
                    try await candidateServer.waitUntilListening(timeout: 3)
                    startedServer = candidateServer
                    startedTask = candidateTask
                    activePort = candidatePort
                    UserDefaults.standard.set(Int(candidatePort), forKey: Self.preferredPortKey)
                    break
                } catch {
                    underlyingStartError = error
                    candidateTask.cancel()
                    await candidateServer.stop()
                }
            }
            guard let server = startedServer, let task = startedTask else {
                throw WirelessTransferError.cannotStartServer
            }
            let port = activePort
            self.server = server
            serverTask = task
            guard sessionID == currentSession else { return }

            accessController = access
            publishedAddresses = networkMonitor.addresses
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
            guard sessionID == currentSession else { return }
            let reasonCode: String
            switch error as? WirelessTransferError {
            case .wifiUnavailable: reasonCode = "wifiUnavailable"
            case .noSelectedVideos: reasonCode = "noSelectedVideos"
            case .noTransferableVideos: reasonCode = "noTransferableVideos"
            case .selectionChanged: reasonCode = "selectionChanged"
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
            await stop()
            errorMessage = error.localizedDescription
        }
    }

    /// 停止监听并撤销本次临时媒体访问范围。
    func stop() async {
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        let wasRunning = isRunning
        let stoppedMode = mode
        sessionID = nil
        isStarting = false
        statusTask?.cancel()
        statusTask = nil
        bonjourService?.stop()
        bonjourService = nil

        let stoppingServer = server
        serverTask?.cancel()
        serverTask = nil
        self.server = nil
        accessController = nil

        if isRunning {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
        }
        isRunning = false
        isComputerConnected = false
        browserURLs = []
        pendingPairings = []
        lastActivityAt = nil
        lastHandshakeSummary = nil
        publishedAddresses = []
        if let stoppingServer { await stoppingServer.stop(timeout: 1) }
        if let queueStore {
            do { try await queueStore.interrupt(message: errorMessage ?? "服务已停止，请恢复服务后继续") }
            catch { errorMessage = "无法保存清单中断状态：\(error.localizedDescription)" }
            transferQueue = await queueStore.snapshot()
        }
        if wasRunning {
            diagnosticLogger.record(
                .wirelessServiceStopped,
                context: ["mode": stoppedMode.rawValue]
            )
        }
    }

    /// 应用后台、网络变化或服务器失败都走同一停止入口，保留选择摘要供手动恢复。
    func interrupt(reason: String) async {
        guard isRunning || isStarting else { return }
        errorMessage = reason
        await stop()
    }

    /// 管理可信电脑不要求先启动服务，也不会开放媒体访问。
    func refreshTrustedComputers() {
        guard !isRunning, !isStarting else { return }
        do {
            trustedComputers = try WirelessTransferAccessController.savedTrustedComputers()
            syncActiveComputerSelection()
        } catch {
            errorMessage = "无法读取可信电脑：\(error.localizedDescription)"
        }
    }

    private func syncActiveComputerSelection() {
        if let activeComputerID,
           trustedComputers.contains(where: { $0.id == activeComputerID }) {
            return
        }
        activeComputerID = trustedComputers.first?.id
    }

    /// 同意电脑配对并立即刷新可信设备列表。
    func approvePairing(_ pairing: WirelessTransferPairingDisplay) async {
        guard let accessController else { return }
        do { try await accessController.approvePairing(requestID: pairing.id) }
        catch { errorMessage = "无法记住此电脑：\(error.localizedDescription)" }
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
        guard !isStarting, !isStopping else { return }
        do {
            if let accessController {
                try await accessController.revokeComputer(deviceID: computer.id)
                await refreshStatus(from: accessController)
            } else {
                try WirelessTransferAccessController.revokeSavedComputer(deviceID: computer.id)
                refreshTrustedComputers()
            }
            if transferQueue?.receiverId == computer.id, let queueStore {
                try await queueStore.interrupt(message: "电脑信任已撤销，重新批准后才能继续")
                transferQueue = await queueStore.snapshot()
            }
        } catch { errorMessage = "撤销电脑失败：\(error.localizedDescription)" }
    }

    func createQueue(receiverID: String, selectedIDs: Set<UUID>) async {
        guard isRunning, let accessController else { return }
        do {
            transferQueue = try await accessController.createQueue(receiverID: receiverID, selectedIDs: selectedIDs,
                deviceID: WirelessTransferDeviceIdentity.identifier)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func cancelQueue() async {
        guard let queueStore else { return }
        do {
            try await queueStore.cancel()
            transferQueue = await queueStore.snapshot()
        } catch { errorMessage = "取消清单失败：\(error.localizedDescription)" }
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
                guard self.isRunning else { return }
                if !self.networkMonitor.isWiFiAvailable || self.networkMonitor.addresses != self.publishedAddresses {
                    await self.interrupt(reason: "Wi-Fi 连接或地址已变化，请确认网络后重新启动传输服务。")
                    return
                }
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
        guard isRunning, accessController === access else { return }
        pendingPairings = snapshot.pendingPairings
        trustedComputers = snapshot.trustedComputers
        lastActivityAt = snapshot.lastActivityAt
        if mode == .desktop, let lastContact = snapshot.lastAuthorizedComputerAt {
            isComputerConnected = Date().timeIntervalSince(lastContact) <= 8.0
        } else {
            isComputerConnected = false
        }
        if let queueStore {
            do { try await queueStore.expireStalledAttempt() }
            catch { errorMessage = "清单保存失败：\(error.localizedDescription)" }
            let latest = await queueStore.snapshot()
            transferQueue = latest
            await syncCompletedHistory(from: latest)
        }
        if let historyStore {
            let latestHistory = await historyStore.snapshot()
            if latestHistory != transferredHistory {
                transferredHistory = latestHistory
            }
        }
        syncActiveComputerSelection()
    }

    private func syncCompletedHistory(from queue: WirelessTransferQueue?) async {
        guard let queue, let historyStore else { return }
        var updated = transferredHistory
        for item in queue.items where item.state == .completed {
            let key = item.video.id.uuidString.lowercased()
            if updated[queue.receiverId]?[key]?.etag == item.video.etag {
                continue
            }
            let isReused = item.message?.contains("复用") == true
            if let next = try? await historyStore.recordCompleted(
                receiverId: queue.receiverId,
                videoId: item.video.id,
                etag: item.video.etag,
                reused: isReused
            ) {
                updated = next
            }
        }
        if updated != transferredHistory {
            transferredHistory = updated
        }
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
            "api": Data("2".utf8),
            "platform": Data("ios".utf8),
            "deviceID": Data(WirelessTransferDeviceIdentity.identifier.utf8),
            "auth": Data("pairing".utf8)
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: txt))
        service.publish()
        bonjourService = service
    }

    /// 注册只读 API、配对 API 和大文件流式下载路由。
    nonisolated static func configureRoutes(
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

        await server.appendRoute("GET /api/v2/health") { _ in
            Self.jsonResponse(
                WirelessTransferHealthPayload(
                    status: "ok",
                    apiVersion: 2,
                    deviceID: deviceID,
                    deviceName: deviceName,
                    platform: "ios"
                )
            )
        }

        await server.appendRoute("GET /api/v2/session") { _ in
            guard let payload = await access.browserSession(deviceName: deviceName) else {
                return HTTPResponse(statusCode: .forbidden)
            }
            return Self.jsonResponse(payload)
        }

        await server.appendRoute("GET /api/v2/library") { request in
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

        await server.appendRoute("POST /api/v2/pairing/request") { (request: HTTPRequest) in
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

        await server.appendRoute("GET /api/v2/pairing/status/:requestID") { request in
            guard let requestID = request.routeParameters["requestID"] else {
                return HTTPResponse(statusCode: .badRequest)
            }
            return Self.jsonResponse(await access.pairingStatus(requestID: requestID))
        }

        await server.appendRoute("GET /api/v2/queue") { request in
            let credentials = Self.desktopCredentials(from: request)
            do { return Self.jsonResponse(try await access.transferQueue(deviceID: credentials.deviceID, token: credentials.token)) }
            catch { return Self.queueErrorResponse(error) }
        }
        await server.appendRoute("POST /api/v2/queue/:queueId/claim") { request in
            struct Claim: Decodable { let requestId: UUID }
            let credentials = Self.desktopCredentials(from: request)
            do {
                guard let id = request.routeParameters["queueId"].flatMap(UUID.init(uuidString:)) else {
                    return HTTPResponse(statusCode: .badRequest)
                }
                let data = try await request.bodyData
                guard data.count <= 16 * 1024 else { return HTTPResponse(statusCode: .payloadTooLarge) }
                let claim = try JSONDecoder().decode(Claim.self, from: data)
                return Self.jsonResponse(try await access.claimQueue(id: id, requestID: claim.requestId,
                    deviceID: credentials.deviceID, token: credentials.token))
            } catch { return Self.queueErrorResponse(error) }
        }
        await server.appendRoute("POST /api/v2/queue/:queueId/items/:videoId/progress") { request in
            let credentials = Self.desktopCredentials(from: request)
            do {
                guard let id = request.routeParameters["queueId"].flatMap(UUID.init(uuidString:)),
                      let videoID = request.routeParameters["videoId"].flatMap(UUID.init(uuidString:)) else {
                    return HTTPResponse(statusCode: .badRequest)
                }
                let data = try await request.bodyData
                guard data.count <= 16 * 1024 else { return HTTPResponse(statusCode: .payloadTooLarge) }
                let update = try JSONDecoder().decode(WirelessTransferProgress.self, from: data)
                return Self.jsonResponse(try await access.updateQueue(id: id, videoID: videoID, update: update,
                    deviceID: credentials.deviceID, token: credentials.token))
            } catch { return Self.queueErrorResponse(error) }
        }

        await server.appendRoute("POST /api/v2/videos/:id/received") { request in
            struct ReceivedReceipt: Decodable {
                let etag: String
                let reused: Bool
            }
            struct Ack: Encodable, Sendable {
                let ok: Bool
            }
            let credentials = Self.desktopCredentials(from: request)
            do {
                guard let id = request.routeParameters["id"].flatMap(UUID.init(uuidString:)) else {
                    return HTTPResponse(statusCode: .badRequest)
                }
                let data = try await request.bodyData
                guard data.count <= 8 * 1024 else { return HTTPResponse(statusCode: .payloadTooLarge) }
                let receipt = try JSONDecoder().decode(ReceivedReceipt.self, from: data)
                try await access.recordVideoReceived(
                    videoID: id,
                    etag: receipt.etag,
                    reused: receipt.reused,
                    deviceID: credentials.deviceID,
                    token: credentials.token
                )
                return Self.jsonResponse(Ack(ok: true))
            } catch {
                return Self.queueErrorResponse(error)
            }
        }

        await server.appendRoute("GET,HEAD /api/v2/videos/:id/thumbnail") { request in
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

        await server.appendRoute("GET,HEAD /api/v2/videos/:id/file") { request in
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

            guard WirelessTransferFileMetadata.entityTag(for: video.fileURL) == video.etag else {
                return Self.queueErrorResponse(WirelessTransferQueueError(status: 409, message: "原片已变化，请重新选择"))
            }
            if let match = request.headers[HTTPHeader("If-Match")], match != video.etag {
                return Self.queueErrorResponse(WirelessTransferQueueError(status: 409, message: "原片版本不一致"))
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

    nonisolated private static func queueErrorResponse(_ error: Error) -> HTTPResponse {
        let status: HTTPStatusCode
        switch (error as? WirelessTransferQueueError)?.status {
        case 401: status = .unauthorized
        case 403: status = .forbidden
        case 404: status = .notFound
        case 409: status = .conflict
        default: status = .internalServerError
        }
        return HTTPResponse(statusCode: status, headers: [.contentType: "text/plain; charset=utf-8", .cacheControl: "no-store"],
            body: Data(error.localizedDescription.utf8))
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
