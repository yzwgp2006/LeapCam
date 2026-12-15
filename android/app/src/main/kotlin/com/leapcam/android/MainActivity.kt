package com.leapcam.android

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.leapcam.android.camera.CameraRecordingController
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.transfer.WirelessTransferManager
import com.leapcam.android.ui.camera.CameraScreen
import com.leapcam.android.ui.library.MediaLibraryScreen
import com.leapcam.android.ui.playback.PlaybackScreen
import com.leapcam.android.ui.settings.SettingsScreen
import com.leapcam.android.ui.theme.LeapCamColors
import com.leapcam.android.ui.theme.LeapCamTheme
import com.leapcam.android.ui.transfer.BrowserTransferScreen
import com.leapcam.android.ui.transfer.ConnectComputerScreen
import com.leapcam.android.ui.transfer.QrScannerScreen
import com.leapcam.android.ui.transfer.TransferDetailScreen

class MainActivity : ComponentActivity() {
    private lateinit var transferManager: WirelessTransferManager
    private lateinit var cameraController: CameraRecordingController

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        transferManager = WirelessTransferManager(applicationContext)
        cameraController = CameraRecordingController(applicationContext, transferManager)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        )
        setContent {
            LeapCamTheme {
                LeapCamRootApp(
                    transferManager = transferManager,
                    cameraController = cameraController
                )
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        cameraController.release()
        transferManager.release()
    }
}

private enum class RootTab(val label: String, val icon: ImageVector) {
    Camera("相机", Icons.Outlined.Videocam),
    Library("媒体库", Icons.Outlined.PhotoLibrary),
    Settings("设置", Icons.Outlined.Settings)
}

private sealed interface SecondaryRoute {
    data class Playback(val recording: RecordingMetadata) : SecondaryRoute
    data class ConnectComputer(val pendingSelectedIds: List<String>) : SecondaryRoute
    data class QrScanner(val pendingSelectedIds: List<String>) : SecondaryRoute
    data object TransferDetail : SecondaryRoute
    data class BrowserTransfer(val selectedIds: List<String>) : SecondaryRoute
}

@Composable
fun LeapCamRootApp(
    transferManager: WirelessTransferManager,
    cameraController: CameraRecordingController
) {
    var activeTab by rememberSaveable { mutableStateOf(RootTab.Camera) }
    var secondaryRoute by remember { mutableStateOf<SecondaryRoute?>(null) }
    val transferState by transferManager.uiState.collectAsState()

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(LeapCamColors.CanvasBg)
    ) {
        when (val route = secondaryRoute) {
            null -> {
                when (activeTab) {
                    RootTab.Camera -> CameraScreen(
                        controller = cameraController,
                        mediaCount = transferState.recordings.size,
                        onOpenLibrary = { activeTab = RootTab.Library },
                        onOpenSettings = { activeTab = RootTab.Settings }
                    )
                    RootTab.Library -> MediaLibraryScreen(
                        manager = transferManager,
                        onOpenPlayback = { secondaryRoute = SecondaryRoute.Playback(it) },
                        onOpenConnectComputer = { ids -> secondaryRoute = SecondaryRoute.ConnectComputer(ids) },
                        onOpenTransferDetail = { secondaryRoute = SecondaryRoute.TransferDetail }
                    )
                    RootTab.Settings -> SettingsScreen(
                        cameraController = cameraController,
                        transferManager = transferManager,
                        onOpenConnectComputer = { secondaryRoute = SecondaryRoute.ConnectComputer(emptyList()) }
                    )
                }

                // 相机页使用全屏沉浸低重心快门坞；媒体库与设置页显示底部悬浮 TabBar（与 iOS 一致）
                if (activeTab != RootTab.Camera) {
                    FloatingTabBar(
                        activeTab = activeTab,
                        onSelect = { activeTab = it },
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .navigationBarsPadding()
                            .padding(horizontal = 18.dp, vertical = 12.dp)
                    )
                }
            }

            is SecondaryRoute.Playback -> PlaybackScreen(
                recording = route.recording,
                manager = transferManager,
                onBack = { secondaryRoute = null }
            )

            is SecondaryRoute.ConnectComputer -> ConnectComputerScreen(
                manager = transferManager,
                pendingSelectedIds = route.pendingSelectedIds,
                onBack = { secondaryRoute = null },
                onOpenQrScanner = { secondaryRoute = SecondaryRoute.QrScanner(route.pendingSelectedIds) },
                onOpenBrowserTransfer = { secondaryRoute = SecondaryRoute.BrowserTransfer(route.pendingSelectedIds) }
            )

            is SecondaryRoute.QrScanner -> QrScannerScreen(
                onBack = { secondaryRoute = SecondaryRoute.ConnectComputer(route.pendingSelectedIds) },
                onQrDetected = { rawQr ->
                    transferManager.handleScannedQr(rawQr, route.pendingSelectedIds) { result ->
                        secondaryRoute = if (result.isSuccess && route.pendingSelectedIds.isNotEmpty()) {
                            SecondaryRoute.TransferDetail
                        } else {
                            SecondaryRoute.ConnectComputer(route.pendingSelectedIds)
                        }
                    }
                }
            )

            is SecondaryRoute.TransferDetail -> TransferDetailScreen(
                manager = transferManager,
                onBack = { secondaryRoute = null },
                onSwitchComputer = { secondaryRoute = SecondaryRoute.ConnectComputer(emptyList()) }
            )

            is SecondaryRoute.BrowserTransfer -> BrowserTransferScreen(
                manager = transferManager,
                selectedIds = route.selectedIds,
                onBack = { secondaryRoute = SecondaryRoute.ConnectComputer(route.selectedIds) }
            )
        }
    }
}

@Composable
private fun FloatingTabBar(
    activeTab: RootTab,
    onSelect: (RootTab) -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(22.dp),
        color = LeapCamColors.Surface1.copy(alpha = 0.96f),
        border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceEvenly,
            verticalAlignment = Alignment.CenterVertically
        ) {
            RootTab.entries.forEach { tab ->
                val selected = tab == activeTab
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(16.dp))
                        .background(if (selected) LeapCamColors.MintSoft else Color.Transparent)
                        .clickable { onSelect(tab) }
                        .padding(vertical = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Icon(
                        imageVector = tab.icon,
                        contentDescription = tab.label,
                        tint = if (selected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                        modifier = Modifier.size(20.dp)
                    )
                    Spacer(modifier = Modifier.height(3.dp))
                    Text(
                        text = tab.label,
                        color = if (selected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                        fontSize = 11.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                    )
                }
            }
        }
    }
}
