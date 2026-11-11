import Foundation

enum PhotoLibraryExportState: String, Codable {
    case notExported
    case pendingConfirmation
    case exported
}

struct RecordingMarker: Identifiable, Codable, Equatable {
    let id: UUID
    let offset: TimeInterval
    let createdAt: Date
}

struct RecordingMetadata: Identifiable, Codable, Equatable {
    let id: UUID
    var fileName: String
    var fileURL: URL
    var thumbnailURL: URL?
    var createdAt: Date
    var duration: TimeInterval
    var fileSize: Int64
    var resolution: String
    var fps: Int
    var preRecordDuration: TimeInterval
    var cameraPosition: String
    var exportedToPhotoLibrary: Bool
    var photoLibraryLocalIdentifier: String?
    var photoLibraryExportState: PhotoLibraryExportState
    var markers: [RecordingMarker]

    private enum CodingKeys: String, CodingKey {
        case id
        case fileName
        case fileURL
        case thumbnailURL
        case createdAt
        case duration
        case fileSize
        case resolution
        case fps
        case preRecordDuration
        case cameraPosition
        case exportedToPhotoLibrary
        case photoLibraryLocalIdentifier
        case photoLibraryExportState
        case markers
    }

    /// 创建媒体记录并从旧布尔字段推导缺省相册导出状态。
    init(
        id: UUID,
        fileName: String,
        fileURL: URL,
        thumbnailURL: URL?,
        createdAt: Date,
        duration: TimeInterval,
        fileSize: Int64,
        resolution: String,
        fps: Int,
        preRecordDuration: TimeInterval,
        cameraPosition: String,
        exportedToPhotoLibrary: Bool,
        photoLibraryLocalIdentifier: String? = nil,
        photoLibraryExportState: PhotoLibraryExportState? = nil,
        markers: [RecordingMarker] = []
    ) {
        self.id = id
        self.fileName = fileName
        self.fileURL = fileURL
        self.thumbnailURL = thumbnailURL
        self.createdAt = createdAt
        self.duration = duration
        self.fileSize = fileSize
        self.resolution = resolution
        self.fps = fps
        self.preRecordDuration = preRecordDuration
        self.cameraPosition = cameraPosition
        self.exportedToPhotoLibrary = exportedToPhotoLibrary
        self.photoLibraryLocalIdentifier = photoLibraryLocalIdentifier
        self.photoLibraryExportState = photoLibraryExportState
            ?? (exportedToPhotoLibrary || photoLibraryLocalIdentifier != nil ? .exported : .notExported)
        self.markers = markers
    }

    /// 兼容读取升级前不包含录像标记的媒体记录。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileName = try container.decode(String.self, forKey: .fileName)
        fileURL = try container.decode(URL.self, forKey: .fileURL)
        thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        fileSize = try container.decode(Int64.self, forKey: .fileSize)
        resolution = try container.decode(String.self, forKey: .resolution)
        fps = try container.decode(Int.self, forKey: .fps)
        preRecordDuration = try container.decode(TimeInterval.self, forKey: .preRecordDuration)
        cameraPosition = try container.decode(String.self, forKey: .cameraPosition)
        exportedToPhotoLibrary = try container.decode(Bool.self, forKey: .exportedToPhotoLibrary)
        // 升级前记录没有系统相册资源标识，显式按 nil 兼容读取。
        photoLibraryLocalIdentifier = try container.decodeIfPresent(
            String.self,
            forKey: .photoLibraryLocalIdentifier
        )
        photoLibraryExportState = try container.decodeIfPresent(
            PhotoLibraryExportState.self,
            forKey: .photoLibraryExportState
        ) ?? (exportedToPhotoLibrary || photoLibraryLocalIdentifier != nil ? .exported : .notExported)
        markers = try container.decodeIfPresent([RecordingMarker].self, forKey: .markers) ?? []
        let outputDuration = duration.isFinite ? max(0, duration) : 0
        markers = markers
            .filter { $0.offset.isFinite }
            .map { marker in
                RecordingMarker(
                    id: marker.id,
                    offset: min(max(marker.offset, 0), outputDuration),
                    createdAt: marker.createdAt
                )
            }
            .sorted { $0.offset < $1.offset }
    }
}
