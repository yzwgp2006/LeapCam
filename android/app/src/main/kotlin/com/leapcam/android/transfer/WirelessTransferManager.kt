package com.leapcam.android.transfer

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.provider.MediaStore
import com.leapcam.android.data.FileSecurityPolicy
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.data.RecordingRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID

data class WirelessTransferUiState(
    val recordings: List<RecordingMetadata> = emptyList(),
    val trustedComputers: List<WirelessTransferTrustedComputer> = emptyList(),
    val activeComputerId: String? = null,
    val pendingPairings: List<WirelessTransferPairingDisplay> = emptyList(),
    val isServerRunning: Boolean = false,
    val serverMode: WirelessTransferMode? = null,
    val serverUrl: String? = null,
    val isComputerConnected: Boolean = false,
    val connectedTargetHint: String? = null,
    val activeQueue: WirelessTransferQueue? = null,
    val historyByComputer: Map<String, Map<String, WirelessTransferHistoryEntry>> = emptyMap(),
    val statusMessage: String? = null,
    val errorMessage: String? = null
) {
    val activeComputer: WirelessTransferTrustedComputer?
        get() = trustedComputers.firstOrNull { it.id == activeComputerId } ?: trustedComputers.firstOrNull()
}

object MediaLibraryLogic {
    data class DateGroup(val date: LocalDate, val recordings: List<RecordingMetadata>)

    fun groupByLocalDate(
        recordings: List<RecordingMetadata>,
        zoneId: ZoneId = ZoneId.systemDefault()
    ): List<DateGroup> {
        return recordings
            .groupBy { rec ->
                runCatching { Instant.parse(rec.createdAt).atZone(zoneId).toLocalDate() }
                    .getOrElse { LocalDate.of(1970, 1, 1) }
            }
            .entries
            .sortedByDescending { it.key }
            .map { (date, items) ->
                DateGroup(
                    date = date,
                    recordings = items.sortedWith(
                        compareByDescending<RecordingMetadata> { it.createdAt }.thenBy { it.id }
                    )
                )
            }
    }

    /**
     * 将已勾选视频拆分为 (未传给当前电脑, 已传给当前电脑)。
     */
    fun partitionSelection(
        selectedIds: Set<String>,
        recordings: List<RecordingMetadata>,
        etagProvider: (RecordingMetadata) -> String?,
        transferredMap: Map<String, WirelessTransferHistoryEntry>
    ): Pair<List<String>, List<String>> {
        val unsent = mutableListOf<String>()
        val duplicated = mutableListOf<String>()
        for (rec in recordings) {
            if (rec.id !in selectedIds) continue
            val etag = etagProvider(rec)
            val prev = transferredMap[rec.id.lowercase()]
            if (etag != null && prev != null && prev.etag == etag) {
                duplicated.add(rec.id)
            } else {
                unsent.add(rec.id)
            }
        }
        return unsent to duplicated
    }

    fun formatDuration(seconds: Double): String {
        val total = seconds.toLong().coerceAtLeast(0L)
        val mins = total / 60L
        val secs = total % 60L
        return String.format("%02d:%02d", mins, secs)
    }

    fun formatFileSize(bytes: Long): String {
        return when {
            bytes >= 1024L * 1024L * 1024L -> String.format("%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0))
            bytes >= 1024L * 1024L -> String.format("%.1f MB", bytes / (1024.0 * 1024.0))
            bytes >= 1024L -> String.format("%.0f KB", bytes / 1024.0)
            else -> "$bytes B"
        }
    }
}

/**
 * 贯穿全应用的无线传输与媒体库总控：管理本地仓储、内嵌 HTTP v2 服务、NSD 广播、扫码直连与相册导出。
 */
class WirelessTransferManager(private val appContext: Context) {
    private val prefs = appContext.getSharedPreferences("leapcam_prefs", Context.MODE_PRIVATE)
    private val dataRoot = File(appContext.filesDir, "leapcam_media")
    val repository = RecordingRepository(dataRoot)
    private val queueStore = WirelessTransferQueueStore(File(dataRoot, "wireless-send-queue.json"))
    private val historyStore = WirelessTransferHistoryStore(File(dataRoot, "wireless-transfer-history.json"))
    private val trustedStore = FileTrustedComputerStore(File(dataRoot, "trusted-computers.json"))
    private val nsdAdvertiser = NsdAdvertiser(appContext)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var access: WirelessTransferAccessController? = null
    private var server: WirelessTransferHttpServer? = null
    private var heartbeatJob: Job? = null

