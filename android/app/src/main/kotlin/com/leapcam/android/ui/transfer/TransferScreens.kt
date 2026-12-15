package com.leapcam.android.ui.transfer

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.leapcam.android.transfer.MediaLibraryLogic
import com.leapcam.android.transfer.WirelessTransferManager
import com.leapcam.android.ui.theme.LeapCamColors

@Composable
fun TransferDetailScreen(
    manager: WirelessTransferManager,
    onBack: () -> Unit,
    onSwitchComputer: () -> Unit
) {
    val state by manager.uiState.collectAsState()
    val queue = state.activeQueue
    val targetComputerName = state.trustedComputers.firstOrNull { it.id == queue?.receiverId }?.name
        ?: state.activeComputer?.name
        ?: "LeapCam Studio"

    val totalBytes = queue?.items?.sumOf { it.video.fileSize } ?: 0L
    val transferredBytes = queue?.items?.sumOf {
        if (it.state == "completed") it.video.fileSize else it.transferred
    } ?: 0L
    val percent = if (totalBytes > 0L) ((transferredBytes * 100L) / totalBytes).toInt().coerceIn(0, 100) else 0
    val completedCount = queue?.items?.count { it.state == "completed" } ?: 0

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(LeapCamColors.CanvasBg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // 顶部栏
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 8.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                    contentDescription = "返回",
                    tint = LeapCamColors.Mint
                )
            }
            Text(
                text = "传输详情",
                color = LeapCamColors.TextPrimary,
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                modifier = Modifier.weight(1f)
            )
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = LeapCamColors.Surface1,
                border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
            ) {
                TextButton(onClick = onSwitchComputer) {
                    Icon(Icons.Outlined.Computer, contentDescription = null, tint = LeapCamColors.TextPrimary, modifier = Modifier.size(15.dp))
                    Spacer(modifier = Modifier.width(4.dp))
                    Text("换电脑", color = LeapCamColors.TextPrimary, fontSize = 12.sp)
                }
            }
            Spacer(modifier = Modifier.width(8.dp))
        }

        if (queue == null) {
            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(24.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text("当前没有传输清单", color = LeapCamColors.TextSecondary, fontSize = 14.sp)
            }
        } else {
            // 总览卡片（36sp 大号百分比）
            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                shape = RoundedCornerShape(18.dp),
                color = LeapCamColors.Surface1,
                border = BorderStroke(1.dp, LeapCamColors.MintBorder)
            ) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column {
                            Text("目标电脑", color = LeapCamColors.TextSecondary, fontSize = 11.sp)
                            Text(
                                text = targetComputerName,
                                color = LeapCamColors.TextPrimary,
                                fontSize = 17.sp,
                                fontWeight = FontWeight.Bold
                            )
                        }
                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = LeapCamColors.MintSoft
                        ) {
                            Text(
                                text = queue.title,
                                color = LeapCamColors.Mint,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                            )
                        }
                    }

                    Spacer(modifier = Modifier.height(14.dp))

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.Bottom,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "$percent%",
                            color = LeapCamColors.Mint,
                            fontSize = 36.sp,
                            fontWeight = FontWeight.ExtraBold
                        )
                        Text(
                            text = "${MediaLibraryLogic.formatFileSize(transferredBytes)} / ${MediaLibraryLogic.formatFileSize(totalBytes)} · $completedCount/${queue.items.size} 段",
                            color = LeapCamColors.TextSecondary,
                            fontSize = 12.sp
                        )
                    }

                    Spacer(modifier = Modifier.height(10.dp))

                    LinearProgressIndicator(
                        progress = { percent / 100f },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(RoundedCornerShape(999.dp)),
                        color = LeapCamColors.Mint,
                        trackColor = LeapCamColors.Surface2
                    )
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text("文件传输明细", color = LeapCamColors.TextSecondary, fontSize = 12.sp)
                Text("原片保留在手机", color = LeapCamColors.TextTertiary, fontSize = 12.sp)
            }

            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(queue.items, key = { it.video.id }) { item ->
                    val itemPct = if (item.video.fileSize > 0L) {
                        val doneBytes = if (item.state == "completed") item.video.fileSize else item.transferred
                        ((doneBytes * 100L) / item.video.fileSize).toInt().coerceIn(0, 100)
                    } else 0
                    val statusLabel = when (item.state) {
                        "completed" -> if (item.message?.contains("复用") == true) "电脑已有·已复用" else "已完成"
                        "downloading" -> "$itemPct%"
                        "failed" -> "传输失败"
                        else -> "等待中"
                    }
                    val statusColor = when (item.state) {
                        "completed" -> LeapCamColors.Mint
                        "failed" -> LeapCamColors.CoralRed
                        else -> LeapCamColors.TextSecondary
                    }
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = LeapCamColors.Surface1,
                        border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
                    ) {
                        Column(modifier = Modifier.padding(12.dp)) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = item.video.fileName,
                                    color = LeapCamColors.TextPrimary,
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Spacer(modifier = Modifier.width(8.dp))
                                Text(
                                    text = statusLabel,
                                    color = statusColor,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                            Spacer(modifier = Modifier.height(6.dp))
                            LinearProgressIndicator(
                                progress = { itemPct / 100f },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(4.dp)
                                    .clip(RoundedCornerShape(999.dp)),
                                color = if (item.state == "failed") LeapCamColors.CoralRed else LeapCamColors.Mint,
                                trackColor = LeapCamColors.Surface2
                            )
                            Spacer(modifier = Modifier.height(5.dp))
                            Text(
                                text = item.message ?: "${MediaLibraryLogic.formatFileSize(item.transferred)} / ${MediaLibraryLogic.formatFileSize(item.video.fileSize)}",
                                color = LeapCamColors.TextSecondary,
                                fontSize = 11.sp
                            )
                        }
                    }
                }
            }

            // 吸底醒目红框取消按钮 / 完成返回按钮
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(16.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(
                    text = "保持 App 在前台 · 取消后已完成文件保留",
                    color = LeapCamColors.TextTertiary,
                    fontSize = 11.sp
                )
                Spacer(modifier = Modifier.height(10.dp))
                if (queue.isActive) {
                    OutlinedButton(
                        onClick = { manager.cancelActiveQueue() },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp),
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(1.5.dp, LeapCamColors.CoralRed),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = LeapCamColors.CoralSoft,
                            contentColor = LeapCamColors.CoralRed
                        )
                    ) {
                        Icon(Icons.Outlined.Close, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("取消本次发送", fontWeight = FontWeight.Bold, fontSize = 15.sp)
                    }
                } else {
                    Button(
                        onClick = onBack,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(48.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = LeapCamColors.Mint,
                            contentColor = Color(0xFF041418)
                        )
                    ) {
                        Text("返回媒体库", fontWeight = FontWeight.Bold, fontSize = 15.sp)
                    }
                }
            }
        }
    }
}

