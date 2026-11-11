import Foundation

final class SegmentStore {
    private let fileManager: FileManager
    private var segments: [RecordingSegment] = []
    private var protectedSegmentIDs = Set<UUID>()
    private var segmentFileSizes: [UUID: Int64] = [:]

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func add(_ segment: RecordingSegment) {
        segments.append(segment)
        let values = try? segment.url.resourceValues(forKeys: [.fileSizeKey])
        segmentFileSizes[segment.id] = Int64(values?.fileSize ?? 0)
    }

    func protect(_ segmentList: [RecordingSegment]) {
        protectedSegmentIDs.formUnion(segmentList.map(\.id))
    }

    func segments(inLast duration: TimeInterval, now: Date = Date()) -> [RecordingSegment] {
        segments.filter { now.timeIntervalSince($0.endedAt) <= duration }
    }

    func allSegments() -> [RecordingSegment] {
        segments
    }

    /// 返回已受恢复清单保护且完整落盘的片段。
    func allProtectedSegments() -> [RecordingSegment] {
        segments.filter { protectedSegmentIDs.contains($0.id) }
    }

    /// 返回当前是否仍有正式录像保护的分段。
    var hasProtectedSegments: Bool {
        !protectedSegmentIDs.isEmpty
    }

    /// 返回当前预录制窗口内已完整落盘的时长和文件大小。
    func statistics(inLast duration: TimeInterval, now: Date = Date()) -> (duration: TimeInterval, bytes: Int64) {
        let activeSegments = segments(inLast: duration, now: now)
        return (
            activeSegments.reduce(0) { $0 + $1.duration },
            activeSegments.reduce(0) { $0 + (segmentFileSizes[$1.id] ?? 0) }
        )
    }

    func removeExpired(olderThan duration: TimeInterval, now: Date = Date()) {
        let expiredSegments = segments.filter { segment in
            now.timeIntervalSince(segment.endedAt) > duration && !protectedSegmentIDs.contains(segment.id)
        }

        for segment in expiredSegments {
            try? fileManager.removeItem(at: segment.url)
            segmentFileSizes.removeValue(forKey: segment.id)
        }

        segments.removeAll { segment in
            expiredSegments.contains(segment)
        }
    }

    func removeAllUnprotected() {
        let removableSegments = segments.filter { !protectedSegmentIDs.contains($0.id) }

        for segment in removableSegments {
            try? fileManager.removeItem(at: segment.url)
            segmentFileSizes.removeValue(forKey: segment.id)
        }

        segments.removeAll { segment in
            removableSegments.contains(segment)
        }
    }

    func clear() {
        for segment in segments {
            try? fileManager.removeItem(at: segment.url)
        }

        segments.removeAll()
        protectedSegmentIDs.removeAll()
        segmentFileSizes.removeAll()
    }
}