    val deviceId: String = prefs.getString("device_id", null) ?: UUID.randomUUID().toString().also {
        prefs.edit().putString("device_id", it).apply()
    }

    val deviceName: String
        get() = Build.MODEL?.takeIf { it.isNotBlank() } ?: "LeapCam Android"

    private val _uiState = MutableStateFlow(WirelessTransferUiState())
    val uiState: StateFlow<WirelessTransferUiState> = _uiState.asStateFlow()

    init {
        refreshState()
        startHeartbeatTicker()
    }

    fun refreshState() {
        val recs = repository.listRecordings()
        val trusted = access?.trustedComputersSnapshot() ?: trustedStore.loadAll()
        val savedActive = prefs.getString("active_computer_id", null)
        val activeId = trusted.firstOrNull { it.id == savedActive }?.id ?: trusted.firstOrNull()?.id
        val currentQueue = queueStore.snapshot()
        val history = historyStore.snapshot()
        val runningAccess = access
        val connected = runningAccess?.isComputerConnected(activeId) ?: false

        _uiState.update { prev ->
            prev.copy(
                recordings = recs,
                trustedComputers = trusted,
                activeComputerId = activeId,
                pendingPairings = runningAccess?.pendingPairingsSnapshot().orEmpty(),
                isServerRunning = server != null && (server?.boundPort ?: 0) > 0,
                serverMode = runningAccess?.mode,
                isComputerConnected = connected,
                activeQueue = currentQueue,
                historyByComputer = history
            )
        }
    }

    fun etagFor(recording: RecordingMetadata): String? {
        val file = repository.videoFile(recording) ?: return null
        return FileSecurityPolicy.entityTag(file)
    }

    fun isTransferredToActive(recording: RecordingMetadata): Boolean {
        val activeId = _uiState.value.activeComputer?.id ?: return false
        val etag = etagFor(recording) ?: return false
        return _uiState.value.historyByComputer[activeId]?.get(recording.id.lowercase())?.etag == etag
    }

    fun clearNotices() {
        _uiState.update { it.copy(statusMessage = null, errorMessage = null) }
    }

    fun setActiveComputer(receiverId: String) {
        prefs.edit().putString("active_computer_id", receiverId).apply()
        refreshState()
    }

    fun deleteRecording(id: String): Boolean {
        val queue = queueStore.snapshot()
        if (queue != null && queue.isActive && queue.items.any { it.video.id.equals(id, ignoreCase = true) }) {
            _uiState.update { it.copy(errorMessage = "该视频正在传输队列中，请先取消或等待传输完成") }
            return false
        }
        val deleted = repository.deleteRecording(id)
        if (deleted) {
            access?.removeVideoFromSnapshots(id)
            refreshState()
        }
        return deleted
    }

    fun startDesktopService(): Result<String> {
        return startServer(WirelessTransferMode.DESKTOP, emptyList())
    }

    fun startBrowserService(selectedIds: List<String>): Result<String> {
        return startServer(WirelessTransferMode.BROWSER, selectedIds)
    }

