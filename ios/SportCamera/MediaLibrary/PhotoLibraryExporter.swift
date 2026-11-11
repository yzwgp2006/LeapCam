import Foundation
import Photos

/// 导出器本身无共享可变状态，占位标识通过内部锁传递。
final class PhotoLibraryExporter: Sendable {
    private final class LocalIdentifierBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?

        /// 线程安全地保存相册占位资源标识。
        func set(_ value: String?) {
            lock.lock()
            self.value = value
            lock.unlock()
        }

        /// 线程安全地读取相册占位资源标识。
        func get() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// 导出视频并尽可能返回创建占位资源的 localIdentifier。
    func export(videoURL: URL) async throws -> String? {
        let identifierBox = LocalIdentifierBox()
        return try await withCheckedThrowingContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: videoURL, options: nil)
                identifierBox.set(request.placeholderForCreatedAsset?.localIdentifier)
            } completionHandler: { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if success {
                    continuation.resume(returning: identifierBox.get())
                } else {
                    continuation.resume(throwing: CocoaError(.fileWriteUnknown))
                }
            }
        }
    }
}
