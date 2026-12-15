import SwiftUI
import UIKit

struct DiagnosticLogView: View {
    @State private var entries: [DiagnosticLogEntry] = []
    @State private var fileSize: Int64 = 0
    @State private var isLoading = true
    @State private var isExporting = false
    @State private var isClearing = false
    @State private var isClearConfirmationPresented = false
    @State private var exportItem: DiagnosticExportItem?
    @State private var operationError: String?

    private let logger = DiagnosticLogger.shared
    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)
    private let quietMint = Color(red: 0.306, green: 0.878, blue: 0.776)

    var body: some View {
        List {
            Section("日志概况") {
                LabeledContent("当前文件大小", value: formattedFileSize)
                Text("日志只保存在 App 私有目录，只有主动分享时才会离开设备。日志不会自动删除，如不再需要请手动清空。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(quietSurface)

            Section("操作") {
                Button {
                    Task { await exportLog() }
                } label: {
                    if isExporting {
                        HStack {
                            ProgressView()
                            Text("正在准备分享…")
                        }
                    } else {
                        Label("分享完整日志", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(isExporting || isClearing)

                Button("清空诊断日志", role: .destructive) {
                    isClearConfirmationPresented = true
                }
                .disabled(isExporting || isClearing)
            }
            .listRowBackground(quietSurface)

            if let operationError {
                Section("操作失败") {
                    Label(operationError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                .listRowBackground(quietSurface)
            }

            Section {
                if isLoading {
                    ProgressView("正在读取日志…")
                } else if entries.isEmpty {
                    ContentUnavailableView(
                        "暂无诊断日志",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("发生可诊断事件后会显示在这里。")
                    )
                } else {
                    ForEach(entries.indices, id: \.self) { index in
                        NavigationLink {
                            DiagnosticLogDetailView(entry: entries[index])
                        } label: {
                            DiagnosticLogRow(entry: entries[index])
                        }
                        .accessibilityIdentifier("diagnostic-log-entry-\(index)")
                    }
                }
            } header: {
                Text("最近日志")
            } footer: {
                Text("最多显示最近 200 条，按时间倒序排列。")
            }
            .listRowBackground(quietSurface)
        }
        .scrollContentBackground(.hidden)
        .background(quietBg.ignoresSafeArea())
        .tint(quietMint)
        .preferredColorScheme(.dark)
        .navigationTitle("诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await reload() }
                } label: {
                    Label("刷新诊断日志", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading || isClearing)
            }
        }
        .task {
            await reload()
        }
        .refreshable {
            await reload()
        }
        .confirmationDialog(
            "清空诊断日志？",
            isPresented: $isClearConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("确认清空", role: .destructive) {
                Task { await clearLog() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("全部本地诊断日志将被删除，且无法恢复。")
        }
        .sheet(item: $exportItem) { item in
            DiagnosticShareSheet(url: item.url)
        }
    }

    private var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    /// 重新读取最近日志和当前文件大小。
    @MainActor
    private func reload() async {
        isLoading = true
        operationError = nil
        defer { isLoading = false }

        do {
            let recentEntries = try await logger.recentEntries(limit: 200)
            fileSize = try await logger.logFileSize()
            entries = Array(recentEntries.reversed())
        } catch {
            operationError = "读取日志失败：\(error.localizedDescription)"
        }
    }

    /// 创建完整日志快照后打开系统分享面板。
    @MainActor
    private func exportLog() async {
        isExporting = true
        operationError = nil
        defer { isExporting = false }

        do {
            exportItem = DiagnosticExportItem(url: try await logger.exportSnapshot())
        } catch {
            operationError = "准备分享失败：\(error.localizedDescription)"
        }
    }

    /// 清空持久日志，并立即刷新页面状态。
    @MainActor
    private func clearLog() async {
        isClearing = true
        operationError = nil
        defer { isClearing = false }

        do {
            try await logger.clear()
            await reload()
        } catch {
            operationError = "清空日志失败：\(error.localizedDescription)"
        }
    }
}

private struct DiagnosticLogRow: View {
    let entry: DiagnosticLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.message)
                    .font(.body.weight(.medium))
                Spacer()
                Text(entry.level.rawValue.uppercased())
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(entry.level.tintColor)
            }
            Text(entry.event.rawValue)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            HStack {
                Text(entry.category)
                Spacer()
                Text(entry.timestamp.formatted(.dateTime.month().day().hour().minute().second()))
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }
}

private struct DiagnosticLogDetailView: View {
    let entry: DiagnosticLogEntry
    private let quietBg = Color(red: 0.027, green: 0.051, blue: 0.071)
    private let quietSurface = Color(red: 0.055, green: 0.090, blue: 0.122)

    var body: some View {
        List {
            Section("事件") {
                DiagnosticLogValueRow(title: "说明", value: entry.message)
                DiagnosticLogValueRow(title: "级别", value: entry.level.rawValue)
                DiagnosticLogValueRow(title: "模块", value: entry.category)
                DiagnosticLogValueRow(title: "事件编号", value: entry.event.rawValue)
                DiagnosticLogValueRow(
                    title: "时间",
                    value: entry.timestamp.formatted(
                        .dateTime.year().month().day().hour().minute().second()
                    )
                )
                DiagnosticLogValueRow(title: "会话 ID", value: entry.sessionID.uuidString)
            }
            .listRowBackground(quietSurface)

            if entry.errorDomain != nil || entry.errorCode != nil {
                Section("错误") {
                    if let errorDomain = entry.errorDomain {
                        DiagnosticLogValueRow(title: "错误域", value: errorDomain)
                    }
                    if let errorCode = entry.errorCode {
                        DiagnosticLogValueRow(title: "错误码", value: String(errorCode))
                    }
                }
                .listRowBackground(quietSurface)
            }

            if !entry.context.isEmpty {
                Section("上下文") {
                    ForEach(entry.context.keys.sorted(), id: \.self) { key in
                        DiagnosticLogValueRow(title: key, value: entry.context[key] ?? "")
                    }
                }
                .listRowBackground(quietSurface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(quietBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .navigationTitle("日志详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(quietBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

private struct DiagnosticLogValueRow: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.monospaced())
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

private struct DiagnosticExportItem: Identifiable {
    let url: URL

    var id: URL { url }
}

/// 使用系统活动控制器分享刚生成的完整日志快照。
private struct DiagnosticShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private extension DiagnosticLogLevel {
    var tintColor: Color {
        switch self {
        case .info: return Color(red: 0.306, green: 0.878, blue: 0.776)
        case .warning: return Color(red: 0.961, green: 0.651, blue: 0.137)
        case .error: return Color(red: 1.0, green: 0.271, blue: 0.227)
        }
    }
}

#Preview {
    NavigationStack {
        DiagnosticLogView()
    }
}
