import CoreImage.CIFilterBuiltins
import SwiftUI

/// 解耦后的入口路由：区分「连接电脑管理」「浏览器下载」与「传输详情进度」三个纯粹页面。
enum WirelessTransferDestination: Hashable {
    case connectComputer
    case browserTransfer
    case transferDetail
}

private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)
private let quietSurface2 = Color(red: 0.082, green: 0.133, blue: 0.176)
private let quietMint = Color(red: 0.306, green: 0.878, blue: 0.776)
private let quietMintInk = Color(red: 0.020, green: 0.125, blue: 0.110)
private let quietAmber = Color(red: 0.961, green: 0.651, blue: 0.137)
private let quietRed = Color(red: 1.0, green: 0.271, blue: 0.227)
private let quietGreen = Color(red: 0.196, green: 0.843, blue: 0.294)

// MARK: - 页面一：连接电脑管理页（服务开关、扫码直连、切换/撤销可信电脑、独立浏览器下载入口）

struct ConnectComputerView: View {
    @ObservedObject var coordinator: WirelessTransferCoordinator
    let selectedIDs: Set<UUID>
    let repository: RecordingRepository
    let onTransferStarted: () -> Void

    @State private var isScannerPresented = false
    @State private var isManualAddressExpanded = false
    @State private var copiedURL: URL?
    @State private var copyFeedbackResetTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                serviceStatusStrip

                scanHeroButton

