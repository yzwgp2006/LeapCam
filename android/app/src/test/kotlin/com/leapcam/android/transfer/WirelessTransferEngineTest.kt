package com.leapcam.android.transfer

import com.leapcam.android.data.FileSecurityPolicy
import com.leapcam.android.data.HighlightMarker
import com.leapcam.android.data.LeapCamJson
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.data.RecordingRepository
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.net.HttpURLConnection
import java.net.ServerSocket
import java.net.URL
import java.time.Instant
import java.util.UUID
import kotlin.concurrent.thread

class WirelessTransferEngineTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun seedRecording(
        repo: RecordingRepository,
        bytes: ByteArray,
        duration: Double = 30.0,
        markers: List<HighlightMarker> = emptyList()
    ): RecordingMetadata {
        val id = UUID.randomUUID().toString()
        val fileName = "$id.mp4"
        val videoFile = File(repo.videoDirectory, fileName)
        videoFile.writeBytes(bytes)
        val thumbName = "$id.jpg"
        File(repo.thumbnailDirectory, thumbName).writeBytes(byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte()))
        return repo.saveRecording(
            RecordingMetadata(
                id = id,
                fileName = fileName,
                thumbnailFileName = thumbName,
                duration = duration,
                fileSize = bytes.size.toLong(),
                resolution = "1080p",
                fps = 60,
                preRecordDuration = 15.0,
                markers = markers
            )
        )
    }

    @Test
    fun recordingRepositoryFiltersMarkersAndRejectsPathTraversal() {
        val repo = RecordingRepository(tempFolder.newFolder("repo"))
        val rec = seedRecording(
            repo = repo,
            bytes = ByteArray(1024) { (it % 251).toByte() },
            duration = 20.0,
            markers = listOf(
                HighlightMarker(offset = 15.0),
                HighlightMarker(offset = -1.0),
                HighlightMarker(offset = 5.0),
                HighlightMarker(offset = 25.0)
            )
        )
        assertEquals(listOf(5.0, 15.0), rec.markers.map { it.offset })
        assertNotNull(FileSecurityPolicy.entityTag(repo.videoFile(rec)!!))

        val outsideFile = File(repo.rootDir, "escape.mp4").apply { writeText("nope") }
        assertNull(FileSecurityPolicy.validatedDirectChild(outsideFile, repo.videoDirectory))
        assertNull(
            FileSecurityPolicy.validatedDirectChild(
                File(repo.videoDirectory, "../escape.mp4"),
                repo.videoDirectory
            )
        )

        assertTrue(repo.deleteRecording(rec.id))
        assertTrue(repo.listRecordings().isEmpty())
        assertFalse(File(repo.videoDirectory, rec.fileName).exists())
    }

    @Test
    fun desktopQrPayloadValidatesSchemaEndpointAndExpiry() {
        val now = 1_760_000_000_000L
        val validJson = """
            {
              "schema": "leapcam-pair-v2",
              "endpoint": "http://192.168.31.102:53210/api/v2/desktop/handshake",
              "code": "849201",
              "receiverId": "mac-studio-1",
              "receiverName": "Studio-MacBook",
              "platform": "macos",
              "expiresAtMs": ${now + 60_000}
            }
        """.trimIndent()
        val parsed = DesktopPairingQRPayload.parse(validJson, nowMs = now)
        assertEquals("849201", parsed.code)
        assertEquals("mac-studio-1", parsed.receiverId)

        val expired = runCatching {
            DesktopPairingQRPayload.parse(validJson, nowMs = now + 120_000)
        }.exceptionOrNull() as? WirelessTransferException
        assertEquals(410, expired?.status)

        val badSchema = runCatching {
            DesktopPairingQRPayload.parse(validJson.replace("leapcam-pair-v2", "old-v1"), nowMs = now)
        }.exceptionOrNull() as? WirelessTransferException
        assertEquals(400, badSchema?.status)
    }

    @Test
    fun queueStoreHandlesIdempotentClaimMonotonicSequenceAndRestartRecovery() {
        val root = tempFolder.newFolder("queue")
        val repo = RecordingRepository(File(root, "media"))
        val rec = seedRecording(repo, ByteArray(4096) { 7 })
        val video = WirelessTransferVideo.makeCatalog(listOf(rec), repo).single()

        val queueFile = File(root, "wireless-send-queue.json")
        val store = WirelessTransferQueueStore(queueFile)
        val created = store.create("android-1", "mac-1", listOf(video.payload))
        assertEquals("ready", created.state)

        val reqId = UUID.randomUUID().toString()
        val claimed1 = store.claim(created.queueId, "mac-1", reqId)
        val claimed2 = store.claim(created.queueId, "mac-1", reqId)
        assertEquals("receiving", claimed1.state)
        assertEquals(claimed1.attemptId, claimed2.attemptId)

        // 重启恢复：receiving 自动转为 interrupted
        val reloaded = WirelessTransferQueueStore(queueFile)
        assertEquals("interrupted", reloaded.snapshot()?.state)

        val reclaimed = reloaded.claim(created.queueId, "mac-1", UUID.randomUUID().toString())
        assertEquals("receiving", reclaimed.state)

        // 旧 attemptId 进度回报被 409 拒绝
        val staleErr = runCatching {
            reloaded.progress(
                created.queueId,
                "mac-1",
                rec.id,
                WirelessTransferProgress(claimed1.attemptId!!, 1, "downloading", 1024)
            )
        }.exceptionOrNull() as? WirelessTransferException
        assertEquals(409, staleErr?.status)

        // 正常推进至完成
        val mid = reloaded.progress(
            created.queueId,
            "mac-1",
            rec.id,
            WirelessTransferProgress(reclaimed.attemptId!!, 1, "downloading", 2048)
        )
        assertEquals(2048L, mid.items.single().transferred)
        val done = reloaded.progress(
            created.queueId,
            "mac-1",
            rec.id,
            WirelessTransferProgress(reclaimed.attemptId!!, 2, "completed", 4096)
        )
        assertEquals("completed", done.state)
    }

    @Test
    fun heartbeatTracksEightSecondWindow() {
        val root = tempFolder.newFolder("hb")
        var fakeNow = 100_000L
        val access = WirelessTransferAccessController(
            mode = WirelessTransferMode.DESKTOP,
            initialBrowserVideos = emptyList(),
            initialAllVideos = emptyList(),
            queueStore = WirelessTransferQueueStore(File(root, "q.json")),
            historyStore = WirelessTransferHistoryStore(File(root, "h.json")),
            trustedStore = FileTrustedComputerStore(File(root, "t.json")),
            clockMs = { fakeNow }
        )
        assertFalse(access.isComputerConnected())
        val token = access.approveScannedComputer("mac-1", "Studio-MacBook", "macos")
        assertTrue(access.isComputerConnected("mac-1"))

        fakeNow += 9_000L
        assertFalse(access.isComputerConnected("mac-1"))

        // 鉴权拉库刷新心跳
        assertNotNull(access.desktopLibrary("mac-1", token, "Pixel"))
        assertTrue(access.isComputerConnected("mac-1"))
    }

    @Test
    fun e2eHttpBrowserModeIsolatesSelectionAndSupportsRange206AndIfMatch() {
        val root = tempFolder.newFolder("e2e-browser")
        val repo = RecordingRepository(File(root, "media"))
        val bytes1 = ByteArray(16_384) { (it * 31 % 256).toByte() }
        val bytes2 = ByteArray(8_192) { (it * 17 % 256).toByte() }
        val rec1 = seedRecording(repo, bytes1, markers = listOf(HighlightMarker(offset = 4.5)))
        val rec2 = seedRecording(repo, bytes2)
        val catalog = WirelessTransferVideo.makeCatalog(listOf(rec1, rec2), repo)
        val v1 = catalog.first { it.id == rec1.id }

        val access = WirelessTransferAccessController(
            mode = WirelessTransferMode.BROWSER,
            initialBrowserVideos = listOf(v1),
            initialAllVideos = catalog,
            queueStore = WirelessTransferQueueStore(File(root, "q.json")),
            historyStore = WirelessTransferHistoryStore(File(root, "h.json")),
            trustedStore = FileTrustedComputerStore(File(root, "t.json"))
        )
        val server = WirelessTransferHttpServer(access, "android-e2e-1", "Pixel-Test")
        val port = server.start()
        try {
            val base = "http://127.0.0.1:$port"

            // 1. 首页 HTML
            val (homeCode, homeBody, _) = httpGet("$base/")
            assertEquals(200, homeCode)
            assertTrue(String(homeBody, Charsets.UTF_8).contains("/api/v2/session"))

            // 2. Health 检查 platform=android & apiVersion=2
            val (healthCode, healthBody, _) = httpGet("$base/api/v2/health")
            assertEquals(200, healthCode)
            val health = LeapCamJson.decodeFromString<WirelessTransferHealthPayload>(String(healthBody))
            assertEquals(2, health.apiVersion)
            assertEquals("android", health.platform)

            // 3. Session 仅返回选中的 rec1，不暴露 rec2
            val (sessCode, sessBody, _) = httpGet("$base/api/v2/session")
            assertEquals(200, sessCode)
            val session = LeapCamJson.decodeFromString<WirelessTransferSessionPayload>(String(sessBody))
            assertEquals(1, session.videos.size)
            assertEquals(rec1.id, session.videos.single().id)

            // 4. 浏览器模式下访问桌面全库返回 401；访问未选中视频返回 404
            assertEquals(401, httpGet("$base/api/v2/library").first)
            assertEquals(404, httpGet("$base/api/v2/videos/${rec2.id}/file").first)

            // 5. HEAD + Range 206 + If-Match 校验
            val headConn = (URL("$base/api/v2/videos/${rec1.id}/file").openConnection() as HttpURLConnection).apply {
                requestMethod = "HEAD"
            }
            assertEquals(200, headConn.responseCode)
            assertEquals(v1.payload.etag, headConn.getHeaderField("ETag"))
            assertEquals(bytes1.size.toString(), headConn.getHeaderField("Content-Length"))
            headConn.disconnect()

            val (partCode, partBody, partHeaders) = httpGet(
                "$base/api/v2/videos/${rec1.id}/file",
                headers = mapOf("Range" to "bytes=1024-2047", "If-Match" to v1.payload.etag)
            )
            assertEquals(206, partCode)
            assertEquals("bytes 1024-2047/${bytes1.size}", partHeaders["Content-Range"])
            assertArrayEquals(bytes1.copyOfRange(1024, 2048), partBody)

            val (mismatchCode, _, _) = httpGet(
                "$base/api/v2/videos/${rec1.id}/file",
                headers = mapOf("If-Match" to "\"wrong-etag\"")
            )
            assertEquals(409, mismatchCode)
        } finally {
            server.stop()
        }
    }

    @Test
    fun e2eHttpDesktopModeFullTransferHandshakePullReceiptCancelAndRequeue() = runTest {
        val root = tempFolder.newFolder("e2e-desktop")
        val repo = RecordingRepository(File(root, "media"))
        val bytes1 = ByteArray(10_000) { (it % 200).toByte() }
        val bytes2 = ByteArray(12_000) { ((it + 50) % 200).toByte() }
        val rec1 = seedRecording(repo, bytes1, markers = listOf(HighlightMarker(offset = 12.0)))
        val rec2 = seedRecording(repo, bytes2)
        val catalog = WirelessTransferVideo.makeCatalog(listOf(rec1, rec2), repo)
        val v1 = catalog.first { it.id == rec1.id }
        val v2 = catalog.first { it.id == rec2.id }

        val queueStore = WirelessTransferQueueStore(File(root, "q.json"))
        val historyStore = WirelessTransferHistoryStore(File(root, "h.json"))
        val access = WirelessTransferAccessController(
            mode = WirelessTransferMode.DESKTOP,
            initialBrowserVideos = emptyList(),
            initialAllVideos = catalog,
            queueStore = queueStore,
            historyStore = historyStore,
            trustedStore = FileTrustedComputerStore(File(root, "t.json"))
        )

        val receiverId = "mac-studio-e2e"
        val token = access.approveScannedComputer(receiverId, "Studio-MacBook", "macos")
        val server = WirelessTransferHttpServer(access, "android-e2e-desktop", "LeapCam-Android")
        val port = server.start()

        // 同时启动一个模拟电脑端扫码握手服务
        val mockDesktop = ServerSocket(0)
        val desktopPort = mockDesktop.localPort
        var receivedHandshakeCode: String? = null
        val desktopThread = thread(start = true) {
            mockDesktop.accept().use { sock ->
                val raw = sock.getInputStream().bufferedReader(Charsets.UTF_8)
                var contentLen = 0
                while (true) {
                    val line = raw.readLine() ?: break
                    if (line.isEmpty()) break
                    if (line.lowercase().startsWith("content-length:")) {
                        contentLen = line.substringAfter(':').trim().toInt()
                    }
                }
                val chars = CharArray(contentLen)
                raw.read(chars, 0, contentLen)
                val req = LeapCamJson.decodeFromString<DesktopHandshakeRequest>(String(chars))
                receivedHandshakeCode = req.code
                val respJson = LeapCamJson.encodeToString(
                    DesktopHandshakeResponse(
                        accepted = true,
                        receiverId = receiverId,
                        receiverName = "Studio-MacBook",
                        collectionName = "周末联赛",
                        folderRelPath = "素材/机位1",
                        autoStarted = true,
                        message = "已连接"
                    )
                )
                val out = sock.getOutputStream()
                val bytes = respJson.toByteArray(Charsets.UTF_8)
                out.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n".toByteArray())
                out.write(bytes)
                out.flush()
            }
        }

        try {
            val base = "http://127.0.0.1:$port"
            val authHeaders = mapOf(
                "X-SportCamera-Device-ID" to receiverId,
                "Authorization" to "Bearer $token"
            )

            // 1. 测试扫码握手客户端
            val hsResp = DesktopPairingHandshakeClient.sendHandshake(
                endpoint = "http://127.0.0.1:$desktopPort/api/v2/desktop/handshake",
                request = DesktopHandshakeRequest(
                    code = "849201",
                    phoneDeviceId = "android-e2e-desktop",
                    phoneName = "LeapCam-Android",
                    phonePlatform = "android",
                    phoneBaseUrl = base,
                    token = token
                )
            )
            desktopThread.join(3000)
            assertTrue(hsResp.accepted)
            assertEquals("849201", receivedHandshakeCode)
            assertEquals("素材/机位1", hsResp.folderRelPath)

            // 2. 未鉴权访问桌面全库返回 401；鉴权后返回两段原片
            assertEquals(401, httpGet("$base/api/v2/library").first)
            val (libCode, libBody, _) = httpGet("$base/api/v2/library", headers = authHeaders)
            assertEquals(200, libCode)
            val lib = LeapCamJson.decodeFromString<WirelessTransferSessionPayload>(String(libBody))
            assertEquals(2, lib.videos.size)

            // 3. 电脑主动直拉 v1 并调用 /api/v2/videos/{id}/received -> 历史立即记入
            val (recCode, recBody, _) = httpPostJson(
                "$base/api/v2/videos/${rec1.id}/received",
                """{"etag":${LeapCamJson.encodeToString(v1.payload.etag)},"reused":false}""",
                authHeaders
            )
            assertEquals(200, recCode)
            assertTrue(String(recBody).contains("true"))
            assertTrue(historyStore.isTransferred(receiverId, rec1.id, v1.payload.etag))

            // 4. 手机建单上传 v2 -> 电脑认领 -> 汇报 completed -> 清单完成并记入历史
            val q1 = access.createQueue(receiverId, listOf(rec2.id), "android-e2e-desktop")
            val (claimCode, claimBody, _) = httpPostJson(
                "$base/api/v2/queue/${q1.queueId}/claim",
                """{"requestId":"${UUID.randomUUID()}"}""",
                authHeaders
            )
            assertEquals(200, claimCode)
            val claimed = LeapCamJson.decodeFromString<WirelessTransferQueue>(String(claimBody))
            val attemptId = claimed.attemptId!!

            val (doneCode, doneBody, _) = httpPostJson(
                "$base/api/v2/queue/${q1.queueId}/items/${rec2.id}/progress",
                LeapCamJson.encodeToString(
                    WirelessTransferProgress(attemptId, 1, "completed", bytes2.size.toLong(), "已完成")
                ),
                authHeaders
            )
            assertEquals(200, doneCode)
            assertEquals("completed", LeapCamJson.decodeFromString<WirelessTransferQueue>(String(doneBody)).state)
            assertTrue(historyStore.isTransferred(receiverId, rec2.id, v2.payload.etag))

            // 5. 再次建单 -> 中途取消 -> 迟到进度回报返回 409 -> 立刻可再次建单不卡死
            val q2 = access.createQueue(receiverId, listOf(rec1.id, rec2.id), "android-e2e-desktop")
            val (_, claimBody2, _) = httpPostJson(
                "$base/api/v2/queue/${q2.queueId}/claim",
                """{"requestId":"${UUID.randomUUID()}"}""",
                authHeaders
            )
            val attempt2 = LeapCamJson.decodeFromString<WirelessTransferQueue>(String(claimBody2)).attemptId!!
            queueStore.cancel()

            val (lateCode, _, _) = httpPostJson(
                "$base/api/v2/queue/${q2.queueId}/items/${rec1.id}/progress",
                LeapCamJson.encodeToString(
                    WirelessTransferProgress(attempt2, 1, "downloading", 1024, null)
                ),
                authHeaders
            )
            assertEquals(409, lateCode)

            val q3 = access.createQueue(receiverId, listOf(rec1.id), "android-e2e-desktop")
            assertEquals("ready", q3.state)
        } finally {
            server.stop()
            runCatching { mockDesktop.close() }
        }
    }

    private fun httpGet(
        url: String,
        headers: Map<String, String> = emptyMap()
    ): Triple<Int, ByteArray, Map<String, String>> {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = 5_000
            readTimeout = 5_000
            headers.forEach { (k, v) -> setRequestProperty(k, v) }
        }
        return try {
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val body = stream?.readBytes() ?: ByteArray(0)
            val respHeaders = conn.headerFields
                .filterKeys { it != null }
                .mapValues { (_, v) -> v.joinToString(",") }
            Triple(code, body, respHeaders)
        } finally {
            conn.disconnect()
        }
    }

    private fun httpPostJson(
        url: String,
        json: String,
        headers: Map<String, String> = emptyMap()
    ): Triple<Int, ByteArray, Map<String, String>> {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            doOutput = true
            connectTimeout = 5_000
            readTimeout = 5_000
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
            headers.forEach { (k, v) -> setRequestProperty(k, v) }
        }
        return try {
            conn.outputStream.use { it.write(json.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val body = stream?.readBytes() ?: ByteArray(0)
            val respHeaders = conn.headerFields
                .filterKeys { it != null }
                .mapValues { (_, v) -> v.joinToString(",") }
            Triple(code, body, respHeaders)
        } finally {
            conn.disconnect()
        }
    }
}
