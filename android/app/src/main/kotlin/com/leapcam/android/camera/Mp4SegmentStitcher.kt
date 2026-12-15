package com.leapcam.android.camera

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer

/**
 * 基于 Android 原生 MediaExtractor + MediaMuxer 的零重编码 MP4 分段无损拼接器，
 * 将环形预录缓冲分段与正式录制分段无缝拼接为单一 MP4 原片，并提取首帧 JPEG 缩略图。
 */
object Mp4SegmentStitcher {

    data class StitchResult(
        val outputFile: File,
        val durationSeconds: Double,
        val fileSize: Long
    )

    fun stitch(segmentFiles: List<File>, outputFile: File): StitchResult {
        val validFiles = segmentFiles.filter { it.exists() && it.length() > 0L }
        require(validFiles.isNotEmpty()) { "没有可封装的视频分段" }

        outputFile.parentFile?.mkdirs()
        if (validFiles.size == 1) {
            val single = validFiles.first()
            if (single.canonicalFile != outputFile.canonicalFile) {
                single.copyTo(outputFile, overwrite = true)
            }
            val duration = probeDurationSeconds(outputFile)
            return StitchResult(outputFile, duration, outputFile.length())
        }

        val tmpOutput = File(outputFile.parentFile, "${outputFile.name}.stitching.mp4")
        val muxer = MediaMuxer(tmpOutput.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxerStarted = false
        var videoTrackOut = -1
        var audioTrackOut = -1
        var videoOffsetUs = 0L
        var audioOffsetUs = 0L
        var maxDurationUs = 0L

        try {
            // 第一遍：从首个有效分段读取视频/音频轨道格式与旋转角度
            val firstExtractor = MediaExtractor()
            try {
                firstExtractor.setDataSource(validFiles.first().absolutePath)
                for (i in 0 until firstExtractor.trackCount) {
                    val format = firstExtractor.getTrackFormat(i)
                    val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                    if (mime.startsWith("video/") && videoTrackOut < 0) {
                        videoTrackOut = muxer.addTrack(format)
                    } else if (mime.startsWith("audio/") && audioTrackOut < 0) {
                        audioTrackOut = muxer.addTrack(format)
                    }
                }
            } finally {
                firstExtractor.release()
            }

            val orientation = probeRotationDegrees(validFiles.first())
            if (orientation in setOf(0, 90, 180, 270)) {
                muxer.setOrientationHint(orientation)
            }

            require(videoTrackOut >= 0) { "视频分段不包含有效视频轨道" }
            muxer.start()
            muxerStarted = true

            val buffer = ByteBuffer.allocate(1024 * 1024)
            val bufferInfo = MediaCodec.BufferInfo()

            for (seg in validFiles) {
                val extractor = MediaExtractor()
                var segMaxVideoPts = 0L
                var segMaxAudioPts = 0L
                try {
                    extractor.setDataSource(seg.absolutePath)
                    var segVideoTrack = -1
                    var segAudioTrack = -1
                    for (i in 0 until extractor.trackCount) {
                        val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
                        if (mime.startsWith("video/") && segVideoTrack < 0) segVideoTrack = i
                        if (mime.startsWith("audio/") && segAudioTrack < 0) segAudioTrack = i
                    }

                    if (segVideoTrack >= 0) {
                        extractor.selectTrack(segVideoTrack)
                        var firstPts = -1L
                        while (true) {
                            bufferInfo.offset = 0
                            val size = extractor.readSampleData(buffer, 0)
                            if (size < 0) break
                            val rawPts = extractor.sampleTime
                            if (firstPts < 0L) firstPts = rawPts
                            val relPts = (rawPts - firstPts).coerceAtLeast(0L)
                            bufferInfo.size = size
                            bufferInfo.presentationTimeUs = videoOffsetUs + relPts
                            bufferInfo.flags = extractor.sampleFlags
                            muxer.writeSampleData(videoTrackOut, buffer, bufferInfo)
                            if (relPts > segMaxVideoPts) segMaxVideoPts = relPts
                            extractor.advance()
                        }
                        extractor.unselectTrack(segVideoTrack)
                        videoOffsetUs += segMaxVideoPts + 33_333L
                    }

                    if (segAudioTrack >= 0 && audioTrackOut >= 0) {
                        extractor.selectTrack(segAudioTrack)
                        var firstPts = -1L
                        while (true) {
                            bufferInfo.offset = 0
                            val size = extractor.readSampleData(buffer, 0)
                            if (size < 0) break
                            val rawPts = extractor.sampleTime
                            if (firstPts < 0L) firstPts = rawPts
                            val relPts = (rawPts - firstPts).coerceAtLeast(0L)
                            bufferInfo.size = size
                            bufferInfo.presentationTimeUs = audioOffsetUs + relPts
                            bufferInfo.flags = extractor.sampleFlags
                            muxer.writeSampleData(audioTrackOut, buffer, bufferInfo)
                            if (relPts > segMaxAudioPts) segMaxAudioPts = relPts
                            extractor.advance()
                        }
                        extractor.unselectTrack(segAudioTrack)
                        audioOffsetUs += segMaxAudioPts + 23_220L
                    }
                    maxDurationUs = maxOf(videoOffsetUs, audioOffsetUs)
                } finally {
                    extractor.release()
                }
            }

            muxer.stop()
            muxerStarted = false
            muxer.release()

            if (!tmpOutput.renameTo(outputFile)) {
                tmpOutput.copyTo(outputFile, overwrite = true)
                tmpOutput.delete()
            }
            val measured = probeDurationSeconds(outputFile)
            val duration = if (measured > 0.0) measured else (maxDurationUs / 1_000_000.0)
            return StitchResult(outputFile, duration, outputFile.length())
        } catch (t: Throwable) {
            if (muxerStarted) runCatching { muxer.stop() }
            runCatching { muxer.release() }
            tmpOutput.delete()
            throw t
        }
    }

    fun probeDurationSeconds(file: File): Double {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val ms = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            ms / 1000.0
        } catch (_: Throwable) {
            0.0
        } finally {
            runCatching { retriever.release() }
        }
    }

    fun probeRotationDegrees(file: File): Int {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
        } catch (_: Throwable) {
            0
        } finally {
            runCatching { retriever.release() }
        }
    }

    fun generateThumbnail(videoFile: File, thumbnailFile: File): Boolean {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(videoFile.absolutePath)
            val frame = retriever.getFrameAtTime(500_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L)
                ?: return false
            val maxWidth = 480
            val scaled = if (frame.width > maxWidth && frame.width > 0) {
                val h = (frame.height * maxWidth) / frame.width
                Bitmap.createScaledBitmap(frame, maxWidth, h.coerceAtLeast(1), true)
            } else {
                frame
            }
            thumbnailFile.parentFile?.mkdirs()
            FileOutputStream(thumbnailFile).use { out ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 82, out)
            }
            if (scaled !== frame) scaled.recycle()
            frame.recycle()
            true
        } catch (_: Throwable) {
            false
        } finally {
            runCatching { retriever.release() }
        }
    }
}
