package com.leapcam.android.camera

import android.content.Context
import android.os.StatFs
import java.io.File
import kotlin.math.ceil
import kotlin.math.roundToLong

enum class VideoResolution(val label: String, val estimatedBytesPerSecAt60Fps: Long) {
    FHD_1080P("1080p", 2_500_000L), // ~20 Mbps
    UHD_4K("4K", 6_250_000L);       // ~50 Mbps

    fun estimatedBytesPerSec(fps: Int): Long {
        return if (fps <= 30) (estimatedBytesPerSecAt60Fps * 65L) / 100L else estimatedBytesPerSecAt60Fps
    }
}

enum class LensPreset(val label: String, val targetZoom: Float) {
    ULTRA_WIDE("0.5×", 0.5f),
    WIDE("1×", 1.0f),
    TELE("2×", 2.0f)
}

data class CameraSettings(
    val resolution: VideoResolution = VideoResolution.FHD_1080P,
    val fps: Int = 60,
    val preRecordSeconds: Int = 30,
    val lensPreset: LensPreset = LensPreset.WIDE,
    val showGrid: Boolean = true
)

class CameraSettingsStore(context: Context) {
    private val prefs = context.getSharedPreferences("leapcam_camera_settings", Context.MODE_PRIVATE)

    fun load(): CameraSettings {
        val resName = prefs.getString("resolution", VideoResolution.FHD_1080P.name)
        val resolution = VideoResolution.entries.firstOrNull { it.name == resName } ?: VideoResolution.FHD_1080P
        val fps = if (prefs.getInt("fps", 60) == 30) 30 else 60
        val preRec = prefs.getInt("pre_record_seconds", 30).coerceIn(0, 120)
        val lensName = prefs.getString("lens_preset", LensPreset.WIDE.name)
        val lens = LensPreset.entries.firstOrNull { it.name == lensName } ?: LensPreset.WIDE
        val showGrid = prefs.getBoolean("show_grid", true)
        return CameraSettings(
            resolution = resolution,
            fps = fps,
            preRecordSeconds = preRec,
            lensPreset = lens,
            showGrid = showGrid
        )
    }

    fun save(settings: CameraSettings) {
        prefs.edit()
            .putString("resolution", settings.resolution.name)
            .putInt("fps", settings.fps)
            .putInt("pre_record_seconds", settings.preRecordSeconds)
            .putString("lens_preset", settings.lensPreset.name)
            .putBoolean("show_grid", settings.showGrid)
            .apply()
    }
}

/**
 * 剩余可录时长 EMA 平滑估算器（与 iOS StorageMonitor 逻辑一致，避免省电/相机页时长抖动）。
 */
class StorageEstimator(private val alpha: Double = 0.2) {
    private var smoothedSeconds: Double? = null

    fun estimateAvailableBytes(dir: File): Long {
        return runCatching {
            val stat = StatFs(dir.absolutePath)
            stat.availableBytes
        }.getOrElse { 0L }
    }

    fun updateRemainingSeconds(
        availableBytes: Long,
        resolution: VideoResolution,
        fps: Int,
        safetyReserveBytes: Long = 512L * 1024L * 1024L
    ): Long {
        val usable = (availableBytes - safetyReserveBytes).coerceAtLeast(0L)
        val bytesPerSec = resolution.estimatedBytesPerSec(fps).coerceAtLeast(1L)
        val rawSec = usable.toDouble() / bytesPerSec.toDouble()
        val prev = smoothedSeconds
        val next = if (prev == null) rawSec else prev * (1.0 - alpha) + rawSec * alpha
        smoothedSeconds = next
        return next.roundToLong().coerceAtLeast(0L)
    }

    companion object {
        fun formatRemainingChinese(totalSeconds: Long): String {
            if (totalSeconds < 60L) return "约可录 <1m"
            val totalMinutes = totalSeconds / 60L
            val hours = totalMinutes / 60L
            val mins = totalMinutes % 60L
            return when {
                hours >= 100L -> "约可录 99h+"
                hours > 0L -> "约可录 ${hours}h ${mins}m"
                else -> "约可录 ${mins}m"
            }
        }
    }
}

/**
 * 环形分段回溯缓冲纯逻辑规划器：决定保留段数、过期裁剪与精彩标记绝对偏移计算。
 */
object RollbackRingPlanner {
    const val SEGMENT_DURATION_SECONDS: Int = 5

    data class BufferedSegment(
        val file: File,
        val durationSeconds: Double,
        val createdAtMs: Long
    )

    fun maxSegmentCount(preRecordSeconds: Int): Int {
        if (preRecordSeconds <= 0) return 0
        return ceil(preRecordSeconds.toDouble() / SEGMENT_DURATION_SECONDS.toDouble()).toInt() + 1
    }

    /**
     * 裁剪超出回溯时长上限的最早分段，返回 (保留列表, 待删除列表)。
     */
    fun prune(
        segments: List<BufferedSegment>,
        preRecordSeconds: Int
    ): Pair<List<BufferedSegment>, List<BufferedSegment>> {
        val limit = maxSegmentCount(preRecordSeconds)
        if (limit <= 0) return emptyList<BufferedSegment>() to segments
        if (segments.size <= limit) return segments to emptyList()
        val dropCount = segments.size - limit
        return segments.drop(dropCount) to segments.take(dropCount)
    }

    /**
     * 计算当前时刻打下的精彩标记在最终拼接视频（预录缓冲 + 正式录制）中的时间轴秒数。
     */
    fun computeMarkerOffset(preRecordBufferedSeconds: Double, activeElapsedSeconds: Double): Double {
        return (preRecordBufferedSeconds.coerceAtLeast(0.0) + activeElapsedSeconds.coerceAtLeast(0.0))
    }

    fun clampZoom(targetZoom: Float, minZoom: Float, maxZoom: Float): Float {
        return targetZoom.coerceIn(minZoom, maxZoom)
    }
}
