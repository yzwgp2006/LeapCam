package com.leapcam.android.ui.camera

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.view.WindowManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BookmarkAdd
import androidx.compose.material.icons.outlined.CenterFocusStrong
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.FlashlightOn
import androidx.compose.material.icons.outlined.History
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.leapcam.android.camera.CameraRecordingController
import com.leapcam.android.camera.LensPreset
import com.leapcam.android.transfer.MediaLibraryLogic
import com.leapcam.android.ui.theme.LeapCamColors
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

@Composable
fun CameraScreen(
    controller: CameraRecordingController,
    mediaCount: Int,
    onOpenLibrary: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val context = LocalContext.current
    val activity = context as? Activity
    val lifecycleOwner = LocalLifecycleOwner.current
    val state by controller.uiState.collectAsState()

    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        )
    }
    var isPowerSaveOn by remember { mutableStateOf(false) }
    var isControlsLocked by remember { mutableStateOf(false) }
    var showPreRecordSheet by remember { mutableStateOf(false) }
    var previewViewRef by remember { mutableStateOf<PreviewView?>(null) }

    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestMultiplePermissions()
    ) { result ->
        hasCameraPermission = result[Manifest.permission.CAMERA] == true
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) {
            permissionLauncher.launch(arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO))
        }
    }

    // 自动消失 Toast
    LaunchedEffect(state.toastMessage) {
        if (state.toastMessage != null) {
            delay(1_800L)
            controller.clearToast()
        }
    }

    // 录制或省电黑屏期间保持屏幕常亮并管理省电亮度
    DisposableEffect(activity, state.isRecording, isPowerSaveOn) {
        val window = activity?.window
        if (window != null && (state.isRecording || isPowerSaveOn)) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        val prevBrightness = window?.attributes?.screenBrightness ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        if (window != null && isPowerSaveOn) {
            window.attributes = window.attributes.apply { screenBrightness = 0.01f }
        }
        onDispose {
            if (window != null) {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                if (isPowerSaveOn) {
                    window.attributes = window.attributes.apply { screenBrightness = prevBrightness }
                }
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose { controller.unbindCamera() }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
    ) {
        if (hasCameraPermission) {
            BoxWithConstraints(
                modifier = Modifier
                    .fillMaxSize()
                    .pointerInput(state.isFocusLocked) {
                        detectTapGestures { offset ->
                            previewViewRef?.let { view ->
                                controller.tapToFocus(view, offset.x, offset.y)
                            }
                        }
                    }
            ) {
                AndroidView(
                    factory = { ctx ->
                        PreviewView(ctx).apply {
                            scaleType = PreviewView.ScaleType.FILL_CENTER
                            previewViewRef = this
                            controller.bindCamera(lifecycleOwner, this)
                        }
                    },
                    modifier = Modifier.fillMaxSize()
                )

                // 三分构图辅助线
                if (state.settings.showGrid) {
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val lineColor = Color.White.copy(alpha = 0.16f)
                        val stroke = 1.dp.toPx()
                        drawLine(lineColor, Offset(size.width / 3f, 0f), Offset(size.width / 3f, size.height), stroke)
                        drawLine(lineColor, Offset(size.width * 2f / 3f, 0f), Offset(size.width * 2f / 3f, size.height), stroke)
                        drawLine(lineColor, Offset(0f, size.height / 3f), Offset(size.width, size.height / 3f), stroke)
                        drawLine(lineColor, Offset(0f, size.height * 2f / 3f), Offset(size.width, size.height * 2f / 3f), stroke)
                    }
                }

                // 对焦框 + 常驻 AE/AF LOCK 胶囊
                state.focusPointNormalized?.let { (nx, ny) ->
                    val boxSizePx = with(androidx.compose.ui.platform.LocalDensity.current) { 74.dp.toPx() }
                    val offsetX = (constraints.maxWidth * nx - boxSizePx / 2f).roundToInt()
                    val offsetY = (constraints.maxHeight * ny - boxSizePx / 2f).roundToInt()
                    Column(
                        modifier = Modifier.offset { IntOffset(offsetX, offsetY - 26) },
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        if (state.isFocusLocked) {
                            Surface(
                                shape = RoundedCornerShape(6.dp),
                                color = LeapCamColors.Amber
                            ) {
                                Text(
                                    text = "AE/AF LOCK",
                                    color = Color(0xFF1A1204),
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                                )
                            }
                            Spacer(modifier = Modifier.height(4.dp))
                        }
                        Box(
                            modifier = Modifier
                                .size(74.dp)
                                .border(
                                    width = 1.8.dp,
                                    color = if (state.isFocusLocked) LeapCamColors.Amber else LeapCamColors.Mint,
                                    shape = RoundedCornerShape(12.dp)
                                )
                        )
                    }
                }
            }
        } else {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(24.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text("需要相机和麦克风权限以开始拍摄", color = LeapCamColors.TextPrimary, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                Spacer(modifier = Modifier.height(14.dp))
                Button(
                    onClick = {
                        permissionLauncher.launch(arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO))
                    },
                    colors = ButtonDefaults.buttonColors(
                        containerColor = LeapCamColors.Mint,
                        contentColor = Color(0xFF041418)
                    )
                ) {
                    Text("授予相机权限", fontWeight = FontWeight.Bold)
                }
            }
        }

        // 顶部状态栏
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .statusBarsPadding()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = Color.Black.copy(alpha = 0.56f),
                    border = BorderStroke(1.dp, Color.White.copy(alpha = 0.14f))
                ) {
                    Text(
                        text = "${state.settings.resolution.label} · ${state.settings.fps}",
                        color = LeapCamColors.TextPrimary,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp)
                    )
                }

                if (state.isRecording) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = LeapCamColors.CoralRed
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 13.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .clip(CircleShape)
                                    .background(Color.White)
                            )
                            Text(
                                text = MediaLibraryLogic.formatDuration(state.recordingElapsedSeconds),
                                color = Color.White,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.ExtraBold
                            )
                        }
                    }
                } else {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = Color.Black.copy(alpha = 0.56f),
                        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.14f))
                    ) {
                        Text(
                            text = state.remainingDurationText,
                            color = LeapCamColors.TextSecondary,
                            fontSize = 12.sp,
                            modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp)
                        )
                    }
                }

                Surface(
                    shape = CircleShape,
                    color = Color.Black.copy(alpha = 0.56f),
                    border = BorderStroke(1.dp, Color.White.copy(alpha = 0.14f))
                ) {
                    IconButton(onClick = onOpenSettings, modifier = Modifier.size(36.dp)) {
                        Icon(
                            imageVector = Icons.Outlined.Settings,
                            contentDescription = "设置",
                            tint = LeapCamColors.TextPrimary,
                            modifier = Modifier.size(19.dp)
                        )
                    }
                }
            }

            // 回溯状态胶囊
            if (state.settings.preRecordSeconds > 0 && !state.isRecording) {
                Spacer(modifier = Modifier.height(8.dp))
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = Color.Black.copy(alpha = 0.56f),
                    border = BorderStroke(1.dp, LeapCamColors.MintBorder)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(if (state.isPreRecordingActive) LeapCamColors.Mint else LeapCamColors.Amber)
                        )
                        val buffered = state.bufferedPreRecordSeconds.toInt().coerceAtMost(state.settings.preRecordSeconds)
                        Text(
                            text = if (buffered > 0) "预录 ${state.settings.preRecordSeconds}s 就绪 (已缓存 ${buffered}s)" else "预录 ${state.settings.preRecordSeconds}s 准备中",
                            color = LeapCamColors.TextPrimary,
                            fontSize = 11.sp
                        )
                    }
                }
            }

            state.toastMessage?.let { toast ->
                Spacer(modifier = Modifier.height(8.dp))
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = LeapCamColors.Surface1.copy(alpha = 0.9f),
                    border = BorderStroke(1.dp, LeapCamColors.MintBorder)
                ) {
                    Text(
                        text = toast,
                        color = LeapCamColors.Mint,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 5.dp)
                    )
                }
            }
        }

        // 低重心底部控制坞
        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(Color.Black.copy(alpha = 0.62f))
                .navigationBarsPadding()
                .padding(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            // 焦段切换 + 4 个快捷功能钮
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = LeapCamColors.Surface1.copy(alpha = 0.85f),
                    border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
                ) {
                    Row(
                        modifier = Modifier.padding(3.dp),
                        horizontalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        LensPreset.entries.forEach { preset ->
                            val selected = state.settings.lensPreset == preset
                            Box(
                                modifier = Modifier
                                    .clip(RoundedCornerShape(999.dp))
                                    .background(if (selected) LeapCamColors.MintSoft else Color.Transparent)
                                    .clickable { controller.applyZoomPreset(preset) }
                                    .padding(horizontal = 10.dp, vertical = 5.dp)
                            ) {
                                Text(
                                    text = preset.label,
                                    color = if (selected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                        }
                    }
                }

                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    QuickRoundIcon(
                        icon = Icons.Outlined.FlashlightOn,
                        active = state.isTorchOn,
                        activeColor = LeapCamColors.Amber,
                        contentDescription = "补光灯",
                        onClick = { controller.toggleTorch() }
                    )
                    QuickRoundIcon(
                        icon = Icons.Outlined.CenterFocusStrong,
                        active = state.isFocusLocked,
                        activeColor = LeapCamColors.Amber,
                        contentDescription = "锁定焦距",
                        onClick = { previewViewRef?.let { controller.toggleFocusLock(it) } }
                    )
                    QuickRoundIcon(
                        icon = Icons.Outlined.DarkMode,
                        active = isPowerSaveOn,
                        activeColor = LeapCamColors.Mint,
                        contentDescription = "省电黑屏",
                        onClick = { isPowerSaveOn = true }
                    )
                    QuickRoundIcon(
                        icon = Icons.Outlined.Lock,
                        active = isControlsLocked,
                        activeColor = LeapCamColors.Mint,
                        contentDescription = "操作锁",
                        onClick = { isControlsLocked = true }
                    )
                }
            }

            // 主快门行：媒体库入口 + 快门 + 回溯/精彩标记
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                // 左侧：媒体库入口 + 数量角标
                Box(modifier = Modifier.clickable(enabled = !state.isRecording) { onOpenLibrary() }) {
                    Surface(
                        modifier = Modifier.size(50.dp),
                        shape = RoundedCornerShape(14.dp),
                        color = LeapCamColors.Surface1.copy(alpha = 0.9f),
                        border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Outlined.PhotoLibrary,
                                contentDescription = "媒体库",
                                tint = if (state.isRecording) LeapCamColors.TextTertiary else LeapCamColors.Mint,
                                modifier = Modifier.size(22.dp)
                            )
                        }
                    }
                    if (mediaCount > 0) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.TopEnd)
                                .offset(x = 5.dp, y = (-5).dp)
                                .clip(CircleShape)
                                .background(LeapCamColors.Surface2)
                                .border(1.dp, LeapCamColors.BorderSubtle, CircleShape)
                                .padding(horizontal = 6.dp, vertical = 1.dp)
                        ) {
                            Text(
                                text = mediaCount.toString(),
                                color = LeapCamColors.TextPrimary,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold
                            )
                        }
                    }
                }

                // 中央：红圈主快门
                Box(
                    modifier = Modifier
                        .size(72.dp)
                        .clip(CircleShape)
                        .border(3.dp, Color.White, CircleShape)
                        .clickable(enabled = state.isCameraReady && !state.isFinalizing) {
                            controller.toggleRecording()
                        },
                    contentAlignment = Alignment.Center
                ) {
                    if (state.isFinalizing) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(28.dp),
                            color = LeapCamColors.Mint,
                            strokeWidth = 2.5.dp
                        )
                    } else if (state.isRecording) {
                        Box(
                            modifier = Modifier
                                .size(26.dp)
                                .clip(RoundedCornerShape(7.dp))
                                .background(LeapCamColors.CoralRed)
                        )
                    } else {
                        Box(
                            modifier = Modifier
                                .size(56.dp)
                                .clip(CircleShape)
                                .background(LeapCamColors.CoralRed)
                        )
                    }
                }

                // 右侧：录制中打精彩标记 / 空闲调回溯时长
                if (state.isRecording) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = LeapCamColors.MintSoft,
                        border = BorderStroke(1.2.dp, LeapCamColors.Mint),
                        modifier = Modifier
                            .height(48.dp)
                            .clickable { controller.addHighlightMarker() }
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.BookmarkAdd,
                                contentDescription = "打精彩标记",
                                tint = LeapCamColors.Mint,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = "${state.activeMarkerCount}",
                                color = LeapCamColors.Mint,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold
                            )
                        }
                    }
                } else {
                    Surface(
                        modifier = Modifier
                            .size(50.dp)
                            .clickable { showPreRecordSheet = true },
                        shape = CircleShape,
                        color = if (state.settings.preRecordSeconds > 0) LeapCamColors.MintSoft else LeapCamColors.Surface1,
                        border = BorderStroke(
                            1.2.dp,
                            if (state.settings.preRecordSeconds > 0) LeapCamColors.Mint else LeapCamColors.BorderSubtle
                        )
                    ) {
                        Column(
                            verticalArrangement = Arrangement.Center,
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Icon(
                                imageVector = Icons.Outlined.History,
                                contentDescription = "回溯时长",
                                tint = if (state.settings.preRecordSeconds > 0) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                text = if (state.settings.preRecordSeconds > 0) "${state.settings.preRecordSeconds}s" else "关",
                                color = if (state.settings.preRecordSeconds > 0) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold
                            )
                        }
                    }
                }
            }
        }

        // 省电极暗黑屏遮罩（长按 1.2 秒退出）
        if (isPowerSaveOn) {
            HoldToDismissOverlay(
                title = if (state.isRecording) "正在录制 · ${MediaLibraryLogic.formatDuration(state.recordingElapsedSeconds)}" else "省电待机中",
                subtitle = "${state.remainingDurationText} · 长按 1 秒退出省电模式",
                backgroundColor = Color.Black,
                onUnlocked = { isPowerSaveOn = false }
            )
        }

        // 防误触操作锁遮罩（长按 1.2 秒解锁，松手绝不二次上锁）
        if (isControlsLocked && !isPowerSaveOn) {
            HoldToDismissOverlay(
                title = "屏幕操作已锁定",
                subtitle = "防止支架/场边误触 · 长按 1 秒解锁",
                backgroundColor = Color.Black.copy(alpha = 0.72f),
                onUnlocked = { isControlsLocked = false }
            )
        }
    }

    if (showPreRecordSheet) {
        val options = listOf(0, 10, 15, 30, 60, 120)
        AlertDialog(
            onDismissRequest = { showPreRecordSheet = false },
            containerColor = LeapCamColors.Surface1,
            title = { Text("设置回溯预录时长", color = LeapCamColors.TextPrimary) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    options.forEach { sec ->
                        val active = state.settings.preRecordSeconds == sec
                        Surface(
                            shape = RoundedCornerShape(10.dp),
                            color = if (active) LeapCamColors.MintSoft else LeapCamColors.Surface2,
                            border = BorderStroke(1.dp, if (active) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    controller.updateSettings { it.copy(preRecordSeconds = sec) }
                                    showPreRecordSheet = false
                                }
                        ) {
                            Text(
                                text = if (sec == 0) "关闭预录（仅录按下之后）" else "回溯前 $sec 秒",
                                color = if (active) LeapCamColors.Mint else LeapCamColors.TextPrimary,
                                fontSize = 14.sp,
                                fontWeight = if (active) FontWeight.Bold else FontWeight.Normal,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 11.dp)
                            )
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { showPreRecordSheet = false }) {
                    Text("关闭", color = LeapCamColors.TextSecondary)
                }
            }
        )
    }
}