    private fun startServer(mode: WirelessTransferMode, browserSelectedIds: List<String>): Result<String> {
        return runCatching {
            val recs = repository.listRecordings()
            val allCatalog = WirelessTransferVideo.makeCatalog(recs, repository)
            val browserCatalog = if (mode == WirelessTransferMode.BROWSER) {
                val idSet = browserSelectedIds.map { it.lowercase() }.toSet()
                allCatalog.filter { it.id.lowercase() in idSet }
            } else {
                emptyList()
            }

            val existing = access
            if (existing != null && existing.mode == mode && server != null && (server?.boundPort ?: 0) > 0) {
                existing.updateCatalogs(browserCatalog, allCatalog)
                val url = _uiState.value.serverUrl ?: buildBaseUrl(server!!.boundPort)
                refreshState()
                return@runCatching url
            }

            stopServiceInternal(interruptQueue = false)

            val controller = WirelessTransferAccessController(
                mode = mode,
                initialBrowserVideos = browserCatalog,
                initialAllVideos = allCatalog,
                queueStore = queueStore,
                historyStore = historyStore,
                trustedStore = trustedStore
            ).apply {
                onStateChanged = { scope.launch { refreshState() } }
            }
            val preferredPort = prefs.getInt("last_server_port", 0)
            val httpServer = WirelessTransferHttpServer(
                access = controller,
                deviceId = deviceId,
                deviceName = deviceName,
                preferredPort = preferredPort
            )
            val boundPort = httpServer.start()
            prefs.edit().putInt("last_server_port", boundPort).apply()

            access = controller
            server = httpServer
            if (mode == WirelessTransferMode.DESKTOP) {
                nsdAdvertiser.register(deviceName, boundPort, deviceId)
            }
            val baseUrl = buildBaseUrl(boundPort)
            _uiState.update {
                it.copy(
                    isServerRunning = true,
                    serverMode = mode,
                    serverUrl = baseUrl,
                    errorMessage = null
                )
            }
            refreshState()
            baseUrl
        }.onFailure { err ->
            _uiState.update { it.copy(errorMessage = err.message ?: "启动局域网传输服务失败") }
        }
    }

    fun stopService() {
        stopServiceInternal(interruptQueue = true)
        _uiState.update {
            it.copy(
                isServerRunning = false,
                serverMode = null,
                serverUrl = null,
                isComputerConnected = false,
                statusMessage = "已停止局域网传输服务"
            )
        }
        refreshState()
    }

    private fun stopServiceInternal(interruptQueue: Boolean) {
        nsdAdvertiser.unregister()
        server?.stop()
        server = null
        access = null
        if (interruptQueue) {
            queueStore.interrupt("手机已停止传输服务，恢复后可继续")
        }
    }

    fun sendToComputer(receiverId: String, selectedIds: List<String>): Result<WirelessTransferQueue> {
        return runCatching {
            if (selectedIds.isEmpty()) throw WirelessTransferException(400, "请先选择视频")
            startDesktopService().getOrThrow()
            val controller = access ?: throw WirelessTransferException(500, "传输服务未就绪")
            setActiveComputer(receiverId)
            val queue = controller.createQueue(receiverId, selectedIds, deviceId)
            refreshState()
            queue
        }.onFailure { err ->
            _uiState.update { it.copy(errorMessage = err.message ?: "创建发送清单失败") }
        }
    }

