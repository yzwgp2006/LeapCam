import AVKit
import SwiftUI

/// 默认全屏沉浸式视频播放器：打开即全屏自动播放，支持横竖屏切换、精彩标记跳转，并将导出/文件详情收纳到右上角半屏面板。
struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    @State private var isExporting = false
    @State private var exportMessage: String?
    @State private var isInfoSheetPresented = false
    @State private var player: AVPlayer
    @Binding private var isSelected: Bool

    let recording: RecordingMetadata
    let selectionUnavailableReason: String?
    let onSelectForSend: (() -> Void)?
    private let permissionCoordinator = PermissionCoordinator()
    private let exporter = PhotoLibraryExporter()
    private let diagnosticLogger = DiagnosticLogger.shared

    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)
    private let quietSurface2 = Color(red: 0.082, green: 0.133, blue: 0.176)
    private let quietMint = Color(red: 0.306, green: 0.878, blue: 0.776)
    private let quietMintInk = Color(red: 0.020, green: 0.125, blue: 0.110)
    private let quietAmber = Color(red: 0.961, green: 0.651, blue: 0.137)

    /// 使用受控录像地址初始化播放器。
    init(
        recording: RecordingMetadata,
        isSelected: Binding<Bool>,
        selectionUnavailableReason: String?,
        onSelectForSend: (() -> Void)? = nil
    ) {
        self.recording = recording
        self.selectionUnavailableReason = selectionUnavailableReason
        self.onSelectForSend = onSelectForSend
        _isSelected = isSelected
        _player = State(initialValue: AVPlayer())
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部极简控制栏：左上返回，中间画质/大小，右上信息与导出
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭全屏播放")

                Spacer(minLength: 4)

                VStack(spacing: 1) {
                    Text(recording.createdAt.formatted(.dateTime.month().day().hour().minute().second()))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(recording.resolution) · \(recording.fps)fps · \(ByteCountFormatter.string(fromByteCount: recording.fileSize, countStyle: .file))")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.64))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    isInfoSheetPresented = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("视频详情与导出")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black)

            // 主体全屏播放器：占满剩余全部视口，支持自由旋转横屏全屏观看
            VideoPlayer(player: player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)

            // 含精彩标记时在底部提供紧凑的精准跳转条
            if !recording.markers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(recording.markers.enumerated()), id: \.element.id) { index, marker in
                            Button {
                                seek(to: marker.offset)
                            } label: {
                                Label("#\(index + 1) · \(formattedVideoOffset(marker.offset))", systemImage: "bookmark.fill")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(quietAmber)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(quietAmber.opacity(0.16), in: Capsule())
                                    .overlay {
                                        Capsule().stroke(quietAmber.opacity(0.42), lineWidth: 1)
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(Color.black)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $isInfoSheetPresented) {
            infoAndExportSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            preparePlayer()
            player.play()
            InterfaceOrientationController.shared.allowPlaybackRotation()
        }
        .onDisappear {
            player.pause()
            InterfaceOrientationController.shared.lockToPortrait()
        }
    }

    /// 右上角弹出的静速深色详情面板：支持一键发往电脑、导出到系统相册与查看文件元信息。
    private var infoAndExportSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(recording.createdAt.formatted(.dateTime.year().month().day().hour().minute().second()))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("时长 \(formattedVideoOffset(recording.duration)) · 预录制 \(formattedPreRecordDuration(recording.preRecordDuration)) · \(recording.markers.count) 个精彩标记")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let selectionUnavailableReason {
                            Text(selectionUnavailableReason)
                                .font(.footnote)
                                .foregroundStyle(quietAmber)
                        }
                        if let exportMessage {
                            Text(exportMessage)
                                .font(.footnote)
                                .foregroundStyle(quietMint)
                        } else if photoLibraryExportState == .pendingConfirmation {
                            Text("导出状态待确认。为避免相册中出现重复视频，当前不会再次导出。")
                                .font(.footnote)
                                .foregroundStyle(quietAmber)
                        }
                    }
                    .padding(.horizontal, 4)

                    VStack(spacing: 10) {
                        Button {
                            if let onSelectForSend {
                                isInfoSheetPresented = false
                                onSelectForSend()
                            } else {
                                isSelected.toggle()
                            }
                        } label: {
                            Label(
                                onSelectForSend != nil
                                    ? "选择此视频发往电脑"
                                    : (isSelected ? "已加入待传选择 · 点击取消" : "选择这段视频"),
                                systemImage: "paperplane.fill"
                            )
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(quietMintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(quietMint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(selectionUnavailableReason != nil)
                        .opacity(selectionUnavailableReason != nil ? 0.42 : 1)

                        Button {
                            Task { await exportToPhotoLibrary() }
                        } label: {
                            Label(exportButtonTitle, systemImage: exportButtonIcon)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(quietSurface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(.white.opacity(0.14), lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(isExporting || photoLibraryExportState != .notExported || selectionUnavailableReason != nil)
                        .opacity((isExporting || photoLibraryExportState != .notExported || selectionUnavailableReason != nil) ? 0.45 : 1)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("文件信息")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.65))
                        Text(recording.fileName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                        Text("\(recording.resolution) · \(recording.fps)fps · \(ByteCountFormatter.string(fromByteCount: recording.fileSize, countStyle: .file))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(recording.fileURL.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.48))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(quietSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(.white.opacity(0.08), lineWidth: 1)
                    }
                }
                .padding(16)
            }
            .background(quietBg.ignoresSafeArea())
            .navigationTitle("视频信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { isInfoSheetPresented = false }
                        .foregroundStyle(quietMint)
                }
            }
            .toolbarBackground(quietBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }

    /// 切换到影音播放会话后再加载视频，避免沿用相机录音会话导致播放失败。
    private func preparePlayer() {
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playback, mode: .moviePlayback)
        try? audioSession.setActive(true)
        if player.currentItem == nil {
            player.replaceCurrentItem(with: AVPlayerItem(url: recording.fileURL))
        }
    }

    /// 按“先提交待确认状态、再写系统相册”的顺序执行幂等导出。
    private func exportToPhotoLibrary() async {
        guard photoLibraryExportState == .notExported else { return }
        isExporting = true
        defer { isExporting = false }

        var operation = "requestPhotoLibraryPermission"
        do {
            try await permissionCoordinator.requestPhotoLibraryAddOnly()
            operation = "beginPhotoLibraryExport"
            guard try appState.recordingRepository.beginPhotoLibraryExport(recording) else { return }
            let localIdentifier: String?
            do {
                localIdentifier = try await exporter.export(videoURL: recording.fileURL)
            } catch {
                diagnosticLogger.record(
                    .mediaExportFailed,
                    error: error,
                    context: [
                        "operation": "exportToPhotoLibrary",
                        "recordingID": recording.id.uuidString,
                        "fileName": recording.fileName
                    ]
                )
                try? appState.recordingRepository.cancelPhotoLibraryExport(recording)
                exportMessage = error.localizedDescription
                return
            }
            operation = "markPhotoLibraryExported"
            try appState.recordingRepository.markExported(
                recording,
                localIdentifier: localIdentifier
            )
            exportMessage = "已导出到系统相册。"
        } catch {
            if operation == "requestPhotoLibraryPermission" {
                diagnosticLogger.record(
                    .mediaExportFailed,
                    error: error,
                    context: [
                        "operation": operation,
                        "recordingID": recording.id.uuidString,
                        "fileName": recording.fileName,
                        "reasonCode": "photoLibraryPermission"
                    ]
                )
            }
            if photoLibraryExportState == .pendingConfirmation {
                exportMessage = "导出状态待确认。为避免在系统相册中重复创建视频，当前不会再次导出。"
            } else {
                exportMessage = error.localizedDescription
            }
        }
    }

    private var currentRecording: RecordingMetadata {
        appState.recordingRepository.recordings
            .first { $0.id == recording.id } ?? recording
    }

    private var photoLibraryExportState: PhotoLibraryExportState {
        currentRecording.photoLibraryExportState
    }

    private var exportButtonTitle: String {
        if photoLibraryExportState == .exported { return "已导出到系统相册" }
        if photoLibraryExportState == .pendingConfirmation { return "导出状态待确认" }
        return isExporting ? "正在导出" : "导出到系统相册"
    }

    private var exportButtonIcon: String {
        switch photoLibraryExportState {
        case .notExported:
            return "square.and.arrow.up"
        case .pendingConfirmation:
            return "questionmark.circle"
        case .exported:
            return "checkmark.circle.fill"
        }
    }

    /// 格式化预录制时长用于详情展示。
    private func formattedPreRecordDuration(_ duration: TimeInterval) -> String {
        let seconds = Int(duration)
        if seconds >= 60 {
            return "\(seconds / 60)分钟"
        }
        return "\(seconds)s"
    }

    /// 跳转到经过边界校验的录像标记位置。
    private func seek(to offset: TimeInterval) {
        let safeOffset = min(max(offset, 0), recording.duration)
        // 人工标记必须定位到媒体时间点，默认无限容差可能退回很远的关键帧。
        player.seek(to: CMTime(seconds: safeOffset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    /// 格式化录像内的时间偏移。
    private func formattedVideoOffset(_ offset: TimeInterval) -> String {
        let seconds = max(0, Int(offset.rounded()))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
