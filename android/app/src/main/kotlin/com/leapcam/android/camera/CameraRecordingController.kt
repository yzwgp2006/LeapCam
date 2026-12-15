package com.leapcam.android.camera

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.video.FallbackStrategy
import androidx.camera.video.FileOutputOptions
import androidx.camera.video.Quality
import androidx.camera.video.QualitySelector
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.leapcam.android.data.HighlightMarker
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.transfer.WirelessTransferManager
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
import java.util.UUID
import java.util.concurrent.TimeUnit

data class CameraUiState(
    val settings: CameraSettings = CameraSettings(),
    val isCameraReady: Boolean = false,
    val isRecording: Boolean = false,
    val isFinalizing: Boolean = false,
    val isPreRecordingActive: Boolean = false,
    val bufferedPreRecordSeconds: Double = 0.0,
    val recordingElapsedSeconds: Double = 0.0,
    val activeMarkerCount: Int = 0,
    val isTorchOn: Boolean = false,
    val isFocusLocked: Boolean = false,
    val focusPointNormalized: Pair<Float, Float>? = null,
    val minZoomRatio: Float = 1.0f,
    val maxZoomRatio: Float = 4.0f,
    val currentZoomRatio: Float = 1.0f,
    val remainingDurationText: String = "约可录 --",
    val freeStorageBytes: Long = 0L,
    val toastMessage: String? = null,
    val errorMessage: String? = null
)

/**
 * 相机采集与环形分段回溯预录制总控：
 * - 空闲且开启回溯时，自动循环录制 5s 缓存分段并按上限裁剪；
 * - 按下快门后将环形缓冲分段冻结为本次回溯前缀，继续录制正式分段并记录精彩标记时间轴偏移；
 * - 停止录像后无损拼接并入库 RecordingRepository，立即刷新媒体库。
 */