                if let errorMessage = coordinator.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(quietAmber)
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(quietAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                if !coordinator.pendingPairings.isEmpty {
                    pendingPairingsSection
                }

                trustedComputersSection

                otherMethodsSection

                if coordinator.isRunning && coordinator.mode == .desktop,
                   let manualURL = coordinator.browserURLs.first {
                    manualAddressPanel(manualURL)
                }
            }
            .padding(16)
        }
        .background(quietBg.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .navigationTitle("连接电脑")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { coordinator.refreshTrustedComputers() }
        .onDisappear { copyFeedbackResetTask?.cancel() }
        .fullScreenCover(isPresented: $isScannerPresented) {
            QRCodeScannerView { code in
                Task {
                    let ok = await coordinator.connectByScanningQR(
                        rawPayload: code,
                        selectedIDs: [],
                        repository: repository
                    )
                    if ok && coordinator.transferQueue?.isActive == true {
                        onTransferStarted()
                    }
                }
            }
        }
    }

    /// 顶部无线连接服务总开关条（对齐 Demo `summary-strip`）。
    private var serviceStatusStrip: some View {
        let isDesktopRunning = coordinator.isRunning && coordinator.mode == .desktop
        let activeName = coordinator.activeComputer?.name

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("无线连接服务")
                    .font(.subheadline.weight(.bold))
                Text(
                    isDesktopRunning
                        ? (coordinator.isComputerConnected
                            ? (coordinator.lastHandshakeSummary ?? (activeName.map { "已连接：\($0)" } ?? "电脑已连接"))
                            : "服务已开启，等待电脑连接…")
                        : "服务已关闭"
                )
                .font(.caption)
                .foregroundStyle(isDesktopRunning && coordinator.isComputerConnected ? quietMint.opacity(0.9) : .secondary)
                .lineLimit(2)
            }

            Spacer(minLength: 8)

            Toggle(
                "",
                isOn: Binding(
                    get: { isDesktopRunning },
                    set: { enabled in
                        Task {
                            if enabled {
                                await coordinator.start(
                                    mode: .desktop,
                                    selectedIDs: [],
                                    repository: repository
                                )
                            } else {
                                await coordinator.stop()
                            }
                        }
                    }
                )
            )
            .labelsHidden()
            .tint(quietMint)
            .disabled(coordinator.isStarting || coordinator.isStopping)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(quietSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isDesktopRunning ? quietMint.opacity(0.35) : .white.opacity(0.08), lineWidth: 1)
        }
    }

    /// 扫码直连电脑主卡片按钮（对齐 Demo `scan-hero-btn`）。
    private var scanHeroButton: some View {
        Button {
            isScannerPresented = true
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(coordinator.isRunning && coordinator.mode == .desktop ? "扫电脑二维码切换 / 配对" : "扫电脑二维码连接")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("打开电脑端「手机接收」二维码，一扫即信并自动连接")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 8)

                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(quietMintInk)
                    .frame(width: 44, height: 44)
                    .background(quietMint, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .padding(16)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.19, blue: 0.22), quietSurface],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(quietMint.opacity(0.4), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(coordinator.isStarting || coordinator.isStopping)
    }

    private var pendingPairingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("等待确认的新电脑")
                .font(.caption.weight(.bold))
                .foregroundStyle(quietMint)
                .padding(.horizontal, 4)

            ForEach(coordinator.pendingPairings) { pairing in
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        HStack(spacing: 10) {
                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(quietMint)
                                .frame(width: 30, height: 30)
                                .background(quietSurface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pairing.name)
                                    .font(.subheadline.weight(.bold))
                                Text(pairing.platform)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text("请求连接")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(quietMint)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(quietMint.opacity(0.14), in: Capsule())
                    }

                    Text("允许后将记住此电脑并设为当前接收目标（服务运行时可访问完整媒体库）。")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))

                    HStack(spacing: 10) {
                        Button {
                            Task { await coordinator.denyPairing(pairing) }
                        } label: {
                            Text("拒绝")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(quietRed)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(quietSurface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task {
                                await coordinator.approvePairing(pairing)
                                coordinator.selectActiveComputer(pairing.deviceID)
                            }
                        } label: {
                            Text("允许并连接")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(quietMintInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(quietMint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(15)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.17, blue: 0.20), quietSurface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(quietMint.opacity(0.4), lineWidth: 1)
                }
            }
        }
    }

    private var trustedComputersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已信任电脑（点选切换当前目标）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                Text("\(coordinator.trustedComputers.count) 台")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                if coordinator.trustedComputers.isEmpty {
                    Text("尚未信任任何电脑，点击上方扫码即可连接。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(15)
                } else {
                    ForEach(Array(coordinator.trustedComputers.enumerated()), id: \.element.id) { index, computer in
                        let isActive = coordinator.activeComputer?.id == computer.id
                        HStack(spacing: 12) {
                            Button {
                                coordinator.selectActiveComputer(computer.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isActive ? "checkmark" : "laptopcomputer")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(isActive ? quietMintInk : quietMint)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            isActive ? quietMint : quietSurface2,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(computer.name)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(isActive ? quietMint : .white)
                                            .lineLimit(1)
                                        Text(isActive ? "\(computer.platform) · 当前默认目标" : computer.platform)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button("撤销", role: .destructive) {
                                Task { await coordinator.revokeComputer(computer) }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(quietRed)
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 13)
                        .background(isActive ? quietMint.opacity(0.06) : .clear)

                        if index < coordinator.trustedComputers.count - 1 {
                            Divider().overlay(.white.opacity(0.07))
                        }
                    }
                }
            }
            .background(quietSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 1)
            }
        }
    }

    private var otherMethodsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("其他方式")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.horizontal, 4)

            NavigationLink {
                BrowserTransferView(
                    coordinator: coordinator,
                    selectedIDs: selectedIDs,
                    repository: repository
                )
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "safari")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(quietMint)
                        .frame(width: 28, height: 28)
                        .background(quietSurface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text("通过电脑浏览器下载（免装软件）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 13)
                .background(quietSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func manualAddressPanel(_ url: URL) -> some View {
        let isCopied = copiedURL == url
        return DisclosureGroup(isExpanded: $isManualAddressExpanded) {
            HStack(spacing: 10) {
                Text(url.absoluteString)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(quietMint)
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer()
                Button(isCopied ? "已复制" : "复制") {
                    copyURL(url)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(quietMint)
            }
            .padding(.top, 10)
        } label: {
            Text("手动连接地址（Bonjour 失败时使用）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
        .tint(quietMint)
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(quietSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func copyURL(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copyFeedbackResetTask?.cancel()
        copiedURL = url
        copyFeedbackResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedURL = nil
        }
    }
}

// MARK: - 独立备选页：电脑浏览器下载（对齐 Demo `renderTransferBrowser`）

struct BrowserTransferView: View {
    @ObservedObject var coordinator: WirelessTransferCoordinator
    let selectedIDs: Set<UUID>
    let repository: RecordingRepository

    @State private var isQRExpanded = false
    @State private var copiedURL: URL?
    @State private var copyFeedbackResetTask: Task<Void, Never>?

    private var isBrowserRunning: Bool {
        coordinator.isRunning && coordinator.mode == .browser
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("电脑浏览器访问地址")
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text("仅所选 \(selectedIDs.count) 段")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(quietMint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(quietMint.opacity(0.14), in: Capsule())
                    }

                    if isBrowserRunning, let firstURL = coordinator.browserURLs.first {
                        let isCopied = copiedURL == firstURL
                        VStack(spacing: 6) {
                            Text("在同一 Wi-Fi 下的电脑浏览器输入")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(firstURL.absoluteString)
                                .font(.system(size: 18, weight: .bold, design: .monospaced))
                                .foregroundStyle(quietMint)
                                .textSelection(.enabled)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .padding(.horizontal, 12)
                        .background(quietBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(quietMint.opacity(0.28), lineWidth: 1)
                        }

                        Button {
                            copyURL(firstURL)
                        } label: {
                            Label(
                                isCopied ? "已复制（Mac 可直接 ⌘V 粘贴）" : "复制访问地址",
                                systemImage: isCopied ? "checkmark" : "doc.on.doc"
                            )
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(quietMintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        DisclosureGroup("给平板 / 其他手机扫码下载", isExpanded: $isQRExpanded) {
                            VStack(spacing: 8) {
                                TransferQRCodeView(value: firstURL.absoluteString)
                                    .frame(width: 144, height: 144)
                                    .padding(10)
                                    .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                Text("仅用于另一台移动设备相机扫码")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 12)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .tint(quietMint)
                        .padding(12)
                        .background(quietBg.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            Task { await coordinator.stop() }
                        } label: {
                            Text("停止浏览器下载服务")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(quietRed)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(quietRed.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .stroke(quietRed.opacity(0.6), lineWidth: 1.2)
                                }
                        }
                        .buttonStyle(.plain)
                    } else {
                        VStack(spacing: 12) {
                            Text(selectedIDs.isEmpty ? "请先返回媒体库勾选要下载的视频。" : "开启后会生成局域网临时下载页，无需在电脑安装客户端。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 6)

                            Button {
                                Task {
                                    if coordinator.isRunning {
                                        await coordinator.stop()
                                    }
                                    await coordinator.start(
                                        mode: .browser,
                                        selectedIDs: selectedIDs,
                                        repository: repository
                                    )
                                }
                            } label: {
                                Label("开启浏览器下载（\(selectedIDs.count) 段）", systemImage: "safari")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(quietMintInk)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedIDs.isEmpty || coordinator.isStarting || coordinator.isStopping)
                            .opacity(selectedIDs.isEmpty ? 0.42 : 1)
                        }
                    }

                    Label("无验证码，同一 Wi-Fi 内设备可访问本次所选视频。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(quietAmber)
                }
                .padding(16)
                .background(quietSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                }
            }
            .padding(16)
        }
        .background(quietBg.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .navigationTitle("电脑浏览器下载")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onDisappear { copyFeedbackResetTask?.cancel() }
    }

    private func copyURL(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copyFeedbackResetTask?.cancel()
        copiedURL = url
        copyFeedbackResetTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedURL = nil
        }
    }
}

// MARK: - 页面二：传输详情页（大号总百分比 + 逐项进度明细 + 吸底红框取消按钮）

struct TransferDetailView: View {
    @ObservedObject var coordinator: WirelessTransferCoordinator
    let repository: RecordingRepository
    let onSwitchComputer: () -> Void
    let onDoneToLibrary: () -> Void

    private var queueSummary: (total: Int64, sent: Int64, pct: Int, done: Int, count: Int) {
        guard let queue = coordinator.transferQueue, !queue.items.isEmpty else {
            return (0, 0, 0, 0, 0)
        }
        let total = queue.items.reduce(Int64(0)) { $0 + max(0, $1.video.fileSize) }
        let sent = queue.items.reduce(Int64(0)) { $0 + min($1.transferred, max(0, $1.video.fileSize)) }
        let done = queue.items.filter { $0.state == .completed }.count
        let pct = total > 0 ? min(100, Int((Double(sent) / Double(total)) * 100)) : (done == queue.items.count ? 100 : 0)
        return (total, sent, pct, done, queue.items.count)
    }

    private var isAllDone: Bool {
        let s = queueSummary
        return coordinator.transferQueue != nil && s.count > 0 && s.done == s.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let errorMessage = coordinator.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(quietAmber)
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(quietAmber.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(quietAmber.opacity(0.4), lineWidth: 1)
                        }
                }

                if let queue = coordinator.transferQueue {
                    heroSummaryCard(queue)
                    fileListSection(queue)
                } else {
                    emptyQueueView
                }
            }
            .padding(16)
        }
        .background(quietBg.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .navigationTitle("传输详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onSwitchComputer()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 12, weight: .semibold))
                        Text("换电脑")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(quietSurface, in: Capsule())
                    .overlay {
                        Capsule().stroke(.white.opacity(0.12), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let queue = coordinator.transferQueue {
                stickyBottomDock(queue)
            }
        }
    }

    private var emptyQueueView: some View {
        VStack(spacing: 12) {
            Image(systemName: "paperplane")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("当前没有传输任务")
                .font(.headline)
            Text("回到媒体库勾选需要发送的视频，点击底部「传到电脑」即可直接开始。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button {
                onDoneToLibrary()
            } label: {
                Text("返回媒体库选片")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(quietMintInk)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(quietSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func heroSummaryCard(_ queue: WirelessTransferQueue) -> some View {
        let s = queueSummary
        let computerName = coordinator.trustedComputers.first(where: { $0.id == queue.receiverId })?.name
            ?? coordinator.activeComputer?.name
            ?? "目标电脑"
        let isCancelled = queue.state == .cancelled
        let accent: Color = isAllDone ? quietGreen : (isCancelled ? quietAmber : (coordinator.isRunning ? quietMint : quietAmber))
        let statusText = isAllDone ? "全部完成" : (isCancelled ? "已取消" : (coordinator.isRunning ? "传输中" : "已中断"))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("目标电脑")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(computerName)
                        .font(.headline.weight(.bold))
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accent.opacity(0.14), in: Capsule())
            }

            HStack(alignment: .firstTextBaseline) {
                Text("\(s.pct)%")
                    .font(.system(size: 36, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(isAllDone ? quietGreen : quietMint)
                Spacer()
                Text("\(ByteCountFormatter.string(fromByteCount: s.sent, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: s.total, countStyle: .file)) · \(s.done)/\(s.count) 段")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.08))
                    Capsule()
                        .fill(isAllDone ? quietGreen : quietMint)
                        .frame(width: geo.size.width * CGFloat(s.pct) / 100.0)
                        .animation(.easeOut(duration: 0.25), value: s.pct)
                }
            }
            .frame(height: 7)

            if let summary = coordinator.lastHandshakeSummary {
                Text(summary)
                    .font(.caption2)
                    .foregroundStyle(quietMint.opacity(0.88))
            }
        }
        .padding(16)
        .background(
            isAllDone
                ? AnyShapeStyle(quietSurface)
                : AnyShapeStyle(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.17, blue: 0.20), quietSurface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                ),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isAllDone ? .white.opacity(0.1) : quietMint.opacity(0.4), lineWidth: 1)
        }
    }

    private func fileListSection(_ queue: WirelessTransferQueue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("文件传输明细")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.62))
                Spacer()
                Text("原片保留在手机")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.46))
            }
            .padding(.horizontal, 4)

            VStack(spacing: 8) {
                ForEach(queue.items) { item in
                    let isReused = item.state == .completed && item.message?.contains("复用") == true
                    let isDone = item.state == .completed || isReused
                    let pct = item.video.fileSize > 0
                        ? min(100, Int((Double(item.transferred) / Double(item.video.fileSize)) * 100))
                        : (isDone ? 100 : 0)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Text(item.video.fileName)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(itemStatusLabel(item: item, isReused: isReused, pct: pct))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(itemStatusColor(item: item, isReused: isReused))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.08))
                                Capsule()
                                    .fill(item.state == .failed ? quietAmber : (isDone ? quietGreen : quietMint))
                                    .frame(width: geo.size.width * CGFloat(pct) / 100.0)
                            }
                        }
                        .frame(height: 5)

                        Text(
                            isReused
                                ? "版本一致，免重复下载"
                                : "\(ByteCountFormatter.string(fromByteCount: item.transferred, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: item.video.fileSize, countStyle: .file))"
                        )
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)

                        if let message = item.message, !message.isEmpty, !isReused {
                            Text(message)
                                .font(.caption2)
                                .foregroundStyle(item.state == .failed ? quietAmber : .secondary)
                        }
                    }
                    .padding(13)
                    .background(quietSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(.white.opacity(0.07), lineWidth: 1)
                    }
                }
            }
        }
    }

    /// 底部吸底操作坞：传输中常驻红框「取消本次发送」；完成后展示「完成并返回媒体库」。
    private func stickyBottomDock(_ queue: WirelessTransferQueue) -> some View {
        VStack(spacing: 9) {
            if queue.isActive && !isAllDone {
                Text("保持 App 在前台 · 取消后已完成文件保留")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !coordinator.isRunning {
                    Button {
                        Task {
                            await coordinator.start(
                                mode: .desktop,
                                selectedIDs: Set(queue.items.map(\.id)),
                                repository: repository
                            )
                        }
                    } label: {
                        Label("恢复传输服务（由电脑继续接收）", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(quietMintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    Task { await coordinator.cancelQueue() }
                } label: {
                    Label("取消本次发送", systemImage: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.41, blue: 0.38))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(quietRed.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(quietRed.opacity(0.65), lineWidth: 1.5)
                        }
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    onDoneToLibrary()
                } label: {
                    Text("完成并返回媒体库")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(quietMintInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(quietBg.opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private func itemStatusLabel(item: WirelessTransferQueue.Item, isReused: Bool, pct: Int) -> String {
        if isReused { return "电脑已有 · 已复用" }
        switch item.state {
        case .completed: return "已完成"
        case .downloading: return "\(pct)%"
        case .failed: return "已中断"
        case .pending: return "等待接收"
        }
    }

    private func itemStatusColor(item: WirelessTransferQueue.Item, isReused: Bool) -> Color {
        if isReused || item.state == .completed { return quietGreen }
        if item.state == .failed { return quietAmber }
        return quietMint
    }
}

private struct TransferQRCodeView: View {
    let value: String
    private let context = CIContext()

    var body: some View {
        if let image = makeQRCodeImage(from: value) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        }
    }

    private func makeQRCodeImage(from text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
