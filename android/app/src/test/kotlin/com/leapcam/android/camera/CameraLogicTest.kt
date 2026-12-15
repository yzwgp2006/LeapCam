package com.leapcam.android.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class CameraLogicTest {

    @Test
    fun rollbackRingPrunesOldestSegmentsBeyondWindow() {
        assertEquals(0, RollbackRingPlanner.maxSegmentCount(0))
        assertEquals(7, RollbackRingPlanner.maxSegmentCount(30)) // ceil(30/5) + 1

        val segs = (1..9).map { idx ->
            RollbackRingPlanner.BufferedSegment(
                file = File("seg_$idx.mp4"),
                durationSeconds = 5.0,
                createdAtMs = idx * 5000L
            )
        }
        val (keep, drop) = RollbackRingPlanner.prune(segs, preRecordSeconds = 30)
        assertEquals(7, keep.size)
        assertEquals(listOf("seg_1.mp4", "seg_2.mp4"), drop.map { it.file.name })
        assertEquals("seg_3.mp4", keep.first().file.name)
        assertEquals("seg_9.mp4", keep.last().file.name)
    }

    @Test
    fun computesMarkerOffsetAndClampsZoom() {
        assertEquals(42.5, RollbackRingPlanner.computeMarkerOffset(30.0, 12.5), 0.001)
        assertEquals(0.0, RollbackRingPlanner.computeMarkerOffset(-5.0, -1.0), 0.001)
        assertEquals(0.6f, RollbackRingPlanner.clampZoom(0.5f, 0.6f, 8.0f), 0.001f)
        assertEquals(2.0f, RollbackRingPlanner.clampZoom(2.0f, 0.5f, 8.0f), 0.001f)
    }

    @Test
    fun storageEstimatorSmoothsWithEmaAndFormatsChinese() {
        val estimator = StorageEstimator(alpha = 0.2)
        val first = estimator.updateRemainingSeconds(
            availableBytes = 20L * 1024 * 1024 * 1024,
            resolution = VideoResolution.FHD_1080P,
            fps = 60
        )
        // 即使瞬间波动，EMA 也不应剧烈跳变
        val second = estimator.updateRemainingSeconds(
            availableBytes = 10L * 1024 * 1024 * 1024,
            resolution = VideoResolution.FHD_1080P,
            fps = 60
        )
        assertTrue(second < first && second > first * 0.8)

        assertEquals("约可录 <1m", StorageEstimator.formatRemainingChinese(30))
        assertEquals("约可录 45m", StorageEstimator.formatRemainingChinese(45 * 60))
        assertEquals("约可录 2h 18m", StorageEstimator.formatRemainingChinese((2 * 60 + 18) * 60))
        assertEquals("约可录 99h+", StorageEstimator.formatRemainingChinese(120 * 3600))
    }
}