class CameraRecordingController(
    private val appContext: Context,
    private val transferManager: WirelessTransferManager
) {
    private val settingsStore = CameraSettingsStore(appContext)
    private val storageEstimator = StorageEstimator()
    private val ringDir = File(appContext.cacheDir, "leapcam_prerecord_ring").apply { mkdirs() }
    private val activeDir = File(appContext.cacheDir, "leapcam_active_rec").apply { mkdirs() }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val ringSegments = mutableListOf<RollbackRingPlanner.BufferedSegment>()
    private val activeMarkers = mutableListOf<HighlightMarker>()

    private var cameraProvider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var videoCapture: VideoCapture<Recorder>? = null
    private var currentRecording: Recording? = null
    private var ringLoopJob: Job? = null
    private var timerJob: Job? = null
    private var storageJob: Job? = null

    private var activeMainFile: File? = null
    private var frozenPreRecordSegments: List<RollbackRingPlanner.BufferedSegment> = emptyList()
    private var frozenPreRecordSeconds: Double = 0.0
    private var recordingStartedAtMs: Long = 0L

    private val _uiState = MutableStateFlow(CameraUiState(settings = settingsStore.load()))
    val uiState: StateFlow<CameraUiState> = _uiState.asStateFlow()

    init {
        clearDirectory(ringDir)
        clearDirectory(activeDir)
        startStorageTicker()
    }

    fun updateSettings(transform: (CameraSettings) -> CameraSettings) {
        val next = transform(_uiState.value.settings)
        settingsStore.save(next)
        _uiState.update { it.copy(settings = next) }
        applyZoomPreset(next.lensPreset)
        if (!_uiState.value.isRecording && _uiState.value.isCameraReady) {
            if (next.preRecordSeconds > 0) {
                startPreRecordRingIfNeeded()
            } else {
                stopPreRecordRing(clearFiles = true)
            }
        }
        refreshStorageEstimate()
    }

    fun bindCamera(lifecycleOwner: LifecycleOwner, previewView: PreviewView) {
        val future = ProcessCameraProvider.getInstance(appContext)
        future.addListener({
            runCatching {
                val provider = future.get()
                cameraProvider = provider
                val settings = _uiState.value.settings
                val quality = when (settings.resolution) {
                    VideoResolution.UHD_4K -> Quality.UHD
                    VideoResolution.FHD_1080P -> Quality.FHD
                }
                val qualitySelector = QualitySelector.fromOrderedList(
                    listOf(quality, Quality.FHD, Quality.HD),
                    FallbackStrategy.lowerQualityOrHigherThan(Quality.HD)
                )
                val recorder = Recorder.Builder()
                    .setQualitySelector(qualitySelector)
                    .build()
                val capture = VideoCapture.withOutput(recorder)
                val preview = Preview.Builder().build().also {
                    it.surfaceProvider = previewView.surfaceProvider
                }

                provider.unbindAll()
                val boundCamera = provider.bindToLifecycle(
                    lifecycleOwner,
                    CameraSelector.DEFAULT_BACK_CAMERA,
                    preview,
                    capture
                )
                camera = boundCamera
                videoCapture = capture

                val zoomState = boundCamera.cameraInfo.zoomState.value
                val minZ = zoomState?.minZoomRatio ?: 1.0f
                val maxZ = zoomState?.maxZoomRatio ?: 4.0f
                val targetZ = RollbackRingPlanner.clampZoom(settings.lensPreset.targetZoom, minZ, maxZ)
                boundCamera.cameraControl.setZoomRatio(targetZ)

                _uiState.update {
                    it.copy(
                        isCameraReady = true,
                        minZoomRatio = minZ,
                        maxZoomRatio = maxZ,
                        currentZoomRatio = targetZ,
                        errorMessage = null
                    )
                }
                if (settings.preRecordSeconds > 0 && !_uiState.value.isRecording) {
                    startPreRecordRingIfNeeded()
                }
            }.onFailure { err ->
                _uiState.update { it.copy(errorMessage = "初始化相机失败：${err.message}") }
            }
        }, ContextCompat.getMainExecutor(appContext))
    }

    fun unbindCamera() {
        stopPreRecordRing(clearFiles = false)
        if (_uiState.value.isRecording) {
            stopRecording()
        }
        runCatching { cameraProvider?.unbindAll() }
        camera = null
        videoCapture = null
        _uiState.update { it.copy(isCameraReady = false, isTorchOn = false) }
    }

    fun applyZoomPreset(preset: LensPreset) {
        val current = _uiState.value
        val updatedSettings = current.settings.copy(lensPreset = preset)
        settingsStore.save(updatedSettings)
        val clamped = RollbackRingPlanner.clampZoom(preset.targetZoom, current.minZoomRatio, current.maxZoomRatio)
        camera?.cameraControl?.setZoomRatio(clamped)
        _uiState.update { it.copy(settings = updatedSettings, currentZoomRatio = clamped) }
    }

    fun toggleTorch() {
        val cam = camera ?: return
        val next = !_uiState.value.isTorchOn
        cam.cameraControl.enableTorch(next)
        _uiState.update { it.copy(isTorchOn = next) }
    }

    fun tapToFocus(previewView: PreviewView, x: Float, y: Float) {
        // 锁定焦距/曝光期间禁止点屏误解锁（对齐 iOS 实测修复）
        if (_uiState.value.isFocusLocked) return
        val cam = camera ?: return
        val point = previewView.meteringPointFactory.createPoint(x, y)
        val action = FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
            .setAutoCancelDuration(3, TimeUnit.SECONDS)
            .build()
        cam.cameraControl.startFocusAndMetering(action)
        val nx = (x / previewView.width.coerceAtLeast(1)).coerceIn(0.08f, 0.92f)
        val ny = (y / previewView.height.coerceAtLeast(1)).coerceIn(0.12f, 0.88f)
        _uiState.update { it.copy(focusPointNormalized = nx to ny) }
    }

    fun toggleFocusLock(previewView: PreviewView) {
        val cam = camera ?: return
        val nextLocked = !_uiState.value.isFocusLocked
        if (nextLocked) {
            val (nx, ny) = _uiState.value.focusPointNormalized ?: (0.5f to 0.5f)
            val point = previewView.meteringPointFactory.createPoint(
                nx * previewView.width.coerceAtLeast(1),
                ny * previewView.height.coerceAtLeast(1)
            )
            val action = FocusMeteringAction.Builder(point, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
                .disableAutoCancel()
                .build()
            cam.cameraControl.startFocusAndMetering(action)
            _uiState.update {
                it.copy(
                    isFocusLocked = true,
                    focusPointNormalized = nx to ny,
                    toastMessage = "已锁定焦距与曝光"
                )
            }
        } else {
            cam.cameraControl.cancelFocusAndMetering()
            _uiState.update {
                it.copy(
                    isFocusLocked = false,
                    focusPointNormalized = null,
                    toastMessage = "已恢复自动对焦"
                )
            }
        }
    }

    fun clearToast() {
        _uiState.update { it.copy(toastMessage = null) }
    }

    fun toggleRecording() {
        if (_uiState.value.isFinalizing) return
        if (_uiState.value.isRecording) {
            stopRecording()
        } else {
            startRecording()
        }
    }

    fun addHighlightMarker() {
        if (!_uiState.value.isRecording) return
        val elapsed = ((System.currentTimeMillis() - recordingStartedAtMs).coerceAtLeast(0L)) / 1000.0
        val offset = RollbackRingPlanner.computeMarkerOffset(frozenPreRecordSeconds, elapsed)
        activeMarkers.add(HighlightMarker(offset = offset))
        _uiState.update {
            it.copy(
                activeMarkerCount = activeMarkers.size,
                toastMessage = "已标记 #${activeMarkers.size}"
            )
        }
    }

    private fun startPreRecordRingIfNeeded() {
        val preSec = _uiState.value.settings.preRecordSeconds
        if (preSec <= 0 || videoCapture == null || _uiState.value.isRecording) return
        if (ringLoopJob?.isActive == true) return

        ringLoopJob = scope.launch {
            _uiState.update { it.copy(isPreRecordingActive = true) }
            while (isActive && !_uiState.value.isRecording && _uiState.value.settings.preRecordSeconds > 0) {
                val segFile = File(ringDir, "ring_${System.currentTimeMillis()}.mp4")
                val rec = startCameraXFileRecording(segFile) { finalizedOk ->
                    if (finalizedOk && segFile.exists() && segFile.length() > 0L) {
                        val dur = Mp4SegmentStitcher.probeDurationSeconds(segFile)
                            .takeIf { it > 0.2 } ?: RollbackRingPlanner.SEGMENT_DURATION_SECONDS.toDouble()
                        ringSegments.add(
                            RollbackRingPlanner.BufferedSegment(segFile, dur, System.currentTimeMillis())
                        )
                        val (keep, drop) = RollbackRingPlanner.prune(ringSegments, _uiState.value.settings.preRecordSeconds)
                        ringSegments.clear()
                        ringSegments.addAll(keep)
                        drop.forEach { it.file.delete() }
                        _uiState.update {
                            it.copy(bufferedPreRecordSeconds = ringSegments.sumOf { s -> s.durationSeconds })
                        }
                    } else {
                        segFile.delete()
                    }
                } ?: break
                currentRecording = rec
                delay(RollbackRingPlanner.SEGMENT_DURATION_SECONDS * 1000L)
                if (!_uiState.value.isRecording) {
                    runCatching { rec.stop() }
                    delay(250L)
                }
            }
            _uiState.update { it.copy(isPreRecordingActive = false) }
        }
    }

    private fun stopPreRecordRing(clearFiles: Boolean) {
        ringLoopJob?.cancel()
        ringLoopJob = null
        if (!_uiState.value.isRecording) {
            runCatching { currentRecording?.stop() }
            currentRecording = null
        }
        if (clearFiles) {
            ringSegments.forEach { it.file.delete() }
            ringSegments.clear()
            _uiState.update { it.copy(isPreRecordingActive = false, bufferedPreRecordSeconds = 0.0) }
        }
    }

    private fun startRecording() {
        val capture = videoCapture ?: return
        // 停止正在循环的预录分段，并把已落盘的分段冻结给本次正式录像
        ringLoopJob?.cancel()
        ringLoopJob = null
        runCatching { currentRecording?.stop() }
        currentRecording = null

        frozenPreRecordSegments = ringSegments.filter { it.file.exists() && it.file.length() > 0L }
        ringSegments.clear()
        frozenPreRecordSeconds = frozenPreRecordSegments.sumOf { it.durationSeconds }
        activeMarkers.clear()

        val mainFile = File(activeDir, "active_${UUID.randomUUID()}.mp4")
        activeMainFile = mainFile
        recordingStartedAtMs = System.currentTimeMillis()

        val rec = startCameraXFileRecording(mainFile) { ok ->
            finalizeRecording(ok, mainFile)
        }
        if (rec == null) {
            _uiState.update { it.copy(errorMessage = "无法启动录像，请检查相机和麦克风权限") }
            return
        }
        currentRecording = rec
        _uiState.update {
            it.copy(
                isRecording = true,
                isPreRecordingActive = false,
                recordingElapsedSeconds = 0.0,
                activeMarkerCount = 0,
                errorMessage = null
            )
        }
        timerJob?.cancel()
        timerJob = scope.launch {
            while (isActive && _uiState.value.isRecording) {
                val elapsed = (System.currentTimeMillis() - recordingStartedAtMs) / 1000.0
                _uiState.update { it.copy(recordingElapsedSeconds = elapsed) }
                delay(250L)
            }
        }
        // Keep reference active until finalize
        capture.toString()
    }

    private fun stopRecording() {
        timerJob?.cancel()
        timerJob = null
        _uiState.update { it.copy(isRecording = false, isFinalizing = true) }
        runCatching { currentRecording?.stop() }
        currentRecording = null
    }

    private fun finalizeRecording(mainOk: Boolean, mainFile: File) {
        val segmentsToStitch = frozenPreRecordSegments.map { it.file } +
            if (mainOk && mainFile.exists() && mainFile.length() > 0L) listOf(mainFile) else emptyList()
        val capturedMarkers = activeMarkers.toList()
        val preDuration = frozenPreRecordSeconds
        val settings = _uiState.value.settings
        frozenPreRecordSegments = emptyList()
        frozenPreRecordSeconds = 0.0
        activeMarkers.clear()

        scope.launch {
            val savedResult = withContext(Dispatchers.IO) {
                runCatching {
                    require(segmentsToStitch.isNotEmpty()) { "未生成有效视频内容" }
                    val id = UUID.randomUUID().toString()
                    val finalVideoName = "$id.mp4"
                    val finalVideoFile = File(transferManager.repository.videoDirectory, finalVideoName)
                    val stitch = Mp4SegmentStitcher.stitch(segmentsToStitch, finalVideoFile)

                    val thumbName = "$id.jpg"
                    val thumbFile = File(transferManager.repository.thumbnailDirectory, thumbName)
                    val hasThumb = Mp4SegmentStitcher.generateThumbnail(finalVideoFile, thumbFile)

                    val meta = RecordingMetadata(
                        id = id,
                        fileName = finalVideoName,
                        thumbnailFileName = if (hasThumb) thumbName else null,
                        createdAt = Instant.now().toString(),
                        duration = stitch.durationSeconds,
                        fileSize = stitch.fileSize,
                        resolution = settings.resolution.label,
                        fps = settings.fps,
                        preRecordDuration = preDuration,
                        markers = capturedMarkers
                    )
                    transferManager.repository.saveRecording(meta)
                }.also {
                    segmentsToStitch.forEach { f -> f.delete() }
                }
            }

            savedResult.onSuccess {
                transferManager.refreshState()
                _uiState.update {
                    it.copy(
                        isFinalizing = false,
                        bufferedPreRecordSeconds = 0.0,
                        recordingElapsedSeconds = 0.0,
                        activeMarkerCount = 0,
                        toastMessage = "已保存到媒体库"
                    )
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        isFinalizing = false,
                        errorMessage = "保存录像失败：${err.message}"
                    )
                }
            }

            if (_uiState.value.settings.preRecordSeconds > 0 && _uiState.value.isCameraReady) {
                startPreRecordRingIfNeeded()
            }
        }
    }

    private fun startCameraXFileRecording(
        outputFile: File,
        onFinalized: (Boolean) -> Unit
    ): Recording? {
        val capture = videoCapture ?: return null
        val hasAudio = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        val options = FileOutputOptions.Builder(outputFile).build()
        var pending = capture.output.prepareRecording(appContext, options)
        if (hasAudio) {
            pending = pending.withAudioEnabled()
        }
        return runCatching {
            pending.start(ContextCompat.getMainExecutor(appContext)) { event ->
                if (event is VideoRecordEvent.Finalize) {
                    onFinalized(!event.hasError())
                }
            }
        }.getOrNull()
    }

    private fun refreshStorageEstimate() {
        val bytes = storageEstimator.estimateAvailableBytes(transferManager.repository.rootDir)
        val settings = _uiState.value.settings
        val remaining = storageEstimator.updateRemainingSeconds(bytes, settings.resolution, settings.fps)
        _uiState.update {
            it.copy(
                freeStorageBytes = bytes,
                remainingDurationText = StorageEstimator.formatRemainingChinese(remaining)
            )
        }
    }

    private fun startStorageTicker() {
        storageJob?.cancel()
        storageJob = scope.launch {
            while (isActive) {
                refreshStorageEstimate()
                delay(5_000L)
            }
        }
    }

    private fun clearDirectory(dir: File) {
        dir.listFiles()?.forEach { it.delete() }
    }

    fun release() {
        storageJob?.cancel()
        timerJob?.cancel()
        stopPreRecordRing(clearFiles = true)
        clearDirectory(activeDir)
        scope.cancel()
    }
}
