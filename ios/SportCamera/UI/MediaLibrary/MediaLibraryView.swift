import SwiftUI
import UIKit

struct MediaLibraryView: View {
    @Binding var isTabBarHidden: Bool
    @EnvironmentObject private var appState: AppState
    @State private var deleteErrorMessage: String?
    @State private var isSelectionMode = false
    @State private var selectedRecordingIDs: Set<UUID> = []
    @State private var selectableIDs: Set<UUID> = []
    @State private var unavailableReasons: [UUID: String] = [:]
    @State private var detailRecording: RecordingMetadata?
    @State private var navDestination: WirelessTransferDestination?
    @State private var isTransferNavPresented = false
    @State private var isQRScannerPresented = false
    @State private var isDuplicateAlertPresented = false
    @State private var pendingDuplicateIDs: Set<UUID> = []
    @State private var pendingUnsentIDs: Set<UUID> = []

    private let bgDark = Color(red: 0.03, green: 0.05, blue: 0.07)
    private let surfaceCard = Color(red: 0.055, green: 0.09, blue: 0.12)
    private let transferMint = Color(red: 0.31, green: 0.88, blue: 0.78)
    private let mintInk = Color(red: 0.02, green: 0.12, blue: 0.11)
    private let amber = Color(red: 0.96, green: 0.65, blue: 0.14)

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerRow

                Group {
                    if appState.recordingRepository.recordings.isEmpty {
                        ContentUnavailableView(
                            "暂无视频",
                            systemImage: "film",
                            description: Text("完成录制后，原片会直接保存到本机媒体库。")
                        )
                    } else {
                        List {
                            if !coordinator.pendingPairings.isEmpty {
                                Section {
                                    pendingPairingBanner
                                        .listRowBackground(surfaceCard)
                                }
                            }

                            if hasActiveTransferBanner {
                                Section {
                                    activeTransferBanner
                                        .listRowBackground(surfaceCard)
                                }
                            }

                            ForEach(WirelessTransferCatalog.dateGroups(appState.recordingRepository.recordings), id: \.date) { group in
                                Section {
                                    ForEach(group.recordings) { recording in
                                        recordingCard(recording)
                                    }
                                } header: {
                                    HStack {
                                        Text(group.date.formatted(.dateTime.year().month().day()))
                                        Spacer()
                                        Text("\(group.recordings.count) 段")
                                    }
                                    .foregroundStyle(.white.opacity(0.6))
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .background(bgDark.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .task {
                coordinator.refreshTrustedComputers()
                refreshAvailability()
                await appState.recordingRepository.generateMissingThumbnails()
            }
            .onChange(of: appState.recordingRepository.recordings) { _, _ in
                refreshAvailability()
                if appState.recordingRepository.recordings.isEmpty {
                    isSelectionMode = false
                }
            }
            .onChange(of: isTransferNavPresented) { _, _ in
                isTabBarHidden = isTransferNavPresented
            }
            .onChange(of: completedQueueToken) { _, _ in
                clearCompletedSelection()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                refreshAvailability()
            }
            .safeAreaInset(edge: .bottom) {
                if isSelectionMode && !appState.recordingRepository.recordings.isEmpty {
                    bottomSelectionDock
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isSelectionMode)
            .fullScreenCover(item: $detailRecording) { recording in
                PlaybackView(
                    recording: recording,
                    isSelected: selectionBinding(for: recording.id),
                    selectionUnavailableReason: unavailableReasons[recording.id],
                    onSelectForSend: {
                        detailRecording = nil
                        refreshAvailability()
                        if selectableIDs.contains(recording.id) {
                            selectedRecordingIDs = [recording.id]
                            isSelectionMode = true
                        }
                    }
                )
                .id(recording.id)
            }
            .navigationDestination(isPresented: $isTransferNavPresented) {
                switch navDestination {
                case .connectComputer:
                    ConnectComputerView(
                        coordinator: coordinator,
                        selectedIDs: selectedRecordingIDs,
                        repository: appState.recordingRepository,
                        onTransferStarted: {
                            navDestination = .transferDetail
                        }
                    )
                case .browserTransfer:
                    BrowserTransferView(
                        coordinator: coordinator,
                        selectedIDs: selectedRecordingIDs,
                        repository: appState.recordingRepository
                    )
                case .transferDetail, .none:
                    TransferDetailView(
                        coordinator: coordinator,
                        repository: appState.recordingRepository,
                        onSwitchComputer: {
                            navDestination = .connectComputer
                        },
                        onDoneToLibrary: {
                            clearCompletedSelection()
                            if selectedRecordingIDs.isEmpty {
                                isSelectionMode = false
                            }
                            isTransferNavPresented = false
                        }
                    )
                }
            }
            .fullScreenCover(isPresented: $isQRScannerPresented) {
                QRCodeScannerView { code in
                    Task {
                        let ok = await coordinator.connectByScanningQR(
                            rawPayload: code,
                            selectedIDs: selectedRecordingIDs,
                            repository: appState.recordingRepository
                        )
                        if ok {
                            openTransferDetail()
                        }
                    }
                }
            }
            .alert(
                duplicateAlertTitle,
                isPresented: $isDuplicateAlertPresented
            ) {
                if !pendingUnsentIDs.isEmpty {
                    Button("仅发送未传（\(pendingUnsentIDs.count) 段）") {
                        selectedRecordingIDs = pendingUnsentIDs
                        performDirectSend(ids: pendingUnsentIDs)
                    }
                    Button("全部发送（\(selectedRecordingIDs.count) 段）") {
                        performDirectSend(ids: selectedRecordingIDs)
                    }
                } else {
                    Button("仍要重新发送（\(selectedRecordingIDs.count) 段）") {
                        performDirectSend(ids: selectedRecordingIDs)
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("若电脑合辑中仍保留同一版本，接收端会自动复用并快速完成；若电脑已删除原片，将重新传输。")
            }
            .alert(
                "删除失败",
                isPresented: Binding(
                    get: { deleteErrorMessage != nil },
                    set: { if !$0 { deleteErrorMessage = nil } }
                )
            ) {
                Button("确定", role: .cancel) {}
            } message: {
                Text(deleteErrorMessage ?? "未知错误")
            }
        }
    }

    /// 顶部单行标题栏：左侧「媒体库」，右侧平级放置「选择/取消」按钮与电脑连接状态胶囊。
    private var headerRow: some View {
        let isConnected = coordinator.isComputerConnected
        let hasRecordings = !appState.recordingRepository.recordings.isEmpty

        return HStack(alignment: .center, spacing: 8) {
            Text("媒体库")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer(minLength: 6)

            if hasRecordings {
                Button {
                    if isSelectionMode {
                        isSelectionMode = false
                        selectedRecordingIDs.removeAll()
                    } else {
                        refreshAvailability()
                        isSelectionMode = true
                    }
                } label: {
                    Text(isSelectionMode ? "取消" : "选择")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isSelectionMode ? transferMint : .white.opacity(0.9))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            isSelectionMode ? transferMint.opacity(0.14) : surfaceCard,
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .stroke(isSelectionMode ? transferMint.opacity(0.42) : .white.opacity(0.15), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(isSelectionMode ? "退出选择模式" : "选择视频发送")
            }

            Button {
                coordinator.refreshTrustedComputers()
                navDestination = .connectComputer
                isTransferNavPresented = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isConnected ? transferMint : .gray)
                        .frame(width: 7, height: 7)
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 13, weight: .semibold))
                    Text(isConnected ? "已连接" : "未连接")
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(isConnected ? transferMint : .white.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(surfaceCard, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(isConnected ? transferMint.opacity(0.35) : .white.opacity(0.15), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(isConnected ? "已连接电脑，点击管理连接" : "未连接电脑，点击连接")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// 仅当存在活动发送清单或浏览器传输模式运行时，顶部展示实时进度入口并切换底部按钮为「查看传输详情」；
    /// 桌面接收服务保持在线空闲时，不阻断用户在媒体库继续勾选并直接发送新视频。
    private var hasActiveTransferBanner: Bool {
        coordinator.transferQueue?.isActive == true
            || (coordinator.isRunning && coordinator.mode == .browser)
    }

    private var pendingPairingBanner: some View {
        Button {
            coordinator.refreshTrustedComputers()
            navDestination = .connectComputer
            isTransferNavPresented = true
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(transferMint)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text("有新电脑请求连接")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(transferMint)
                    Text("点击前往「连接电脑」批准")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(transferMint)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private var queueProgressMetrics: (pct: Int, done: Int, count: Int) {
        guard let queue = coordinator.transferQueue, !queue.items.isEmpty else {
            return (0, 0, 0)
        }
        let total = queue.items.reduce(Int64(0)) { $0 + max(0, $1.video.fileSize) }
        let sent = queue.items.reduce(Int64(0)) { $0 + min($1.transferred, max(0, $1.video.fileSize)) }
        let done = queue.items.filter { $0.state == .completed }.count
        let pct = total > 0 ? min(100, Int((Double(sent) / Double(total)) * 100)) : (done == queue.items.count ? 100 : 0)
        return (pct, done, queue.items.count)
    }

    private var isBrowserModeActive: Bool {
        coordinator.isRunning && coordinator.mode == .browser && coordinator.transferQueue?.isActive != true
    }

    private var activeTransferBanner: some View {
        let queue = coordinator.transferQueue
        let isActive = queue?.isActive == true
        let metrics = queueProgressMetrics
        let targetName = queue.flatMap { q in
            coordinator.trustedComputers.first(where: { $0.id == q.receiverId })?.name
        } ?? coordinator.activeComputer?.name ?? "电脑"
        let accentColor: Color = (isActive || isBrowserModeActive) ? transferMint : Color(red: 0.2, green: 0.84, blue: 0.29)

        return Button {
            openActiveTransferDestination()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        HStack(spacing: 7) {
                            Circle()
                                .fill(coordinator.isRunning ? accentColor : amber)
                                .frame(width: 8, height: 8)
                            Text(
                                isBrowserModeActive
                                    ? "电脑浏览器下载服务运行中"
                                    : (queue != nil ? (isActive ? "正在传到 \(targetName)" : "传输已完成") : coordinator.statusText)
                            )
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(accentColor)
                                .lineLimit(1)
                        }
                        Spacer()
                        if !isBrowserModeActive, queue != nil {
                            Text("\(metrics.pct)% · \(metrics.done)/\(metrics.count)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }

                    if !isBrowserModeActive, queue != nil {
                        ProgressView(value: Double(metrics.pct), total: 100)
                            .tint(accentColor)
                    } else {
                        Text(isBrowserModeActive ? "点击查看局域网访问地址或停止服务" : "点击查看传输详情")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(transferMint)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    /// 底部悬浮选片控制条：左侧两行摘要，右侧不折行紧凑胶囊按钮，下方主发送按钮。
    private var bottomSelectionDock: some View {
        let activeComp = coordinator.activeComputer
        let activeCompID = activeComp?.id
        let selectedDupCount = appState.recordingRepository.recordings.filter {
            selectedRecordingIDs.contains($0.id) && coordinator.isTransferred($0, to: activeCompID)
        }.count
        let unsentSelectable = appState.recordingRepository.recordings.filter {
            selectableIDs.contains($0.id) && !coordinator.isTransferred($0, to: activeCompID)
        }
        let allSelected = !selectableIDs.isEmpty && selectedRecordingIDs == selectableIDs

        return VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已选 \(selectedRecordingIDs.count) 段 · \(ByteCountFormatter.string(fromByteCount: selectedSize, countStyle: .file))")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if selectedDupCount > 0 {
                        Text("含 \(selectedDupCount) 段已传至当前电脑")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(transferMint)
                            .lineLimit(1)
                    } else {
                        Text(activeComp != nil ? "勾选后直接发往 \(activeComp!.name)" : "勾选后可扫码直连电脑传输")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    if activeComp != nil {
                        Button("选未传") {
                            refreshAvailability()
                            selectedRecordingIDs = Set(unsentSelectable.map(\.id))
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(transferMint.opacity(0.14), in: Capsule())
                        .foregroundStyle(transferMint)
                        .fixedSize()
                        .disabled(unsentSelectable.isEmpty)
                    }

                    Button(allSelected ? "清空" : "全选") {
                        refreshAvailability()
                        if allSelected {
                            selectedRecordingIDs.removeAll()
                        } else {
                            selectedRecordingIDs = selectableIDs
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .foregroundStyle(.white)
                    .fixedSize()
                    .disabled(selectableIDs.isEmpty)

                    if !selectedRecordingIDs.isEmpty && !allSelected {
                        Button("清空") {
                            selectedRecordingIDs.removeAll()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .fixedSize()
                    }
                }
            }

            Button {
                handlePrimaryTransferTap()
            } label: {
                HStack(spacing: 6) {
                    Text(primaryButtonTitle)
                        .font(.subheadline.weight(.heavy))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(systemName: hasActiveTransferBanner ? "chevron.right" : "arrow.right")
                        .font(.subheadline.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(transferMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .foregroundStyle(mintInk)
            }
            .buttonStyle(.plain)
            .disabled(!hasActiveTransferBanner && selectedRecordingIDs.isEmpty)
            .opacity(!hasActiveTransferBanner && selectedRecordingIDs.isEmpty ? 0.42 : 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(surfaceCard.opacity(0.96), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.11), lineWidth: 1)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var primaryButtonTitle: String {
        if hasActiveTransferBanner {
            if isBrowserModeActive {
                return "查看浏览器下载地址"
            }
            if coordinator.transferQueue?.isActive == true {
                return "查看传输详情（\(queueProgressMetrics.pct)%）"
            }
            return "查看传输详情"
        }
        if let activeComp = coordinator.activeComputer {
            return "传到 \(activeComp.name)（\(selectedRecordingIDs.count) 段）"
        }
        return "扫码连接电脑并传输（\(selectedRecordingIDs.count) 段）"
    }

    private var duplicateAlertTitle: String {
        let name = coordinator.activeComputer?.name ?? "当前电脑"
        if pendingUnsentIDs.isEmpty {
            return "所选 \(pendingDuplicateIDs.count) 段视频均已传至 \(name)"
        }
        return "所选包含 \(pendingDuplicateIDs.count) 段已传至 \(name)"
    }

    private func handlePrimaryTransferTap() {
        if hasActiveTransferBanner {
            openActiveTransferDestination()
            return
        }
        refreshAvailability()
        guard !selectedRecordingIDs.isEmpty else { return }
        guard let activeComp = coordinator.activeComputer else {
            isQRScannerPresented = true
            return
        }
        let dups = Set(appState.recordingRepository.recordings.filter {
            selectedRecordingIDs.contains($0.id) && coordinator.isTransferred($0, to: activeComp.id)
        }.map(\.id))
        if !dups.isEmpty {
            pendingDuplicateIDs = dups
            pendingUnsentIDs = selectedRecordingIDs.subtracting(dups)
            isDuplicateAlertPresented = true
        } else {
            performDirectSend(ids: selectedRecordingIDs)
        }
    }

    private func performDirectSend(ids: Set<UUID>) {
        guard let activeComp = coordinator.activeComputer, !ids.isEmpty else { return }
        Task {
            _ = await coordinator.sendDirectly(
                selectedIDs: ids,
                to: activeComp.id,
                repository: appState.recordingRepository
            )
            openTransferDetail()
        }
    }

    private func openActiveTransferDestination() {
        navDestination = isBrowserModeActive ? .browserTransfer : .transferDetail
        isTransferNavPresented = true
    }

    private func openTransferDetail() {
        navDestination = .transferDetail
        isTransferNavPresented = true
    }

    private var completedQueueToken: String {
        guard let queue = coordinator.transferQueue else { return "" }
        let completed = queue.items
            .filter { $0.state == .completed }
            .map { $0.id.uuidString }
            .sorted()
            .joined(separator: ",")
        return "\(queue.queueId.uuidString):\(completed)"
    }

    private func clearCompletedSelection() {
        guard let queue = coordinator.transferQueue else { return }
        let completedIDs = Set(queue.items.filter { $0.state == .completed }.map(\.id))
        if !completedIDs.isEmpty {
            selectedRecordingIDs.subtract(completedIDs)
            if selectedRecordingIDs.isEmpty && !queue.isActive {
                isSelectionMode = false
            }
        }
    }

    private var coordinator: WirelessTransferCoordinator { appState.wirelessTransferCoordinator }

    private var selectedSize: Int64 {
        appState.recordingRepository.recordings
            .filter { selectedRecordingIDs.contains($0.id) }
            .reduce(0) { $0 + $1.fileSize }
    }

    private func recordingCard(_ recording: RecordingMetadata) -> some View {
        let isTransferred = coordinator.isTransferred(recording, to: coordinator.activeComputer?.id)
        let isSelected = selectedRecordingIDs.contains(recording.id)
        let isSelectable = selectableIDs.contains(recording.id)

        return HStack(spacing: 10) {
            if isSelectionMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? transferMint : (isSelectable ? .gray : .gray.opacity(0.35)))
                    .frame(width: 30, height: 56)
            }

            Button {
                if isSelectionMode {
                    guard isSelectable else { return }
                    selectionBinding(for: recording.id).wrappedValue = !isSelected
                } else {
                    detailRecording = recording
                }
            } label: {
                RecordingRow(
                    recording: recording,
                    unavailableReason: unavailableReasons[recording.id],
                    isTransferred: isTransferred,
                    mint: transferMint,
                    amber: amber
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRowBackground(isSelectionMode && isSelected ? transferMint.opacity(0.08) : surfaceCard)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteRecording(recording)
            } label: { Label("删除", systemImage: "trash") }
        }
    }

    private func deleteRecording(_ recording: RecordingMetadata) {
        if coordinator.isStarting || coordinator.isStopping {
            deleteErrorMessage = "无线传输服务正在切换状态，请稍后再试。"
            return
        }
        if let queue = coordinator.transferQueue,
           queue.isActive,
           queue.items.contains(where: { $0.id == recording.id && $0.state != .completed }) {
            deleteErrorMessage = "该视频正在传输队列中，请等待完成或先取消本次发送后再删除。"
            return
        }
        do {
            try appState.recordingRepository.delete(recording)
            selectedRecordingIDs.remove(recording.id)
            Task { await coordinator.notifyVideoDeleted(id: recording.id) }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }

    private func selectionBinding(for id: UUID) -> Binding<Bool> {
        Binding(get: { selectedRecordingIDs.contains(id) }, set: { selected in
            refreshAvailability()
            if selected && selectableIDs.contains(id) { selectedRecordingIDs.insert(id) }
            else { selectedRecordingIDs.remove(id) }
        })
    }

    private func refreshAvailability() {
        let repository = appState.recordingRepository
        var reasons: [UUID: String] = [:]
        do {
            let recoveringID = try RecordingRecoveryStore.shared.load()?.id
            for recording in repository.recordings {
                reasons[recording.id] = WirelessTransferCatalog.unavailableReason(
                    for: recording, in: repository.videoDirectory, recoveringID: recoveringID
                )
            }
        } catch {
            for recording in repository.recordings { reasons[recording.id] = "请先在相机页处理异常录像恢复信息" }
        }
        unavailableReasons = reasons
        selectableIDs = Set(repository.recordings.filter { reasons[$0.id] == nil }.map(\.id))
        selectedRecordingIDs.formIntersection(selectableIDs)
    }
}

private struct RecordingRow: View {
    let recording: RecordingMetadata
    let unavailableReason: String?
    let isTransferred: Bool
    let mint: Color
    let amber: Color

    var body: some View {
        HStack(spacing: 12) {
            RecordingThumbnailView(url: recording.thumbnailURL, duration: recording.duration)

            VStack(alignment: .leading, spacing: 5) {
                Text(recording.createdAt.formatted(.dateTime.hour().minute().second()))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text("\(recording.resolution) · \(recording.fps)fps · \(ByteCountFormatter.string(fromByteCount: recording.fileSize, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if isTransferred {
                        Label("已传", systemImage: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(mint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(mint.opacity(0.14), in: Capsule())
                    }
                    if !recording.markers.isEmpty {
                        Label("\(recording.markers.count) 标记", systemImage: "bookmark.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(amber)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(amber.opacity(0.15), in: Capsule())
                    }
                }
                if let unavailableReason {
                    Text(unavailableReason).font(.caption).foregroundStyle(amber)
                }
            }
        }
    }
}

private struct RecordingThumbnailView: View {
    let url: URL?
    let duration: TimeInterval
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "video.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.white.opacity(0.06))
                }
            }
            .frame(width: 90, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            Text(formattedVideoDuration(duration))
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(4)
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: url.path)
            }.value
        }
    }
}

private func formattedVideoDuration(_ duration: TimeInterval) -> String {
    let seconds = duration.isFinite ? max(0, Int(duration.rounded())) : 0
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    let remainingSeconds = seconds % 60
    if hours > 0 {
        return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
    }
    return String(format: "%02d:%02d", minutes, remainingSeconds)
}

#Preview {
    MediaLibraryView(isTabBarHidden: .constant(false))
        .environmentObject(AppState())
}
