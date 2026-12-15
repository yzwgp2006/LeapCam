package com.leapcam.android.transfer

import com.leapcam.android.data.FileSecurityPolicy
import com.leapcam.android.data.LeapCamJson
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import java.io.File
import java.time.Instant
import java.util.UUID

/**
 * 传输清单持久化状态机：先原子落盘再生效；重启时将原 receiving 状态自动转为 interrupted。
 */
class WirelessTransferQueueStore(private val file: File) {
    private val lock = Any()
    private var queue: WirelessTransferQueue? = null
    private var lastProgressAtMs: Long = System.currentTimeMillis()

    init {
        if (file.exists()) {
            val text = file.readText(Charsets.UTF_8)
            if (text.isNotBlank()) {
                var loaded = LeapCamJson.decodeFromString<WirelessTransferQueue>(text)
                if (loaded.state == "receiving") {
                    loaded = loaded.copy(
                        state = "interrupted",
                        items = loaded.items.map { item ->
                            if (item.state == "downloading") {
                                item.copy(state = "pending", message = "上次接收已中断，恢复服务后继续")
                            } else {
                                item
                            }
                        }
                    )
                    saveUnsafe(loaded)
                } else {
                    queue = loaded
                }
            }
        }
    }

    fun snapshot(): WirelessTransferQueue? = synchronized(lock) { queue }

    fun create(
        deviceId: String,
        receiverId: String,
        videos: List<WirelessTransferVideoPayload>
    ): WirelessTransferQueue = synchronized(lock) {
        if (queue?.isActive == true) {
            throw WirelessTransferException(409, "请先继续或取消现有清单")
        }
        if (videos.isEmpty()) {
            throw WirelessTransferException(409, "请先选择视频")
        }
        val next = WirelessTransferQueue(
            queueId = UUID.randomUUID().toString(),
            deviceId = deviceId,
            receiverId = receiverId,
            createdAt = Instant.now().toString(),
            items = videos.map { WirelessTransferQueueItem(video = it) }
        )
        saveUnsafe(next)
        next
    }

    fun visibleTo(receiverId: String): WirelessTransferQueue? = synchronized(lock) {
        val current = queue
        if (current != null && current.receiverId != receiverId) {
            throw WirelessTransferException(403, "此清单发给另一台电脑")
        }
        current
    }

    fun claim(
        queueId: String,
        receiverId: String,
        requestId: String
    ): WirelessTransferQueue = synchronized(lock) {
        val current = visibleTo(receiverId)
        if (current == null || !current.queueId.equals(queueId, ignoreCase = true)) {
            throw WirelessTransferException(404, "发送清单不存在")
        }
        if (current.state == "cancelled") {
            throw WirelessTransferException(409, "清单已取消")
        }
        if (current.claimRequestId != null && current.claimRequestId.equals(requestId, ignoreCase = true)) {
            return current
        }
        if (current.state != "ready" && current.state != "interrupted") {
            throw WirelessTransferException(409, "当前清单不能建立新接收轮次")
        }
        val next = current.copy(
            state = "receiving",
            claimRequestId = requestId,
            attemptId = UUID.randomUUID().toString(),
            items = current.items.map { item ->
                if (item.state == "completed") item
                else item.copy(state = "pending", sequence = 0L, message = null)
            }
        )
        saveUnsafe(next)
        lastProgressAtMs = System.currentTimeMillis()
        next
    }

    fun progress(
        queueId: String,
        receiverId: String,
        videoId: String,
        update: WirelessTransferProgress
    ): WirelessTransferQueue = synchronized(lock) {
        val current = visibleTo(receiverId)
        if (current == null || !current.queueId.equals(queueId, ignoreCase = true)) {
            throw WirelessTransferException(404, "清单或视频不存在")
        }
        val index = current.items.indexOfFirst { it.video.id.equals(videoId, ignoreCase = true) }
        if (index < 0) {
            throw WirelessTransferException(404, "清单或视频不存在")
        }
        if (current.state == "cancelled" || current.attemptId == null || !current.attemptId.equals(update.attemptId, ignoreCase = true)) {
            throw WirelessTransferException(409, "接收轮次已失效")
        }
        val item = current.items[index]
        if (update.sequence <= item.sequence) {
            return current
        }
        if (current.state != "receiving" || item.state == "completed" || item.state == "failed") {
            throw WirelessTransferException(409, "此文件已结束，请在新轮次重试未完成项")
        }
        if (update.sequence <= 0L ||
            update.transferred < 0L ||
            update.transferred > item.video.fileSize ||
            update.state == "pending" ||
            (update.state != "downloading" && update.state != "completed" && update.state != "failed") ||
            (update.state == "completed" && update.transferred != item.video.fileSize)
        ) {
            throw WirelessTransferException(409, "接收进度与文件长度不一致")
        }
        val mutableItems = current.items.toMutableList()
        mutableItems[index] = item.copy(
            state = update.state,
            sequence = update.sequence,
            transferred = update.transferred,
            message = update.message?.take(500)
        )
        val nextState = when {
            update.state == "failed" -> "interrupted"
            mutableItems.all { it.state == "completed" } -> "completed"
            else -> current.state
        }
        val next = current.copy(state = nextState, items = mutableItems)
        saveUnsafe(next)
        lastProgressAtMs = System.currentTimeMillis()
        next
    }

