package com.leapcam.android.transfer

import com.leapcam.android.data.FileSecurityPolicy
import com.leapcam.android.data.LeapCamJson
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.net.URLDecoder
import java.util.Locale

/**
 * 零外部重依赖的协程 HTTP/1.1 流式服务器：完整实现 /api/v2 全部路由、ETag/If-Match 强校验与 Range 206 断点续传。
 */
class WirelessTransferHttpServer(
    private val access: WirelessTransferAccessController,
    private val deviceId: String,
    private val deviceName: String,
    private val preferredPort: Int = 0
) {
    private var serverSocket: ServerSocket? = null
    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null

    val boundPort: Int
        get() = serverSocket?.localPort ?: 0

    fun start(): Int {
        stop()
        val socket = openServerSocket(preferredPort)
        serverSocket = socket
        val serverScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = serverScope
        acceptJob = serverScope.launch {
            while (isActive && !socket.isClosed) {
                val client = try {
                    socket.accept()
                } catch (_: Throwable) {
                    break
                }
                launch {
                    handleConnection(client)
                }
            }
        }
        return socket.localPort
    }

    fun stop() {
        acceptJob?.cancel()
        acceptJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        scope?.cancel()
        scope = null
    }

    private fun openServerSocket(preferred: Int): ServerSocket {
        if (preferred in 1024..65535) {
            try {
                return ServerSocket().apply {
                    reuseAddress = true
                    bind(InetSocketAddress("0.0.0.0", preferred))
                }
            } catch (_: Throwable) {
                // 首选端口被占用时退回系统随机空闲端口
            }
        }
        return ServerSocket().apply {
            reuseAddress = true
            bind(InetSocketAddress("0.0.0.0", 0))
        }
    }

    private fun handleConnection(socket: Socket) {
        socket.use { conn ->
            conn.soTimeout = 30_000
            val input = BufferedInputStream(conn.getInputStream())
            val output = conn.getOutputStream()
            val req = readRequest(input) ?: run {
                writeText(output, 400, "Bad Request", "Malformed HTTP request")
                return
            }
            try {
                dispatch(req, output)
            } catch (e: WirelessTransferException) {
                writeText(output, e.status, statusPhrase(e.status), e.message)
            } catch (_: Throwable) {
                writeText(output, 500, "Internal Server Error", "服务器内部错误")
            } finally {
                runCatching { output.flush() }
            }
        }
    }

    private data class RawHttpRequest(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val body: ByteArray,
        val payloadTooLarge: Boolean = false
    ) {
        fun header(name: String): String? = headers[name.lowercase(Locale.US)]
    }

    private fun readRequest(input: BufferedInputStream): RawHttpRequest? {
        val requestLine = readLine(input) ?: return null
        val parts = requestLine.trim().split(" ")
        if (parts.size < 2) return null
        val method = parts[0].uppercase(Locale.US)
        val rawPath = parts[1].substringBefore('?')
        val decodedPath = runCatching { URLDecoder.decode(rawPath, "UTF-8") }.getOrElse { rawPath }

        val headers = mutableMapOf<String, String>()
        var headerCount = 0
        while (headerCount < 100) {
            val line = readLine(input) ?: break
            if (line.isEmpty()) break
            val idx = line.indexOf(':')
            if (idx > 0) {
                val key = line.substring(0, idx).trim().lowercase(Locale.US)
                val value = line.substring(idx + 1).trim()
                headers[key] = value
            }
            headerCount++
        }

        val contentLength = headers["content-length"]?.toIntOrNull() ?: 0
        if (contentLength > 64 * 1024) {
            return RawHttpRequest(method, decodedPath, headers, ByteArray(0), payloadTooLarge = true)
        }
        val body = if (contentLength > 0) {
            val buf = ByteArray(contentLength)
            var offset = 0
            while (offset < contentLength) {
                val read = input.read(buf, offset, contentLength - offset)
                if (read <= 0) break
                offset += read
            }
            buf
        } else {
            ByteArray(0)
        }
        return RawHttpRequest(method, decodedPath, headers, body)
    }

    private fun readLine(input: BufferedInputStream): String? {
        val baos = ByteArrayOutputStream()
        var b = input.read()
        if (b == -1) return null
        while (b != -1) {
            if (b == '\n'.code) break
            if (b != '\r'.code) baos.write(b)
            if (baos.size() > 8192) return null
            b = input.read()
        }
        return baos.toString(Charsets.UTF_8.name())
    }

    private fun dispatch(req: RawHttpRequest, out: OutputStream) {
        if (req.payloadTooLarge) {
            writeText(out, 413, "Payload Too Large", "请求体过大")
            return
        }
        val method = req.method
        val path = req.path
        val (credDeviceId, credToken) = extractCredentials(req)

        if (method == "GET" && path == "/") {
            writeBytes(
                out,
                200,
                "OK",
                "text/html; charset=utf-8",
                WirelessTransferWebPage.html.toByteArray(Charsets.UTF_8),
                extraHeaders = mapOf("Cache-Control" to "no-store")
            )
            return
        }

        if (method == "GET" && path == "/api/v2/health") {
            val payload = WirelessTransferHealthPayload(
                deviceId = deviceId,
                deviceName = deviceName,
                platform = "android"
            )
            writeJson(out, LeapCamJson.encodeToString(payload))
            return
        }

        if (method == "GET" && path == "/api/v2/session") {
            val payload = access.browserSession(deviceName)
                ?: throw WirelessTransferException(403, "当前未开启浏览器传输")
            writeJson(out, LeapCamJson.encodeToString(payload))
            return
        }

        if (method == "GET" && path == "/api/v2/library") {
            val payload = access.desktopLibrary(credDeviceId, credToken, deviceName)
                ?: throw WirelessTransferException(401, "未授权电脑")
            writeJson(out, LeapCamJson.encodeToString(payload))
            return
        }

        if (method == "POST" && path == "/api/v2/pairing/request") {
            if (req.body.size > 16 * 1024) throw WirelessTransferException(413, "请求体过大")
            val pairingReq = try {
                LeapCamJson.decodeFromString<WirelessTransferPairingRequest>(req.body.toString(Charsets.UTF_8))
            } catch (_: Throwable) {
                throw WirelessTransferException(400, "无效的配对请求")
            }
            writeJson(out, LeapCamJson.encodeToString(access.requestPairing(pairingReq)))
            return
        }

        if (method == "GET" && path.startsWith("/api/v2/pairing/status/")) {
            val reqId = path.removePrefix("/api/v2/pairing/status/").trim('/')
            if (reqId.isEmpty()) throw WirelessTransferException(400, "缺少请求编号")
            writeJson(out, LeapCamJson.encodeToString(access.pairingStatus(reqId)))
            return
        }

        if (method == "GET" && path == "/api/v2/queue") {
            val queue = access.transferQueue(credDeviceId, credToken)
            val json = if (queue == null) "null" else LeapCamJson.encodeToString(queue)
            writeJson(out, json)
            return
        }

        val claimMatch = Regex("^/api/v2/queue/([^/]+)/claim$").matchEntire(path)
        if (method == "POST" && claimMatch != null) {
            if (req.body.size > 16 * 1024) throw WirelessTransferException(413, "请求体过大")
            val queueId = claimMatch.groupValues[1]
            val claim = try {
                LeapCamJson.decodeFromString<WirelessTransferClaimRequest>(req.body.toString(Charsets.UTF_8))
            } catch (_: Throwable) {
                throw WirelessTransferException(400, "无效的认领请求")
            }
            val claimed = access.claimQueue(queueId, claim.requestId, credDeviceId, credToken)
            writeJson(out, LeapCamJson.encodeToString(claimed))
            return
        }

        val progressMatch = Regex("^/api/v2/queue/([^/]+)/items/([^/]+)/progress$").matchEntire(path)
        if (method == "POST" && progressMatch != null) {
            if (req.body.size > 16 * 1024) throw WirelessTransferException(413, "请求体过大")
            val queueId = progressMatch.groupValues[1]
            val videoId = progressMatch.groupValues[2]
            val update = try {
                LeapCamJson.decodeFromString<WirelessTransferProgress>(req.body.toString(Charsets.UTF_8))
            } catch (_: Throwable) {
                throw WirelessTransferException(400, "无效的进度回执")
            }
            val updated = access.updateQueue(queueId, videoId, update, credDeviceId, credToken)
            writeJson(out, LeapCamJson.encodeToString(updated))
            return
        }

        val receivedMatch = Regex("^/api/v2/videos/([^/]+)/received$").matchEntire(path)
        if (method == "POST" && receivedMatch != null) {
            if (req.body.size > 8 * 1024) throw WirelessTransferException(413, "请求体过大")
            val videoId = receivedMatch.groupValues[1]
            val receipt = try {
                LeapCamJson.decodeFromString<WirelessTransferReceivedReceipt>(req.body.toString(Charsets.UTF_8))
            } catch (_: Throwable) {
                throw WirelessTransferException(400, "无效的接收回执")
            }
            access.recordVideoReceived(videoId, receipt.etag, receipt.reused, credDeviceId, credToken)
            writeJson(out, LeapCamJson.encodeToString(WirelessTransferAck(ok = true)))
            return
        }

        val thumbMatch = Regex("^/api/v2/videos/([^/]+)/thumbnail$").matchEntire(path)
        if ((method == "GET" || method == "HEAD") && thumbMatch != null) {
            val videoId = thumbMatch.groupValues[1]
            val video = access.video(videoId, credDeviceId, credToken)
                ?: throw WirelessTransferException(404, "缩略图不存在")
            val thumbFile = video.thumbnailFile ?: throw WirelessTransferException(404, "缩略图不存在")
            val etag = FileSecurityPolicy.entityTag(thumbFile)
                ?: throw WirelessTransferException(404, "缩略图不可读")
            streamFile(
                req = req,
                out = out,
                file = thumbFile,
                contentType = "image/jpeg",
                etag = etag,
                cacheControl = "private, max-age=300",
                contentDisposition = null
            )
            return
        }

        val fileMatch = Regex("^/api/v2/videos/([^/]+)/file$").matchEntire(path)
        if ((method == "GET" || method == "HEAD") && fileMatch != null) {
            val videoId = fileMatch.groupValues[1]
            val video = access.video(videoId, credDeviceId, credToken)
                ?: throw WirelessTransferException(404, "视频不存在")
            val liveEtag = FileSecurityPolicy.entityTag(video.file)
            if (liveEtag == null || liveEtag != video.payload.etag) {
                throw WirelessTransferException(409, "原片已变化，请重新选择")
            }
            val ifMatch = req.header("If-Match")
            if (ifMatch != null && ifMatch != video.payload.etag) {
                throw WirelessTransferException(409, "原片版本不一致")
            }
            val contentType = if (video.file.extension.equals("mov", ignoreCase = true)) {
                "video/quicktime"
            } else {
                "video/mp4"
            }
            streamFile(
                req = req,
                out = out,
                file = video.file,
                contentType = contentType,
                etag = liveEtag,
                cacheControl = "private",
                contentDisposition = "attachment; filename=\"${video.downloadFileName}\""
            )
            return
        }

        writeText(out, 404, "Not Found", "接口不存在")
    }

    private fun streamFile(
        req: RawHttpRequest,
        out: OutputStream,
        file: File,
        contentType: String,
        etag: String,
        cacheControl: String,
        contentDisposition: String?
    ) {
        val totalSize = file.length()
        val rangeHeader = req.header("Range")
        var start = 0L
        var end = totalSize - 1L
        var isPartial = false

        if (rangeHeader != null && rangeHeader.startsWith("bytes=", ignoreCase = true)) {
            val spec = rangeHeader.substring(6).trim().substringBefore(',')
            val dash = spec.indexOf('-')
            if (dash >= 0) {
                val startStr = spec.substring(0, dash).trim()
                val endStr = spec.substring(dash + 1).trim()
                val parsedStart = if (startStr.isEmpty()) {
                    val suffixLen = endStr.toLongOrNull() ?: -1L
                    if (suffixLen <= 0L) -1L else maxOf(0L, totalSize - suffixLen)
                } else {
                    startStr.toLongOrNull() ?: -1L
                }
                val parsedEnd = if (startStr.isEmpty() || endStr.isEmpty()) {
                    totalSize - 1L
                } else {
                    minOf(totalSize - 1L, endStr.toLongOrNull() ?: -1L)
                }
                if (parsedStart < 0L || parsedEnd < parsedStart || parsedStart >= totalSize) {
                    val headers = buildString {
                        append("HTTP/1.1 416 Range Not Satisfiable\r\n")
                        append("Content-Range: bytes */$totalSize\r\n")
                        append("Content-Length: 0\r\n")
                        append("Connection: close\r\n\r\n")
                    }
                    out.write(headers.toByteArray(Charsets.US_ASCII))
                    return
                }
                start = parsedStart
                end = parsedEnd
                isPartial = true
            }
        }

        val length = if (totalSize == 0L) 0L else (end - start + 1L)
        val statusLine = if (isPartial) "HTTP/1.1 206 Partial Content" else "HTTP/1.1 200 OK"
        val headerText = buildString {
            append("$statusLine\r\n")
            append("Content-Type: $contentType\r\n")
            append("Content-Length: $length\r\n")
            append("Accept-Ranges: bytes\r\n")
            append("ETag: $etag\r\n")
            append("Cache-Control: $cacheControl\r\n")
            if (contentDisposition != null) {
                append("Content-Disposition: $contentDisposition\r\n")
            }
            if (isPartial) {
                append("Content-Range: bytes $start-$end/$totalSize\r\n")
            }
            append("Connection: close\r\n\r\n")
        }
        out.write(headerText.toByteArray(Charsets.US_ASCII))

        if (req.method == "HEAD" || length == 0L) return

        RandomAccessFile(file, "r").use { raf ->
            raf.seek(start)
            val buffer = ByteArray(64 * 1024)
            var remaining = length
            while (remaining > 0L) {
                val toRead = minOf(buffer.size.toLong(), remaining).toInt()
                val read = raf.read(buffer, 0, toRead)
                if (read <= 0) break
                out.write(buffer, 0, read)
                remaining -= read
            }
        }
    }

    private fun extractCredentials(req: RawHttpRequest): Pair<String?, String?> {
        val deviceId = req.header("X-SportCamera-Device-ID")
        val auth = req.header("Authorization")
        val token = if (auth != null && auth.lowercase(Locale.US).startsWith("bearer ")) {
            auth.substring(7).trim()
        } else {
            null
        }
        return deviceId to token
    }

    private fun writeJson(out: OutputStream, json: String) {
        writeBytes(
            out = out,
            status = 200,
            phrase = "OK",
            contentType = "application/json; charset=utf-8",
            bytes = json.toByteArray(Charsets.UTF_8),
            extraHeaders = mapOf("Cache-Control" to "no-store")
        )
    }

    private fun writeText(out: OutputStream, status: Int, phrase: String, text: String) {
        writeBytes(
            out = out,
            status = status,
            phrase = phrase,
            contentType = "text/plain; charset=utf-8",
            bytes = text.toByteArray(Charsets.UTF_8),
            extraHeaders = mapOf("Cache-Control" to "no-store")
        )
    }

    private fun writeBytes(
        out: OutputStream,
        status: Int,
        phrase: String,
        contentType: String,
        bytes: ByteArray,
        extraHeaders: Map<String, String> = emptyMap()
    ) {
        val headerText = buildString {
            append("HTTP/1.1 $status $phrase\r\n")
            append("Content-Type: $contentType\r\n")
            append("Content-Length: ${bytes.size}\r\n")
            extraHeaders.forEach { (k, v) -> append("$k: $v\r\n") }
            append("Connection: close\r\n\r\n")
        }
        out.write(headerText.toByteArray(Charsets.US_ASCII))
        out.write(bytes)
    }

    private fun statusPhrase(status: Int): String = when (status) {
        200 -> "OK"
        206 -> "Partial Content"
        400 -> "Bad Request"
        401 -> "Unauthorized"
        403 -> "Forbidden"
        404 -> "Not Found"
        409 -> "Conflict"
        410 -> "Gone"
        413 -> "Payload Too Large"
        416 -> "Range Not Satisfiable"
        else -> "Internal Server Error"
    }
}

/**
 * 扫描电脑端 leapcam-pair-v2 二维码后的局域网主动握手客户端。
 */
object DesktopPairingHandshakeClient {
    suspend fun sendHandshake(
        endpoint: String,
        request: DesktopHandshakeRequest,
        timeoutMs: Int = 8_000
    ): DesktopHandshakeResponse = withContext(Dispatchers.IO) {
        val conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = timeoutMs
            readTimeout = timeoutMs
            doOutput = true
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
        }
        try {
            val payloadBytes = LeapCamJson.encodeToString(request).toByteArray(Charsets.UTF_8)
            conn.outputStream.use { it.write(payloadBytes) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val bodyText = stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            if (code !in 200..299) {
                val msg = runCatching {
                    LeapCamJson.decodeFromString<DesktopHandshakeResponse>(bodyText).message
                }.getOrNull()?.takeIf { it.isNotBlank() } ?: bodyText.ifBlank { "电脑握手失败（HTTP $code）" }
                throw WirelessTransferException(code, msg)
            }
            LeapCamJson.decodeFromString<DesktopHandshakeResponse>(bodyText)
        } finally {
            conn.disconnect()
        }
    }
}