    fun handleScannedQr(
        rawQr: String,
        pendingSelectedIds: List<String>,
        onResult: (Result<DesktopHandshakeResponse>) -> Unit
    ) {
        scope.launch {
            val result = runCatching {
                val qr = DesktopPairingQRPayload.parse(rawQr)
                val baseUrl = startDesktopService().getOrThrow()
                val controller = access ?: throw WirelessTransferException(500, "传输服务未就绪")
                val token = controller.approveScannedComputer(
                    deviceId = qr.receiverId,
                    name = qr.receiverName,
                    platform = qr.platform
                )
                setActiveComputer(qr.receiverId)

                val queueId = if (pendingSelectedIds.isNotEmpty() && queueStore.snapshot()?.isActive != true) {
                    controller.createQueue(qr.receiverId, pendingSelectedIds, deviceId).queueId
                } else {
                    queueStore.snapshot()?.takeIf { it.isActive && it.receiverId == qr.receiverId }?.queueId
                }

                val resp = DesktopPairingHandshakeClient.sendHandshake(
                    endpoint = qr.endpoint,
                    request = DesktopHandshakeRequest(
                        code = qr.code,
                        phoneDeviceId = deviceId,
                        phoneName = deviceName,
                        phonePlatform = "android",
                        phoneBaseUrl = baseUrl,
                        token = token,
                        queueId = queueId
                    )
                )
                val targetHint = listOfNotNull(resp.collectionName, resp.folderRelPath?.takeIf { it.isNotBlank() })
                    .joinToString(" / ")
                    .ifBlank { null }
                _uiState.update {
                    it.copy(
                        connectedTargetHint = targetHint,
                        statusMessage = "已连接 ${resp.receiverName}" + (targetHint?.let { h -> "（目标：$h）" } ?: ""),
                        errorMessage = null
                    )
                }
                refreshState()
                resp
            }.onFailure { err ->
                _uiState.update { it.copy(errorMessage = err.message ?: "扫码连接电脑失败") }
            }
            onResult(result)
        }
    }

    fun approvePairing(requestId: String) {
        val approved = access?.approvePairing(requestId)
        if (approved != null) {
            setActiveComputer(approved.id)
            _uiState.update { it.copy(statusMessage = "已信任 ${approved.name}") }
        }
        refreshState()
    }

    fun denyPairing(requestId: String) {
        access?.denyPairing(requestId)
        refreshState()
    }

    fun revokeComputer(receiverId: String) {
        if (access != null) {
            access?.revokeComputer(receiverId)
        } else {
            val remaining = trustedStore.loadAll().filterNot { it.id == receiverId }
            trustedStore.saveAll(remaining)
            historyStore.removeComputer(receiverId)
        }
        refreshState()
    }

    fun cancelActiveQueue() {
        queueStore.cancel()
        refreshState()
    }

    fun exportToGallery(recording: RecordingMetadata, onDone: (Result<String>) -> Unit) {
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                runCatching {
                    val srcFile = repository.videoFile(recording)
                        ?: throw IllegalStateException("找不到原视频文件")
                    val displayName = FileSecurityPolicy.downloadFileName(
                        id = recording.id,
                        createdAtIso = recording.createdAt,
                        resolution = recording.resolution,
                        fps = recording.fps,
                        originalFileName = recording.fileName
                    )
                    val values = ContentValues().apply {
                        put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                        put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                        put(MediaStore.Video.Media.RELATIVE_PATH, "Movies/LeapCam")
                        put(MediaStore.Video.Media.IS_PENDING, 1)
                    }
                    val resolver = appContext.contentResolver
                    val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                        ?: throw IllegalStateException("无法写入系统相册")
                    try {
                        resolver.openOutputStream(uri)?.use { out ->
                            srcFile.inputStream().use { input -> input.copyTo(out, 64 * 1024) }
                        } ?: throw IllegalStateException("无法打开相册输出流")
                        values.clear()
                        values.put(MediaStore.Video.Media.IS_PENDING, 0)
                        resolver.update(uri, values, null, null)
                        "已导出到系统相册 Movies/LeapCam"
                    } catch (t: Throwable) {
                        resolver.delete(uri, null, null)
                        throw t
                    }
                }
            }
            onDone(res)
        }
    }

    private fun buildBaseUrl(port: Int): String {
        val ip = LanNetworkUtils.detectLocalIpv4() ?: "127.0.0.1"
        return "http://$ip:$port"
    }

    private fun startHeartbeatTicker() {
        heartbeatJob?.cancel()
        heartbeatJob = scope.launch {
            while (isActive) {
                delay(2_000L)
                queueStore.expireStalledAttempt()
                if (server != null) {
                    refreshState()
                }
            }
        }
    }

    fun release() {
        heartbeatJob?.cancel()
        stopServiceInternal(interruptQueue = true)
        scope.cancel()
    }
}