    fun interrupt(message: String) = synchronized(lock) {
        val current = queue ?: return
        if (!current.isActive) return
        val next = current.copy(
            state = "interrupted",
            items = current.items.map { item ->
                if (item.state == "completed") item else item.copy(message = message)
            }
        )
        saveUnsafe(next)
    }

    fun expireStalledAttempt(nowMs: Long = System.currentTimeMillis(), timeoutMs: Long = 30_000L) = synchronized(lock) {
        if (queue?.state == "receiving" && nowMs - lastProgressAtMs > timeoutMs) {
            interrupt("电脑接收进度超过30秒未更新，请从电脑继续")
        }
    }

    fun cancel() = synchronized(lock) {
        val current = queue ?: return
        if (!current.isActive) return
        saveUnsafe(current.copy(state = "cancelled"))
    }

    private fun saveUnsafe(next: WirelessTransferQueue) {
        FileSecurityPolicy.atomicWriteText(file, LeapCamJson.encodeToString(next))
        queue = next
    }
}

/**
 * 按目标电脑维度持久化已传成功记录（wireless-transfer-history.json）。
 */
class WirelessTransferHistoryStore(private val file: File) {
    @Serializable
    private data class FilePayload(
        val entries: Map<String, Map<String, WirelessTransferHistoryEntry>> = emptyMap()
    )

    private val lock = Any()
    private var entries: MutableMap<String, MutableMap<String, WirelessTransferHistoryEntry>> = mutableMapOf()

    init {
        if (file.exists()) {
            val text = file.readText(Charsets.UTF_8)
            if (text.isNotBlank()) {
                val loaded = LeapCamJson.decodeFromString<FilePayload>(text).entries
                loaded.forEach { (receiverId, videos) ->
                    entries[receiverId] = videos.toMutableMap()
                }
            }
        }
    }

    fun snapshot(): Map<String, Map<String, WirelessTransferHistoryEntry>> = synchronized(lock) {
        entries.mapValues { (_, v) -> v.toMap() }
    }

    fun isTransferred(receiverId: String, videoId: String, etag: String): Boolean = synchronized(lock) {
        entries[receiverId]?.get(videoId.lowercase())?.etag == etag
    }

    fun recordCompleted(
        receiverId: String,
        videoId: String,
        etag: String,
        reused: Boolean,
        atIso: String = Instant.now().toString()
    ): Map<String, Map<String, WirelessTransferHistoryEntry>> = synchronized(lock) {
        val perComputer = entries.getOrPut(receiverId) { mutableMapOf() }
        val key = videoId.lowercase()
        val existing = perComputer[key]
        if (existing != null && existing.etag == etag) {
            return snapshot()
        }
        perComputer[key] = WirelessTransferHistoryEntry(
            etag = etag,
            transferredAt = atIso,
            reused = reused
        )
        saveUnsafe()
        snapshot()
    }

    fun removeComputer(receiverId: String): Map<String, Map<String, WirelessTransferHistoryEntry>> = synchronized(lock) {
        entries.remove(receiverId)
        saveUnsafe()
        snapshot()
    }

    private fun saveUnsafe() {
        val payload = FilePayload(entries = entries.mapValues { (_, v) -> v.toMap() })
        FileSecurityPolicy.atomicWriteText(file, LeapCamJson.encodeToString(payload))
    }
}

/**
 * 可信电脑令牌存储（抽象接口，便于单测使用文件存储、真机可叠加 Android Keystore 加密）。
 */
interface TrustedComputerStore {
    fun loadAll(): List<WirelessTransferTrustedComputer>
    fun saveAll(computers: List<WirelessTransferTrustedComputer>)
}

class FileTrustedComputerStore(private val file: File) : TrustedComputerStore {
    @Serializable
    private data class Payload(val computers: List<WirelessTransferTrustedComputer> = emptyList())

    private val lock = Any()

    override fun loadAll(): List<WirelessTransferTrustedComputer> = synchronized(lock) {
        if (!file.exists()) return emptyList()
        val text = file.readText(Charsets.UTF_8)
        if (text.isBlank()) return emptyList()
        LeapCamJson.decodeFromString<Payload>(text).computers
    }

    override fun saveAll(computers: List<WirelessTransferTrustedComputer>) = synchronized(lock) {
        FileSecurityPolicy.atomicWriteText(file, LeapCamJson.encodeToString(Payload(computers)))
    }
}
