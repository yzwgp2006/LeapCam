import AVKit
import SwiftUI

struct PlaybackView: View {
    @EnvironmentObject private var appState: AppState
    @State private var isExporting = false
    @State private var exportMessage: String?
    @State private var player: AVPlayer

    let recording: RecordingMetadata
    private let permissionCoordinator = PermissionCoordinator()
    private let exporter = PhotoLibraryExporter()
    private let diagnosticLogger = DiagnosticLogger.shared

    /// 使用受控录像地址初始化播放器。
    init(recording: RecordingMetadata) {
        self.recording = recording
        _player = State(initialValue: AVPlayer())
    }

    var body: some View {
        VStack(spacing: 16) {
            VideoPlayer(player: player)
                .frame(minHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 8) {
                Text(recording.fileName)
                    .font(.headline)
                Text("\(recording.resolution) · \(recording.fps)fps · 预录制 \(formattedPreRecordDuration(recording.preRecordDuration))")
                    .foregroundStyle(.secondary)
                if let exportMessage {
                    Text(exportMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if photoLibraryExportState == .pendingConfirmation {
                    Text("导出状态待确认。为避免相册中出现重复视频，当前不会再次导出。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !recording.markers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("精彩标记")
                        .font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(recording.markers.enumerated()), id: \.element.id) { index, marker in
                                Button {
                                    seek(to: marker.offset)
                                } label: {
                                    Label("\(index + 1) · \(formattedVideoOffset(marker.offset))", systemImage: "bookmark.fill")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                Task { await exportToPhotoLibrary() }
            } label: {
                Label(exportButtonTitle, systemImage: exportButtonIcon)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isExporting || photoLibraryExportState != .notExported)

            Spacer()
        }
        .padding()
        .navigationTitle("播放")
        .onAppear {
            preparePlayer()
            InterfaceOrientationController.shared.allowPlaybackRotation()
        }
        .onDisappear {
            player.pause()
            InterfaceOrientationController.shared.lockToPortrait()
        }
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
        player.seek(to: CMTime(seconds: safeOffset, preferredTimescale: 600))
        player.play()
    }

    /// 格式化录像内的时间偏移。
    private func formattedVideoOffset(_ offset: TimeInterval) -> String {
        let seconds = max(0, Int(offset.rounded()))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
