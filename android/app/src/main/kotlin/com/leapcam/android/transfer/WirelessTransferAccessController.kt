package com.leapcam.android.transfer

import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Instant
import java.util.Base64

/**
 * 统一管理浏览器会话隔离、可信电脑鉴权、8 秒真实心跳、配对审批、队列操作与已传历史回写。
 */
class WirelessTransferAccessController(
    val mode: WirelessTransferMode,
    initialBrowserVideos: List<WirelessTransferVideo>,
    initialAllVideos: List<WirelessTransferVideo>,
    val queueStore: WirelessTransferQueueStore,
    val historyStore: WirelessTransferHistoryStore,
    private val trustedStore: TrustedComputerStore,
    private val clockMs: () -> Long = { System.currentTimeMillis() }
) {
    private val lock = Any()
    private val random = SecureRandom()

    private var browserVideos: MutableList<WirelessTransferVideo> = initialBrowserVideos.toMutableList()
    private var allVideos: MutableList<WirelessTransferVideo> = initialAllVideos.toMutableList()
    private var trustedComputers: MutableList<WirelessTransferTrustedComputer> = trustedStore.loadAll().toMutableList()

    private val pendingPairings = linkedMapOf<String, WirelessTransferPairingRequest>()
    private val pairingResults = mutableMapOf<String, WirelessTransferPairingStatus>()
    private val lastHeartbeatByReceiverMs = mutableMapOf<String, Long>()

    @Volatile
    var onStateChanged: (() -> Unit)? = null

    fun trustedComputersSnapshot(): List<WirelessTransferTrustedComputer> = synchronized(lock) {
        trustedComputers.toList()
    }

    fun pendingPairingsSnapshot(): List<WirelessTransferPairingDisplay> = synchronized(lock) {
        pendingPairings.values.map {
            WirelessTransferPairingDisplay(
                id = it.requestId,
                deviceId = it.deviceId,
                name = it.name,
                platform = it.platform
            )
        }
    }

    /**
     * 8 秒内收到过已鉴权电脑的任意请求（心跳、拉库、查询队列等）即判定电脑端真实在线。
     */
    fun isComputerConnected(receiverId: String? = null, windowMs: Long = 8_000L): Boolean = synchronized(lock) {
        val now = clockMs()
        if (receiverId != null) {
            val ts = lastHeartbeatByReceiverMs[receiverId] ?: return false
            return now - ts <= windowMs
        }
        lastHeartbeatByReceiverMs.values.any { now - it <= windowMs }
    }

    fun updateCatalogs(
        newBrowserVideos: List<WirelessTransferVideo>,
        newAllVideos: List<WirelessTransferVideo>
    ) = synchronized(lock) {
        browserVideos = newBrowserVideos.toMutableList()
        allVideos = newAllVideos.toMutableList()
    }

    fun removeVideoFromSnapshots(videoId: String) = synchronized(lock) {
        browserVideos.removeAll { it.id.equals(videoId, ignoreCase = true) }
        allVideos.removeAll { it.id.equals(videoId, ignoreCase = true) }
    }

    fun browserSession(deviceName: String): WirelessTransferSessionPayload? = synchronized(lock) {
        if (mode != WirelessTransferMode.BROWSER) return null
        WirelessTransferSessionPayload(
            apiVersion = 2,
            deviceName = deviceName,
            mode = WirelessTransferMode.BROWSER.wireValue,
            videos = browserVideos.map { it.payload }
        )
    }

    fun desktopLibrary(
        deviceId: String?,
        token: String?,
        deviceName: String
    ): WirelessTransferSessionPayload? = synchronized(lock) {
        if (mode != WirelessTransferMode.DESKTOP) return null
        val receiver = authenticateUnsafe(deviceId, token) ?: return null
        recordHeartbeatUnsafe(receiver.id)
        WirelessTransferSessionPayload(
            apiVersion = 2,
            deviceName = deviceName,
            mode = WirelessTransferMode.DESKTOP.wireValue,
            videos = allVideos.map { it.payload }
        )
    }

    fun video(id: String, deviceId: String?, token: String?): WirelessTransferVideo? = synchronized(lock) {
        when (mode) {
            WirelessTransferMode.BROWSER -> browserVideos.firstOrNull { it.id.equals(id, ignoreCase = true) }
            WirelessTransferMode.DESKTOP -> {
                val receiver = authenticateUnsafe(deviceId, token) ?: return null
                recordHeartbeatUnsafe(receiver.id)
                allVideos.firstOrNull { it.id.equals(id, ignoreCase = true) }
            }
        }
    }

    fun requestPairing(request: WirelessTransferPairingRequest): WirelessTransferPairingStatus = synchronized(lock) {
        if (mode != WirelessTransferMode.DESKTOP) {
            return WirelessTransferPairingStatus(
                state = "denied",
                token = null,
                message = "当前为浏览器传输模式，不支持电脑配对"
            )
        }
        val existing = trustedComputers.firstOrNull { it.id == request.deviceId }
        if (existing != null && request.token != null && constantTimeEquals(existing.token, request.token)) {
            recordHeartbeatUnsafe(existing.id)
            val status = WirelessTransferPairingStatus(
                state = "approved",
                token = existing.token,
                message = "已信任此电脑"
            )
            pairingResults[request.requestId] = status
            return status
        }
        pendingPairings[request.requestId] = request
        val status = WirelessTransferPairingStatus(
            state = "pending",
            token = null,
            message = "等待手机确认连接"
        )
        pairingResults[request.requestId] = status
        onStateChanged?.invoke()
        status
    }

    fun pairingStatus(requestId: String): WirelessTransferPairingStatus = synchronized(lock) {
        pairingResults[requestId] ?: WirelessTransferPairingStatus(
            state = "denied",
            token = null,
            message = "配对请求不存在或已过期"
        )
    }

    fun approvePairing(requestId: String): WirelessTransferTrustedComputer? = synchronized(lock) {
        val req = pendingPairings.remove(requestId) ?: return null
        val saved = upsertTrustedComputerUnsafe(req.deviceId, req.name, req.platform)
        pairingResults[requestId] = WirelessTransferPairingStatus(
            state = "approved",
            token = saved.token,
            message = "手机已允许连接"
        )
        onStateChanged?.invoke()
        saved
    }

    fun denyPairing(requestId: String) = synchronized(lock) {
        if (pendingPairings.remove(requestId) != null) {
            pairingResults[requestId] = WirelessTransferPairingStatus(
                state = "denied",
                token = null,
                message = "手机已拒绝连接"
            )
            onStateChanged?.invoke()
        }
    }

    /**
     * 扫码反向握手专用：立即信任该电脑并返回持久化令牌。
     */
    fun approveScannedComputer(
        deviceId: String,
        name: String,
        platform: String
    ): String = synchronized(lock) {
        val saved = upsertTrustedComputerUnsafe(deviceId, name, platform)
        recordHeartbeatUnsafe(saved.id)
        onStateChanged?.invoke()
        saved.token
    }

    fun revokeComputer(deviceId: String) = synchronized(lock) {
        trustedComputers.removeAll { it.id == deviceId }
        trustedStore.saveAll(trustedComputers)
        lastHeartbeatByReceiverMs.remove(deviceId)
        historyStore.removeComputer(deviceId)
        val currentQueue = queueStore.snapshot()
        if (currentQueue != null && currentQueue.isActive && currentQueue.receiverId == deviceId) {
            queueStore.interrupt("已撤销该电脑权限，传输中断")
        }
        onStateChanged?.invoke()
    }

    fun createQueue(
        receiverId: String,
        selectedIds: List<String>,
        deviceId: String
    ): WirelessTransferQueue = synchronized(lock) {
        if (trustedComputers.none { it.id == receiverId }) {
            throw WirelessTransferException(403, "请先连接并信任目标电脑")
        }
        val idSet = selectedIds.map { it.lowercase() }.toSet()
        val chosen = allVideos.filter { it.id.lowercase() in idSet }.map { it.payload }
        val created = queueStore.create(deviceId = deviceId, receiverId = receiverId, videos = chosen)
        onStateChanged?.invoke()
        created
    }

    fun transferQueue(deviceId: String?, token: String?): WirelessTransferQueue? = synchronized(lock) {
        val receiver = requireDesktopAuthUnsafe(deviceId, token)
        queueStore.expireStalledAttempt(clockMs())
        queueStore.visibleTo(receiver.id)
    }

    fun claimQueue(
        queueId: String,
        requestId: String,
        deviceId: String?,
        token: String?
    ): WirelessTransferQueue = synchronized(lock) {
        val receiver = requireDesktopAuthUnsafe(deviceId, token)
        queueStore.expireStalledAttempt(clockMs())
        val claimed = queueStore.claim(queueId = queueId, receiverId = receiver.id, requestId = requestId)
        onStateChanged?.invoke()
        claimed
    }

    fun updateQueue(
        queueId: String,
        videoId: String,
        update: WirelessTransferProgress,
        deviceId: String?,
        token: String?
    ): WirelessTransferQueue = synchronized(lock) {
        val receiver = requireDesktopAuthUnsafe(deviceId, token)
        val updated = queueStore.progress(
            queueId = queueId,
            receiverId = receiver.id,
            videoId = videoId,
            update = update
        )
        if (update.state == "completed") {
            val matchedItem = updated.items.firstOrNull { it.video.id.equals(videoId, ignoreCase = true) }
            if (matchedItem != null) {
                val reused = update.message?.contains("复用") == true
                historyStore.recordCompleted(
                    receiverId = receiver.id,
                    videoId = matchedItem.video.id,
                    etag = matchedItem.video.etag,
                    reused = reused
                )
            }
        }
        onStateChanged?.invoke()
        updated
    }

    fun recordVideoReceived(
        videoId: String,
        etag: String,
        reused: Boolean,
        deviceId: String?,
        token: String?
    ) = synchronized(lock) {
        val receiver = requireDesktopAuthUnsafe(deviceId, token)
        if (etag.isBlank()) {
            throw WirelessTransferException(400, "缺少文件版本标识")
        }
        historyStore.recordCompleted(
            receiverId = receiver.id,
            videoId = videoId,
            etag = etag,
            reused = reused
        )
        onStateChanged?.invoke()
    }

    private fun requireDesktopAuthUnsafe(
        deviceId: String?,
        token: String?
    ): WirelessTransferTrustedComputer {
        if (mode != WirelessTransferMode.DESKTOP) {
            throw WirelessTransferException(403, "当前为浏览器传输模式")
        }
        val receiver = authenticateUnsafe(deviceId, token)
            ?: throw WirelessTransferException(401, "未授权电脑，请重新连接")
        recordHeartbeatUnsafe(receiver.id)
        return receiver
    }

    private fun authenticateUnsafe(
        deviceId: String?,
        token: String?
    ): WirelessTransferTrustedComputer? {
        if (deviceId.isNullOrBlank() || token.isNullOrBlank()) return null
        val match = trustedComputers.firstOrNull { it.id == deviceId } ?: return null
        return if (constantTimeEquals(match.token, token)) match else null
    }

    private fun upsertTrustedComputerUnsafe(
        deviceId: String,
        name: String,
        platform: String
    ): WirelessTransferTrustedComputer {
        val existing = trustedComputers.firstOrNull { it.id == deviceId }
        val token = existing?.token ?: generateToken()
        val entry = WirelessTransferTrustedComputer(
            id = deviceId,
            name = name.ifBlank { "LeapCam Studio" },
            platform = platform.ifBlank { "desktop" },
            token = token,
            approvedAt = Instant.now().toString()
        )
        trustedComputers.removeAll { it.id == deviceId }
        trustedComputers.add(0, entry)
        trustedStore.saveAll(trustedComputers)
        return entry
    }

    private fun recordHeartbeatUnsafe(receiverId: String) {
        lastHeartbeatByReceiverMs[receiverId] = clockMs()
    }

    private fun generateToken(): String {
        val bytes = ByteArray(32)
        random.nextBytes(bytes)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    private fun constantTimeEquals(a: String, b: String): Boolean {
        return MessageDigest.isEqual(a.toByteArray(Charsets.UTF_8), b.toByteArray(Charsets.UTF_8))
    }
}
