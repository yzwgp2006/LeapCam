import SwiftUI
import UIKit

struct MediaLibraryView: View {
    @EnvironmentObject private var appState: AppState
    @State private var deleteErrorMessage: String?
    @State private var isSelectingForTransfer = false
    @State private var selectedRecordingIDs: Set<UUID> = []
    @State private var transferSelectedIDs: Set<UUID> = []
    @State private var initialTransferMode: WirelessTransferMode = .browser
    @State private var isTransferPresented = false

    var body: some View {
        NavigationStack {
            Group {
                if appState.recordingRepository.recordings.isEmpty {
                    ContentUnavailableView("暂无视频", systemImage: "film", description: Text("完成录制后，视频会先保存到 App 内媒体库。"))
                } else {
                    List {
                        ForEach(appState.recordingRepository.recordings) { recording in
                            if isSelectingForTransfer {
                                Button {
                                    toggleTransferSelection(recording.id)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: selectedRecordingIDs.contains(recording.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundStyle(selectedRecordingIDs.contains(recording.id) ? transferMint : .secondary)
                                        RecordingRow(recording: recording)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                NavigationLink {
                                    PlaybackView(recording: recording)
                                } label: {
                                    RecordingRow(recording: recording)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        do {
                                            try appState.recordingRepository.delete(recording)
                                        } catch {
                                            deleteErrorMessage = error.localizedDescription
                                        }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("资源库")
            .task {
                await appState.recordingRepository.generateMissingThumbnails()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isSelectingForTransfer {
                        Button {
                            transferSelectedIDs = []
                            initialTransferMode = .desktop
                            isTransferPresented = true
                        } label: {
                            Label("电脑接收端", systemImage: "desktopcomputer.and.arrow.down")
                        }
                    }

                    Button(isSelectingForTransfer ? "取消" : "选择") {
                        isSelectingForTransfer.toggle()
                        if !isSelectingForTransfer {
                            selectedRecordingIDs.removeAll()
                        }
                    }
                    .disabled(appState.recordingRepository.recordings.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelectingForTransfer {
                    Button {
                        transferSelectedIDs = selectedRecordingIDs
                        initialTransferMode = .browser
                        isTransferPresented = true
                        isSelectingForTransfer = false
                    } label: {
                        Label(
                            selectedRecordingIDs.isEmpty
                                ? "请选择需要传输的视频"
                                : "无线传输 \(selectedRecordingIDs.count) 个视频",
                            systemImage: "wifi"
                        )
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(transferMint)
                    .foregroundStyle(Color(red: 0.025, green: 0.075, blue: 0.095))
                    .disabled(selectedRecordingIDs.isEmpty)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                }
            }
            .navigationDestination(isPresented: $isTransferPresented) {
                WirelessTransferView(
                    coordinator: appState.wirelessTransferCoordinator,
                    selectedIDs: transferSelectedIDs,
                    repository: appState.recordingRepository,
                    initialMode: initialTransferMode
                )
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

    private var transferMint: Color {
        Color(red: 0.36, green: 0.85, blue: 0.78)
    }

    /// 切换指定媒体是否包含在本次浏览器传输范围内。
    private func toggleTransferSelection(_ id: UUID) {
        if selectedRecordingIDs.contains(id) {
            selectedRecordingIDs.remove(id)
        } else {
            selectedRecordingIDs.insert(id)
        }
    }
}

private struct RecordingRow: View {
    let recording: RecordingMetadata

    var body: some View {
        HStack(spacing: 12) {
            RecordingThumbnailView(url: recording.thumbnailURL)

            VStack(alignment: .leading, spacing: 4) {
                Text(recordingTitle(for: recording.createdAt))
                    .font(.headline)
                Text("\(recording.resolution) · \(recording.fps)fps · 时长 \(formattedVideoDuration(recording.duration)) · 预录制 \(formattedPreRecordDuration(recording.preRecordDuration))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(ByteCountFormatter.string(fromByteCount: recording.fileSize, countStyle: .file))
                    if !recording.markers.isEmpty {
                        Label("\(recording.markers.count)", systemImage: "bookmark.fill")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

private struct RecordingThumbnailView: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "video.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: 88, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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

/// 格式化预录制时长用于列表展示。
private func formattedPreRecordDuration(_ duration: TimeInterval) -> String {
    let seconds = Int(duration)
    if seconds >= 60 {
        return "\(seconds / 60)分钟"
    }
    return "\(seconds)s"
}

/// 格式化视频总时长用于列表展示。
private func formattedVideoDuration(_ duration: TimeInterval) -> String {
    let seconds = max(0, Int(duration.rounded()))
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    let remainingSeconds = seconds % 60
    if hours > 0 {
        return String(format: "%02d:%02d:%02d", hours, minutes, remainingSeconds)
    }
    return String(format: "%02d:%02d", minutes, remainingSeconds)
}

/// 格式化录像创建时间作为列表标题。
private func recordingTitle(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy年M月d日 HH:mm:ss"
    return formatter.string(from: date)
}

#Preview {
    MediaLibraryView()
        .environmentObject(AppState())
}
