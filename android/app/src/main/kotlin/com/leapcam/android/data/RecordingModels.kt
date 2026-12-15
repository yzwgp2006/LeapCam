package com.leapcam.android.data

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

val LeapCamJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    explicitNulls = false
}

@Serializable
data class HighlightMarker(
    val id: String = UUID.randomUUID().toString(),
    val offset: Double,
    val createdAt: String = Instant.now().toString()
)

@Serializable
data class RecordingMetadata(
    val id: String = UUID.randomUUID().toString(),
    val fileName: String,
    val thumbnailFileName: String? = null,
    val createdAt: String = Instant.now().toString(),
    val duration: Double,
    val fileSize: Long,
    val resolution: String,
    val fps: Int,
    val preRecordDuration: Double = 0.0,
    val markers: List<HighlightMarker> = emptyList()
)

object FileSecurityPolicy {
    /**
     * 校验文件必须是受控根目录中的直接普通文件，拒绝路径穿越和符号链接逃逸。
     */
    fun validatedDirectChild(file: File, rootDir: File): File? {
        return try {
            val canonicalRoot = rootDir.canonicalFile
            val canonicalFile = file.canonicalFile
            if (canonicalFile.parentFile != canonicalRoot) return null
            if (!canonicalFile.exists() || !canonicalFile.isFile || !canonicalFile.canRead()) return null
            canonicalFile
        } catch (_: IOException) {
            null
        }
    }

    /**
     * 基于修改时间（秒）与文件大小生成强 ETag，与 iOS / 电脑端格式一致："<mtimeHex>-<sizeHex>"。
     */
    fun entityTag(file: File): String? {
        if (!file.exists() || !file.isFile) return null
        val mtimeSeconds = file.lastModified() / 1000L
        val size = file.length()
        return "\"${java.lang.Long.toHexString(mtimeSeconds)}-${java.lang.Long.toHexString(size)}\""
    }

    fun atomicWriteText(target: File, content: String) {
        target.parentFile?.mkdirs()
        val tmp = File(target.parentFile, "${target.name}.tmp.${UUID.randomUUID()}")
        try {
            tmp.writeText(content, Charsets.UTF_8)
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
        } catch (t: Throwable) {
            tmp.delete()
            throw t
        }
    }

    fun downloadFileName(
        id: String,
        createdAtIso: String,
        resolution: String,
        fps: Int,
        originalFileName: String
    ): String {
        val instant = runCatching { Instant.parse(createdAtIso) }.getOrElse { Instant.EPOCH }
        val stamp = DateTimeFormatter.ofPattern("yyyyMMdd_HHmmss", Locale.US)
            .withZone(ZoneOffset.UTC)
            .format(instant)
        val suffix = id.take(8).uppercase(Locale.US)
        val ext = originalFileName.substringAfterLast('.', "mp4").lowercase(Locale.US)
        return "SportCamera_${stamp}_${resolution}_${fps}fps_${suffix}.${ext}"
    }
}

/**
 * 私有媒体库仓储：原片存放在 rootDir/videos，缩略图存放在 rootDir/thumbnails，索引原子写入 metadata.json。
 */
class RecordingRepository(val rootDir: File) {
    val videoDirectory: File = File(rootDir, "videos")
    val thumbnailDirectory: File = File(rootDir, "thumbnails")
    private val metadataFile: File = File(rootDir, "metadata.json")
    private val lock = Any()

    init {
        videoDirectory.mkdirs()
        thumbnailDirectory.mkdirs()
    }

    @Serializable
    private data class MetadataEnvelope(
        val schemaVersion: Int = 1,
        val recordings: List<RecordingMetadata> = emptyList()
    )

    fun listRecordings(): List<RecordingMetadata> = synchronized(lock) {
        loadUnsafe().sortedWith(
            compareByDescending<RecordingMetadata> { it.createdAt }
                .thenBy { it.id }
        )
    }

    fun getRecording(id: String): RecordingMetadata? = synchronized(lock) {
        loadUnsafe().firstOrNull { it.id.equals(id, ignoreCase = true) }
    }

    fun saveRecording(metadata: RecordingMetadata): RecordingMetadata = synchronized(lock) {
        val validMarkers = metadata.markers
            .filter { it.offset.isFinite() && it.offset >= 0.0 && it.offset <= metadata.duration }
            .sortedBy { it.offset }
        val cleaned = metadata.copy(markers = validMarkers)
        val existing = loadUnsafe().filterNot { it.id.equals(cleaned.id, ignoreCase = true) }
        saveUnsafe(existing + cleaned)
        cleaned
    }

    fun deleteRecording(id: String): Boolean = synchronized(lock) {
        val current = loadUnsafe()
        val target = current.firstOrNull { it.id.equals(id, ignoreCase = true) } ?: return false
        FileSecurityPolicy.validatedDirectChild(File(videoDirectory, target.fileName), videoDirectory)?.delete()
        target.thumbnailFileName?.let { thumb ->
            FileSecurityPolicy.validatedDirectChild(File(thumbnailDirectory, thumb), thumbnailDirectory)?.delete()
        }
        saveUnsafe(current.filterNot { it.id.equals(id, ignoreCase = true) })
        true
    }

    fun videoFile(recording: RecordingMetadata): File? =
        FileSecurityPolicy.validatedDirectChild(File(videoDirectory, recording.fileName), videoDirectory)

    fun thumbnailFile(recording: RecordingMetadata): File? =
        recording.thumbnailFileName?.let {
            FileSecurityPolicy.validatedDirectChild(File(thumbnailDirectory, it), thumbnailDirectory)
        }

    fun unavailableReason(recording: RecordingMetadata, recoveringId: String? = null): String? {
        if (recoveringId != null && recording.id.equals(recoveringId, ignoreCase = true)) {
            return "录像等待恢复，暂不可发送"
        }
        if (!recording.duration.isFinite() || recording.duration <= 0.0) {
            return "录像尚未完成，暂不可发送"
        }
        val file = videoFile(recording) ?: return "源文件不可读取"
        if (file.length() <= 0L) return "源文件不可读取"
        if (file.length() != recording.fileSize) return "文件已变化，等待媒体信息更新"
        return null
    }

    private fun loadUnsafe(): List<RecordingMetadata> {
        if (!metadataFile.exists()) return emptyList()
        val text = metadataFile.readText(Charsets.UTF_8)
        if (text.isBlank()) return emptyList()
        return LeapCamJson.decodeFromString<MetadataEnvelope>(text).recordings
    }

    private fun saveUnsafe(recordings: List<RecordingMetadata>) {
        val encoded = LeapCamJson.encodeToString(MetadataEnvelope(recordings = recordings))
        FileSecurityPolicy.atomicWriteText(metadataFile, encoded)
    }
}
