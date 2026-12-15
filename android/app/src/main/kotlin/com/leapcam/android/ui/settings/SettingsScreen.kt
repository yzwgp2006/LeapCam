package com.leapcam.android.ui.settings

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.leapcam.android.camera.CameraRecordingController
import com.leapcam.android.camera.VideoResolution
import com.leapcam.android.transfer.MediaLibraryLogic
import com.leapcam.android.transfer.WirelessTransferManager
import com.leapcam.android.ui.theme.LeapCamColors

@Composable
fun SettingsScreen(
    cameraController: CameraRecordingController,
    transferManager: WirelessTransferManager,
    onOpenConnectComputer: () -> Unit
) {
    val camState by cameraController.uiState.collectAsState()
    val transferState by transferManager.uiState.collectAsState()
    val settings = camState.settings

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(LeapCamColors.CanvasBg)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 110.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text(
            text = "设置",
            color = LeapCamColors.TextPrimary,
            fontSize = 26.sp,
            fontWeight = FontWeight.Bold
        )

        SectionTitle("拍摄参数")
        SettingsCard {
            SettingOptionRow(
                title = "视频分辨率",
                options = VideoResolution.entries.map { it.label },
                selected = settings.resolution.label,
                onSelect = { label ->
                    val target = VideoResolution.entries.first { it.label == label }
                    cameraController.updateSettings { it.copy(resolution = target) }
                }
            )
            SettingDivider()
            SettingOptionRow(
                title = "目标帧率",
                options = listOf("30fps", "60fps"),
                selected = "${settings.fps}fps",
                onSelect = { label ->
                    val fps = if (label.startsWith("30")) 30 else 60
                    cameraController.updateSettings { it.copy(fps = fps) }
                }
            )
            SettingDivider()
            SettingOptionRow(
                title = "回溯预录",
                options = listOf("关", "15s", "30s", "60s", "120s"),
                selected = if (settings.preRecordSeconds == 0) "关" else "${settings.preRecordSeconds}s",
                onSelect = { label ->
                    val sec = if (label == "关") 0 else label.removeSuffix("s").toIntOrNull() ?: 30
                    cameraController.updateSettings { it.copy(preRecordSeconds = sec) }
                }
            )
            SettingDivider()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column {
                    Text("三分构图辅助线", color = LeapCamColors.TextPrimary, fontSize = 14.sp)
                    Text("在取景画面显示轻量网格线", color = LeapCamColors.TextSecondary, fontSize = 11.sp)
                }
                Switch(
                    checked = settings.showGrid,
                    onCheckedChange = { checked ->
                        cameraController.updateSettings { it.copy(showGrid = checked) }
                    },
                    colors = SwitchDefaults.colors(
                        checkedThumbColor = Color(0xFF041418),
                        checkedTrackColor = LeapCamColors.Mint
                    )
                )
            }
        }

        SectionTitle("无线连接与存储")
        SettingsCard {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onOpenConnectComputer)
                    .padding(horizontal = 14.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column {
                    Text("已信任电脑管理", color = LeapCamColors.TextPrimary, fontSize = 14.sp)
                    Text(
                        text = transferState.activeComputer?.let { "当前默认：${it.name}（共 ${transferState.trustedComputers.size} 台）" }
                            ?: "未连接电脑，点击扫码配对",
                        color = LeapCamColors.TextSecondary,
                        fontSize = 11.sp
                    )
                }
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                    contentDescription = null,
                    tint = LeapCamColors.TextTertiary
                )
            }
            SettingDivider()
            KeyValueRow("可用存储空间", MediaLibraryLogic.formatFileSize(camState.freeStorageBytes))
            SettingDivider()
            KeyValueRow("当前参数预计可录", camState.remainingDurationText)
        }

        SectionTitle("关于 LeapCam Android")
        SettingsCard {
            KeyValueRow("设备显示名", transferManager.deviceName)
            SettingDivider()
            KeyValueRow("局域网传输协议", "/api/v2 · leapcam-pair-v2")
            SettingDivider()
            KeyValueRow("版本", "0.1.0 (Android)")
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text = text,
        color = LeapCamColors.TextSecondary,
        fontSize = 12.sp,
        fontWeight = FontWeight.Medium,
        modifier = Modifier.padding(start = 4.dp)
    )
}

@Composable
private fun SettingsCard(content: @Composable () -> Unit) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = LeapCamColors.Surface1,
        border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            content()
        }
    }
}

@Composable
private fun SettingDivider() {
    Spacer(
        modifier = Modifier
            .fillMaxWidth()
            .height(1.dp)
            .background(LeapCamColors.BorderSubtle)
    )
}

@Composable
private fun SettingOptionRow(
    title: String,
    options: List<String>,
    selected: String,
    onSelect: (String) -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 12.dp)
    ) {
        Text(text = title, color = LeapCamColors.TextPrimary, fontSize = 14.sp)
        Spacer(modifier = Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            options.forEach { opt ->
                val isSelected = opt == selected
                Surface(
                    shape = RoundedCornerShape(8.dp),
                    color = if (isSelected) LeapCamColors.MintSoft else LeapCamColors.Surface2,
                    border = BorderStroke(1.dp, if (isSelected) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle),
                    modifier = Modifier.clickable { onSelect(opt) }
                ) {
                    Text(
                        text = opt,
                        color = if (isSelected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                        fontSize = 12.sp,
                        fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun KeyValueRow(key: String, value: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Text(text = key, color = LeapCamColors.TextSecondary, fontSize = 13.sp)
        Text(text = value, color = LeapCamColors.TextPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
    }
}
