package com.leapcam.android.transfer

import com.leapcam.android.data.FileSecurityPolicy
import com.leapcam.android.data.LeapCamJson
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.data.RecordingRepository
import kotlinx.serialization.Serializable
import java.io.File
import java.net.URI
import java.time.Instant

enum class WirelessTransferMode(val wireValue: String, val title: String) {
    BROWSER("browser", "浏览器传输"),
    DESKTOP("desktop", "电脑接收端")
}

@Serializable
data class WirelessTransferMarker(
    val id: String,
    val offset: Double,
    val createdAt: String
)

@Serializable
data class WirelessTransferVideoPayload(
    val id: String,
    val fileName: String,
    val createdAt: String,
    val duration: Double,
    val fileSize: Long,
    val resolution: String,
    val fps: Int,
    val preRecordDuration: Double,
    val markers: List<WirelessTransferMarker>,
    val etag: String,
    val thumbnailPath: String? = null,
    val downloadPath: String
)

data class WirelessTransferVideo(
    val id: String,
    val file: File,
    val thumbnailFile: File?,
    val downloadFileName: String,
    val payload: WirelessTransferVideoPayload
) {
    companion object {
        fun makeCatalog(
            recordings: List<RecordingMetadata>,
            repository: RecordingRepository,
            recoveringId: String? = null
        ): List<WirelessTransferVideo> {
            return recordings.mapNotNull { rec ->
                if (repository.unavailableReason(rec, recoveringId) != null) return@mapNotNull null
                val file = repository.videoFile(rec) ?: return@mapNotNull null
                val etag = FileSecurityPolicy.entityTag(file) ?: return@mapNotNull null
                val thumb = repository.thumbnailFile(rec)
                val downloadName = FileSecurityPolicy.downloadFileName(
                    id = rec.id,
                    createdAtIso = rec.createdAt,
                    resolution = rec.resolution,
                    fps = rec.fps,
                    originalFileName = rec.fileName
                )
                val validMarkers = rec.markers
                    .filter { it.offset.isFinite() && it.offset >= 0.0 && it.offset <= rec.duration }
                    .map { WirelessTransferMarker(id = it.id, offset = it.offset, createdAt = it.createdAt) }
                WirelessTransferVideo(
                    id = rec.id,
                    file = file,
                    thumbnailFile = thumb,
                    downloadFileName = downloadName,
                    payload = WirelessTransferVideoPayload(
                        id = rec.id,
                        fileName = downloadName,
                        createdAt = rec.createdAt,
                        duration = rec.duration,
                        fileSize = rec.fileSize,
                        resolution = rec.resolution,
                        fps = rec.fps,
                        preRecordDuration = rec.preRecordDuration,
                        markers = validMarkers,
                        etag = etag,
                        thumbnailPath = thumb?.let { "/api/v2/videos/${rec.id}/thumbnail" },
                        downloadPath = "/api/v2/videos/${rec.id}/file"
                    )
                )
            }
        }
    }
}

@Serializable
data class WirelessTransferHealthPayload(
    val status: String = "ok",
    val apiVersion: Int = 2,
    val deviceId: String,
    val deviceName: String,
    val platform: String = "android"
)

@Serializable
data class WirelessTransferSessionPayload(
    val apiVersion: Int = 2,
    val deviceName: String,
    val mode: String,
    val videos: List<WirelessTransferVideoPayload>
)

@Serializable
data class WirelessTransferPairingRequest(
    val requestId: String,
    val deviceId: String,
    val name: String,
    val platform: String,
    val token: String? = null
)

@Serializable
data class WirelessTransferPairingStatus(
    val state: String, // "pending" | "approved" | "denied"
    val token: String? = null,
    val message: String
)

@Serializable
data class WirelessTransferTrustedComputer(
    val id: String,
    val name: String,
    val platform: String,
    val token: String,
    val approvedAt: String
)

data class WirelessTransferPairingDisplay(
    val id: String,
    val deviceId: String,
    val name: String,
    val platform: String
)

@Serializable
data class WirelessTransferQueueItem(
    val video: WirelessTransferVideoPayload,
    val state: String = "pending", // "pending" | "downloading" | "completed" | "failed"
    val transferred: Long = 0L,
    val sequence: Long = 0L,
    val message: String? = null
)

@Serializable
data class WirelessTransferQueue(
    val queueId: String,
    val deviceId: String,
    val receiverId: String,
    val createdAt: String,
    val state: String = "ready", // "ready" | "receiving" | "interrupted" | "completed" | "cancelled"
    val attemptId: String? = null,
    val claimRequestId: String? = null,
    val items: List<WirelessTransferQueueItem>
) {
    val isActive: Boolean
        get() = state != "completed" && state != "cancelled"

    val title: String
        get() = when (state) {
            "ready" -> "等待电脑确认接收"
            "receiving" -> "电脑正在接收"
            "interrupted" -> "接收中断，可继续"
            "completed" -> "电脑已接收完成"
            "cancelled" -> "本次发送已取消"
            else -> "传输中"
        }
}

@Serializable
data class WirelessTransferClaimRequest(
    val requestId: String
)

@Serializable
data class WirelessTransferProgress(
    val attemptId: String,
    val sequence: Long,
    val state: String, // "downloading" | "completed" | "failed"
    val transferred: Long,
    val message: String? = null
)

@Serializable
data class WirelessTransferReceivedReceipt(
    val etag: String,
    val reused: Boolean = false
)

@Serializable
data class WirelessTransferAck(
    val ok: Boolean = true
)

class WirelessTransferException(
    val status: Int,
    override val message: String
) : Exception(message)

@Serializable
data class DesktopPairingQRPayload(
    val schema: String,
    val endpoint: String,
    val code: String,
    val receiverId: String,
    val receiverName: String,
    val platform: String,
    val expiresAtMs: Long
) {
    companion object {
        fun parse(raw: String, nowMs: Long = Instant.now().toEpochMilli()): DesktopPairingQRPayload {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) {
                throw WirelessTransferException(400, "二维码内容无法识别")
            }
            val decoded = try {
                LeapCamJson.decodeFromString<DesktopPairingQRPayload>(trimmed)
            } catch (_: Throwable) {
                throw WirelessTransferException(400, "请扫描 LeapCam Studio 电脑端显示的配对二维码")
            }
            val uri = runCatching { URI(decoded.endpoint) }.getOrNull()
            if (decoded.schema != "leapcam-pair-v2" ||
                decoded.code.isBlank() ||
                decoded.receiverId.isBlank() ||
                uri == null ||
                uri.scheme != "http" ||
                uri.host.isNullOrBlank() ||
                uri.path != "/api/v2/desktop/handshake"
            ) {
                throw WirelessTransferException(400, "二维码格式无效或版本不匹配，请同步升级双端")
            }
            if (nowMs > decoded.expiresAtMs) {
                throw WirelessTransferException(410, "电脑二维码已过期，请在电脑端刷新二维码后重扫")
            }
            return decoded
        }
    }
}

@Serializable
data class DesktopHandshakeRequest(
    val code: String,
    val phoneDeviceId: String,
    val phoneName: String,
    val phonePlatform: String = "android",
    val phoneBaseUrl: String,
    val token: String,
    val queueId: String? = null
)

@Serializable
data class DesktopHandshakeResponse(
    val accepted: Boolean,
    val receiverId: String,
    val receiverName: String,
    val collectionName: String? = null,
    val folderRelPath: String? = null,
    val autoStarted: Boolean = false,
    val message: String = ""
)

@Serializable
data class WirelessTransferHistoryEntry(
    val etag: String,
    val transferredAt: String,
    val reused: Boolean = false
)