@Composable
private fun QuickRoundIcon(
    icon: ImageVector,
    active: Boolean,
    activeColor: Color,
    contentDescription: String,
    onClick: () -> Unit
) {
    Surface(
        modifier = Modifier
            .size(36.dp)
            .clickable(onClick = onClick),
        shape = CircleShape,
        color = if (active) activeColor.copy(alpha = 0.2f) else LeapCamColors.Surface1.copy(alpha = 0.85f),
        border = BorderStroke(1.dp, if (active) activeColor else LeapCamColors.BorderSubtle)
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = if (active) activeColor else LeapCamColors.TextPrimary,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}

/**
 * 互斥长按解锁遮罩：手指持续按下 1 秒完成解锁，期间拦截所有点按且松手绝不重新触发锁定。
 */
@Composable
private fun HoldToDismissOverlay(
    title: String,
    subtitle: String,
    backgroundColor: Color,
    onUnlocked: () -> Unit
) {
    var progress by remember { mutableFloatStateOf(0f) }
    val scope = rememberCoroutineScope()

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(backgroundColor)
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    val job = scope.launch {
                        val steps = 20
                        for (i in 1..steps) {
                            delay(50L)
                            progress = i / steps.toFloat()
                        }
                        onUnlocked()
                    }
                    waitForUpOrCancellation()
                    if (job.isActive) {
                        job.cancel()
                        progress = 0f
                    }
                }
            },
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.size(64.dp)) {
                CircularProgressIndicator(
                    progress = { progress },
                    modifier = Modifier.size(64.dp),
                    color = LeapCamColors.Mint,
                    trackColor = Color.White.copy(alpha = 0.14f),
                    strokeWidth = 3.dp
                )
                Icon(
                    imageVector = Icons.Outlined.Lock,
                    contentDescription = null,
                    tint = Color.White.copy(alpha = 0.7f),
                    modifier = Modifier.size(24.dp)
                )
            }
            Spacer(modifier = Modifier.height(16.dp))
            Text(text = title, color = Color.White.copy(alpha = 0.78f), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Spacer(modifier = Modifier.height(6.dp))
            Text(text = subtitle, color = Color.White.copy(alpha = 0.45f), fontSize = 12.sp)
        }
    }
}
