import CoreImage.CIFilterBuiltins
import SwiftUI

struct WirelessTransferView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var coordinator: WirelessTransferCoordinator

    let selectedIDs: Set<UUID>
    let repository: RecordingRepository

    @State private var selectedMode: WirelessTransferMode
    @State private var copiedURL: URL?
    @State private var copyFeedbackResetTask: Task<Void, Never>?

    init(
        coordinator: WirelessTransferCoordinator,
        selectedIDs: Set<UUID>,
        repository: RecordingRepository,
        initialMode: WirelessTransferMode
    ) {
        self.coordinator = coordinator
        self.selectedIDs = selectedIDs
        self.repository = repository
        _selectedMode = State(initialValue: initialMode)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero
                modePicker

                if selectedMode == .browser {
                    browserSection
                } else {
                    desktopSection
                }

                if let errorMessage = coordinator.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                }

                serviceControls
            }
            .padding(18)
        }
        .background(Color(red: 0.025, green: 0.075, blue: 0.095).ignoresSafeArea())
        .foregroundStyle(.white)
        .navigationTitle("无线传输")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(red: 0.025, green: 0.075, blue: 0.095), for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onChange(of: selectedMode) { _, _ in
            clearCopyFeedback()
            guard coordinator.isRunning else { return }
            Task { await coordinator.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, coordinator.isRunning else { return }
            Task { await coordinator.stop() }
        }
        .onDisappear {
            clearCopyFeedback()
            Task { await coordinator.stop() }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "wifi")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(transferMint)
                Spacer()
                statusPill
            }

            Text("视频不绕路，\n直接到电脑。")
                .font(.system(size: 37, weight: .black, design: .rounded))
                .tracking(-1.1)
                .fixedSize(horizontal: false, vertical: true)

            Text("原视频直接从 App 私有媒体库读取，不需要导出系统相册。")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.66))
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [Color(red: 0.06, green: 0.22, blue: 0.25), Color(red: 0.035, green: 0.12, blue: 0.15)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .stroke(transferMint.opacity(0.16), lineWidth: 18)
                .frame(width: 150, height: 150)
                .offset(x: 48, y: 54)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var statusPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(coordinator.isRunning ? transferMint : .gray)
                .frame(width: 8, height: 8)
            Text(coordinator.isRunning ? "服务运行中" : "尚未启动")
        }
        .font(.caption.weight(.bold))
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(.black.opacity(0.24), in: Capsule())
    }

    private var modePicker: some View {
        Picker("传输方式", selection: $selectedMode) {
            ForEach(WirelessTransferMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .disabled(coordinator.isRunning)
    }

    @ViewBuilder
    private var browserSection: some View {
        transferCard(title: "电脑浏览器", systemImage: "safari.fill") {
            Text("手机已选择 \(selectedIDs.count) 个视频。电脑打开下方地址后，可以逐个下载。")
                .foregroundStyle(.white.opacity(0.7))

            if coordinator.isRunning {
                if let firstURL = coordinator.browserURLs.first {
                    TransferQRCodeView(value: firstURL.absoluteString)
                        .frame(width: 154, height: 154)
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity)
                }

                ForEach(coordinator.browserURLs, id: \.self) { url in
                    let isCopied = copiedURL == url
                    Button {
                        copyBrowserURL(url)
                    } label: {
                        HStack {
                            Text(url.absoluteString)
                                .font(.system(.footnote, design: .monospaced).weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            if isCopied {
                                Label("已复制", systemImage: "checkmark.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(transferMint)
                                    .transition(.scale.combined(with: .opacity))
                            } else {
                                Image(systemName: "doc.on.doc")
                            }
                        }
                        .padding(12)
                        .background(
                            isCopied ? transferMint.opacity(0.14) : .black.opacity(0.25),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCopied ? "无线传输地址已复制" : "复制无线传输地址")
                    .animation(.easeInOut(duration: 0.2), value: isCopied)
                }

                if copiedURL != nil {
                    Label("地址已复制到剪贴板", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(transferMint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .accessibilityIdentifier("wireless-copy-feedback")
                }
            }

            Label("此模式不设验证码，同一 Wi-Fi 内的设备可能访问本次选中的视频。", systemImage: "exclamationmark.shield")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var desktopSection: some View {
        transferCard(title: "SportCamera 接收端", systemImage: "desktopcomputer") {
            Text("macOS 和 Windows 接收端会自动发现手机。首次连接需要在这里允许，之后会记住该电脑。")
                .foregroundStyle(.white.opacity(0.7))

            if !coordinator.pendingPairings.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("等待确认")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(transferMint)
                    ForEach(coordinator.pendingPairings) { pairing in
                        VStack(alignment: .leading, spacing: 10) {
                            Label(pairing.name, systemImage: "laptopcomputer")
                                .font(.headline)
                            Text(pairing.platform)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                Button("拒绝", role: .destructive) {
                                    Task { await coordinator.denyPairing(pairing) }
                                }
                                .buttonStyle(.bordered)
                                Spacer()
                                Button("允许并记住") {
                                    Task { await coordinator.approvePairing(pairing) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(transferMint)
                                .foregroundStyle(Color(red: 0.025, green: 0.075, blue: 0.095))
                            }
                        }
                        .padding(12)
                        .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }

            if !coordinator.trustedComputers.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("已信任电脑")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.55))
                    ForEach(coordinator.trustedComputers) { computer in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(computer.name).font(.subheadline.weight(.bold))
                                Text(computer.platform).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("撤销", role: .destructive) {
                                Task { await coordinator.revokeComputer(computer) }
                            }
                            .font(.caption.weight(.bold))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if coordinator.isRunning {
                Text("服务已通过 Bonjour 发布。自动发现失败时，可在电脑接收端手动输入以下地址。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(coordinator.browserURLs, id: \.self) { url in
                    Text(url.absoluteString)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var serviceControls: some View {
        VStack(spacing: 12) {
            if coordinator.isRunning {
                Label("请保持本页面在前台，锁屏或切换 App 会停止服务。", systemImage: "iphone.gen3")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button(role: .destructive) {
                    Task { await coordinator.stop() }
                } label: {
                    Label("停止无线传输", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    Task {
                        await coordinator.start(
                            mode: selectedMode,
                            selectedIDs: selectedIDs,
                            repository: repository
                        )
                    }
                } label: {
                    Label("启动\(selectedMode.title)", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(transferMint)
                .foregroundStyle(Color(red: 0.025, green: 0.075, blue: 0.095))
                .disabled(selectedMode == .browser && selectedIDs.isEmpty)
            }
        }
    }

    /// 复制浏览器地址并短暂显示成功状态，重复点击会重新计时。
    private func copyBrowserURL(_ url: URL) {
        UIPasteboard.general.string = url.absoluteString
        let feedback = UINotificationFeedbackGenerator()
        feedback.prepare()
        feedback.notificationOccurred(.success)

        copyFeedbackResetTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedURL = url
        }
        copyFeedbackResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, copiedURL == url else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                copiedURL = nil
            }
        }
    }

    /// 清理复制提示和等待中的自动恢复任务。
    private func clearCopyFeedback() {
        copyFeedbackResetTask?.cancel()
        copyFeedbackResetTask = nil
        copiedURL = nil
    }

    private func transferCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: systemImage)
                .font(.title3.weight(.bold))
                .foregroundStyle(transferMint)
            content()
        }
        .font(.subheadline)
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.045, green: 0.13, blue: 0.155), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(.white.opacity(0.09), lineWidth: 1)
        }
    }

    private var transferMint: Color {
        Color(red: 0.36, green: 0.85, blue: 0.78)
    }
}

private struct TransferQRCodeView: View {
    let value: String

    var body: some View {
        if let image = makeImage() {
            Image(uiImage: image)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .accessibilityLabel("无线传输地址二维码")
        }
    }

    /// 使用系统 Core Image 生成无需第三方依赖的二维码。
    private func makeImage() -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
