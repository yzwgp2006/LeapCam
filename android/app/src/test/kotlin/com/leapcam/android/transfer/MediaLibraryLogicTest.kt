package com.leapcam.android.transfer

import com.leapcam.android.data.RecordingMetadata
import org.junit.Assert.assertEquals
import org.junit.Test
import java.time.ZoneOffset

class MediaLibraryLogicTest {

    @Test
    fun groupsRecordingsByLocalDateDescending() {
        val r1 = RecordingMetadata(
            id = "a", fileName = "a.mp4", createdAt = "2026-12-14T10:00:00Z",
            duration = 20.0, fileSize = 1000, resolution = "1080p", fps = 60
        )
        val r2 = RecordingMetadata(
            id = "b", fileName = "b.mp4", createdAt = "2026-12-14T15:00:00Z",
            duration = 30.0, fileSize = 2000, resolution = "4K", fps = 60
        )
        val r3 = RecordingMetadata(
            id = "c", fileName = "c.mp4", createdAt = "2026-12-13T09:00:00Z",
            duration = 40.0, fileSize = 3000, resolution = "1080p", fps = 30
        )

        val groups = MediaLibraryLogic.groupByLocalDate(listOf(r1, r2, r3), ZoneOffset.UTC)
        assertEquals(2, groups.size)
        assertEquals(listOf("b", "a"), groups[0].recordings.map { it.id })
        assertEquals(listOf("c"), groups[1].recordings.map { it.id })
    }

    @Test
    fun partitionsUnsentAndAlreadyTransferredSelectionByEtag() {
        val r1 = RecordingMetadata(
            id = "v1", fileName = "v1.mp4", duration = 10.0, fileSize = 500, resolution = "1080p", fps = 60
        )
        val r2 = RecordingMetadata(
            id = "v2", fileName = "v2.mp4", duration = 10.0, fileSize = 600, resolution = "1080p", fps = 60
        )
        val (unsent, dup) = MediaLibraryLogic.partitionSelection(
            selectedIds = setOf("v1", "v2"),
            recordings = listOf(r1, r2),
            etagProvider = { "\"etag-${it.id}\"" },
            transferredMap = mapOf(
                "v1" to WirelessTransferHistoryEntry("\"etag-v1\"", "2026-12-15T00:00:00Z", false)
            )
        )
        assertEquals(listOf("v2"), unsent)
        assertEquals(listOf("v1"), dup)
    }

    @Test
    fun formatsDurationAndFileSizesCleanly() {
        assertEquals("01:05", MediaLibraryLogic.formatDuration(65.4))
        assertEquals("18.5 MB", MediaLibraryLogic.formatFileSize((18.5 * 1024 * 1024).toLong()))
        assertEquals("1.50 GB", MediaLibraryLogic.formatFileSize((1.5 * 1024 * 1024 * 1024).toLong()))
    }
}