@Composable
fun BrowserTransferScreen(
    manager: WirelessTransferManager,
    selectedIds: List<String>,
    onBack: () -> Unit
) {
    val state by manager.uiState.collectAsState()
    val clipboard = LocalClipboardManager.current
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(selectedIds) {
        val ids = selectedIds.ifEmpty { state.recordings.map { it.id } }
        manager.startBrowserService(ids)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(LeapCamColors.CanvasBg)
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(horizontal = 16.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onBack) {
                Icon(
                    imageVector = Icons.AutoMirrored.Outlined.ArrowBack,
                    contentDescription = "返回",
                    tint = LeapCamColors.Mint
                )
            }
            Text(
                text = "电脑浏览器下载",
                color = LeapCamColors.TextPrimary,
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold
            )
        }

        Spacer(modifier = Modifier.height(16.dp))

        Surface(
            shape = RoundedCornerShape(18.dp),
            color = LeapCamColors.Surface1,
            border = BorderStroke(1.dp, LeapCamColors.MintBorder)
        ) {
            Column(modifier = Modifier.padding(18.dp)) {
                Text(
                    text = "在同 Wi-Fi 电脑浏览器打开以下地址",
                    color = LeapCamColors.TextSecondary,
                    fontSize = 12.sp
                )
                Spacer(modifier = Modifier.height(10.dp))
                Text(
                    text = state.serverUrl ?: "正在启动局域网服务…",
                    color = LeapCamColors.Mint,
                    fontSize = 20.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Bold
                )
                Spacer(modifier = Modifier.height(14.dp))
                Button(
                    onClick = {
                        state.serverUrl?.let { url ->
                            clipboard.setText(AnnotatedString(url))
                            copied = true
                        }
                    },
                    enabled = state.serverUrl != null,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(44.dp),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = LeapCamColors.Mint,
                        contentColor = Color(0xFF041418)
                    )
                ) {
                    Icon(Icons.Outlined.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(modifier = Modifier.width(6.dp))
                    Text(if (copied) "已复制地址" else "复制局域网地址", fontWeight = FontWeight.Bold)
                }
            }
        }

        Spacer(modifier = Modifier.height(14.dp))
        Text(
            text = "仅开放本次选中的原片；下载完成后可点击下方停止服务。",
            color = LeapCamColors.TextSecondary,
            fontSize = 12.sp
        )

        Spacer(modifier = Modifier.weight(1f))

        OutlinedButton(
            onClick = {
                manager.stopService()
                onBack()
            },
            modifier = Modifier
                .fillMaxWidth()
                .padding(bottom = 20.dp)
                .height(48.dp),
            shape = RoundedCornerShape(14.dp),
            border = BorderStroke(1.5.dp, LeapCamColors.CoralRed),
            colors = ButtonDefaults.outlinedButtonColors(
                containerColor = LeapCamColors.CoralSoft,
                contentColor = LeapCamColors.CoralRed
            )
        ) {
            Text("停止浏览器传输服务", fontWeight = FontWeight.Bold)
        }
    }
}
