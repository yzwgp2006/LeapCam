package com.leapcam.android.ui.library

import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BookmarkBorder
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material.icons.outlined.VideoLibrary
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.leapcam.android.data.RecordingMetadata
import com.leapcam.android.transfer.MediaLibraryLogic
import com.leapcam.android.transfer.WirelessTransferManager
import com.leapcam.android.ui.theme.LeapCamColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

@Composable
fun MediaLibraryScreen(
    manager: WirelessTransferManager,
    onOpenPlayback: (RecordingMetadata) -> Unit,
    onOpenConnectComputer: (List<String>) -> Unit,
    onOpenTransferDetail: () -> Unit
) {
    val state by manager.uiState.collectAsState()
    var isSelectionMode by remember { mutableStateOf(false) }
    var selectedIds by remember { mutableStateOf(setOf<String>()) }
    var pendingDelete by remember { mutableStateOf<RecordingMetadata?>(null) }
    var duplicateConfirm by remember { mutableStateOf<Pair<List<String>, List<String>>?>(null) }

    // 传输完成后自动清空本次已传项的勾选并退出选择模式
    LaunchedEffect(state.activeQueue?.state) {
        if (state.activeQueue?.state == "completed") {
            val doneIds = state.activeQueue?.items?.map { it.video.id }?.toSet().orEmpty()
            selectedIds = selectedIds - doneIds
            if (selectedIds.isEmpty()) isSelectionMode = false
        }
    }

    val groups = remember(state.recordings) { MediaLibraryLogic.groupByLocalDate(state.recordings) }
    val activeComputer = state.activeComputer
    val transferredMap = remember(state.historyByComputer, activeComputer?.id) {
        activeComputer?.id?.let { state.historyByComputer[it] }.orEmpty()
    }

    fun triggerSend(ids: List<String>) {
        if (ids.isEmpty()) return
        val pc = state.activeComputer
        if (pc == null) {
            onOpenConnectComputer(ids)
            return
        }
        val res = manager.sendToComputer(pc.id, ids)
        if (res.isSuccess) {
            onOpenTransferDetail()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(LeapCamColors.CanvasBg)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
        ) {
            // 顶部栏：媒体库 + 右侧 [● 💻 已连接/未连接] + [选择/取消]
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = "媒体库",
                    color = LeapCamColors.TextPrimary,
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = if (state.isComputerConnected) LeapCamColors.MintSoft else LeapCamColors.Surface1,
                        border = BorderStroke(
                            1.dp,
                            if (state.isComputerConnected) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle
                        ),
                        modifier = Modifier.clickable {
                            onOpenConnectComputer(selectedIds.toList())
                        }
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .clip(CircleShape)
                                    .background(
                                        if (state.isComputerConnected) LeapCamColors.Mint else LeapCamColors.TextTertiary
                                    )
                            )
                            Icon(
                                imageVector = Icons.Outlined.Computer,
                                contentDescription = null,
                                tint = if (state.isComputerConnected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = if (state.isComputerConnected) "已连接" else "未连接",
                                color = if (state.isComputerConnected) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1
                            )
                        }
                    }

                    if (state.recordings.isNotEmpty()) {
                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = LeapCamColors.Surface1,
                            border = BorderStroke(1.dp, LeapCamColors.BorderSubtle),
                            modifier = Modifier.clickable {
                                if (isSelectionMode) {
                                    isSelectionMode = false
                                    selectedIds = emptySet()
                                } else {
                                    isSelectionMode = true
                                }
                            }
                        ) {
                            Text(
                                text = if (isSelectionMode) "取消" else "选择",
                                color = LeapCamColors.TextPrimary,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                            )
                        }
                    }
                }
            }

            // 活动传输横幅
            val queue = state.activeQueue
            if (queue != null && queue.isActive) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = LeapCamColors.MintSoft,
                    border = BorderStroke(1.dp, LeapCamColors.MintBorder),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .clickable { onOpenTransferDetail() }
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = queue.title,
                                color = LeapCamColors.Mint,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                            val done = queue.items.count { it.state == "completed" }
                            Text(
                                text = "已完成 $done / ${queue.items.size} 段 · 点击查看传输详情",
                                color = LeapCamColors.TextSecondary,
                                fontSize = 11.sp
                            )
                        }
                        Text(
                            text = "详情 →",
                            color = LeapCamColors.Mint,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }

            if (state.recordings.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(bottom = 110.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Icon(
                            imageVector = Icons.Outlined.VideoLibrary,
                            contentDescription = null,
                            tint = LeapCamColors.TextTertiary,
                            modifier = Modifier.size(44.dp)
                        )
                        Spacer(modifier = Modifier.height(10.dp))
                        Text(
                            text = "暂无录像",
                            color = LeapCamColors.TextPrimary,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                        Spacer(modifier = Modifier.height(4.dp))
                        Text(
                            text = "拍摄完成的原片将保存在 App 私有媒体库",
                            color = LeapCamColors.TextSecondary,
                            fontSize = 13.sp
                        )
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(
                        start = 16.dp,
                        end = 16.dp,
                        top = 6.dp,
                        bottom = if (isSelectionMode) 220.dp else 110.dp
                    ),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    groups.forEach { group ->
                        item(key = "hdr_${group.date}") {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(top = 6.dp, bottom = 2.dp),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(
                                    text = "${group.date.year}年${group.date.monthValue}月${group.date.dayOfMonth}日",
                                    color = LeapCamColors.TextSecondary,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium
                                )
                                Text(
                                    text = "${group.recordings.size} 段",
                                    color = LeapCamColors.TextTertiary,
                                    fontSize = 12.sp
                                )
                            }
                        }

                        items(group.recordings, key = { it.id }) { rec ->
                            val isSelected = rec.id in selectedIds
                            val isTransferred = manager.isTransferredToActive(rec)
                            val thumbFile = remember(rec.id, rec.thumbnailFileName) {
                                manager.repository.thumbnailFile(rec)
                            }
                            RecordingRowCard(
                                recording = rec,
                                thumbnailFile = thumbFile,
                                selectionMode = isSelectionMode,
                                selected = isSelected,
                                transferred = isTransferred,
                                canDelete = !isSelectionMode && (state.activeQueue?.isActive != true),
                                onClick = {
                                    if (isSelectionMode) {
                                        selectedIds = if (isSelected) selectedIds - rec.id else selectedIds + rec.id
                                    } else {
                                        onOpenPlayback(rec)
                                    }
                                },
                                onDeleteClick = { pendingDelete = rec }
                            )
                        }
                    }
                }
            }
        }

        // 多选底部发送浮层
        if (isSelectionMode) {
            val selectedList = state.recordings.filter { it.id in selectedIds }
            val totalBytes = selectedList.sumOf { it.fileSize }
            Surface(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .padding(start = 16.dp, end = 16.dp, bottom = 92.dp),
                shape = RoundedCornerShape(18.dp),
                color = LeapCamColors.Surface1.copy(alpha = 0.98f),
                border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
            ) {
                Column(modifier = Modifier.padding(14.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column {
                            Text(
                                text = "已选 ${selectedList.size} 段 · ${MediaLibraryLogic.formatFileSize(totalBytes)}",
                                color = LeapCamColors.TextPrimary,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                            Text(
                                text = activeComputer?.let { "发往 ${it.name}" } ?: "发送前将引导扫码连接电脑",
                                color = LeapCamColors.TextSecondary,
                                fontSize = 11.sp
                            )
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            SmallActionChip("选未传", accent = true) {
                                selectedIds = state.recordings
                                    .filter { !manager.isTransferredToActive(it) }
                                    .map { it.id }
                                    .toSet()
                            }
                            SmallActionChip("全选", accent = false) {
                                selectedIds = state.recordings.map { it.id }.toSet()
                            }
                        }
                    }
                    Spacer(modifier = Modifier.height(10.dp))
                    Button(
                        onClick = {
                            if (selectedIds.isEmpty()) return@Button
                            val (unsent, dup) = MediaLibraryLogic.partitionSelection(
                                selectedIds = selectedIds,
                                recordings = state.recordings,
                                etagProvider = { manager.etagFor(it) },
                                transferredMap = transferredMap
                            )
                            if (dup.isNotEmpty() && activeComputer != null) {
                                duplicateConfirm = unsent to dup
                            } else {
                                triggerSend(selectedIds.toList())
                            }
                        },
                        enabled = selectedIds.isNotEmpty(),
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(44.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = LeapCamColors.Mint,
                            contentColor = Color(0xFF041418)
                        )
                    ) {
                        val targetLabel = activeComputer?.name ?: "电脑"
                        Text(
                            text = "传到 $targetLabel (${selectedIds.size} 段) →",
                            fontWeight = FontWeight.Bold,
                            fontSize = 14.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }

    // 删除确认弹窗
    pendingDelete?.let { rec ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            containerColor = LeapCamColors.Surface1,
            title = { Text("删除这段录像？", color = LeapCamColors.TextPrimary) },
            text = {
                Text(
                    "将从手机私有媒体库彻底删除原片（${MediaLibraryLogic.formatFileSize(rec.fileSize)}），已传到电脑的副本不受影响。",
                    color = LeapCamColors.TextSecondary
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    manager.deleteRecording(rec.id)
                    selectedIds = selectedIds - rec.id
                    pendingDelete = null
                }) {
                    Text("删除", color = LeapCamColors.CoralRed, fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) {
                    Text("取消", color = LeapCamColors.TextSecondary)
                }
            }
        )
    }

    // 重复发送确认弹窗
    duplicateConfirm?.let { (unsent, dup) ->
        AlertDialog(
            onDismissRequest = { duplicateConfirm = null },
            containerColor = LeapCamColors.Surface1,
            title = { Text("包含已传过的视频", color = LeapCamColors.TextPrimary) },
            text = {
                Text(
                    if (unsent.isNotEmpty()) {
                        "已选中 ${dup.size} 段传到该电脑的旧视频和 ${unsent.size} 段未传视频。同合辑同版本由电脑自动复用免重下。"
                    } else {
                        "所选 ${dup.size} 段视频均已传过这台电脑，是否仍要重新发送？"
                    },
                    color = LeapCamColors.TextSecondary
                )
            },
            confirmButton = {
                if (unsent.isNotEmpty()) {
                    TextButton(onClick = {
                        duplicateConfirm = null
                        triggerSend(unsent)
                    }) {
                        Text("仅传未传 (${unsent.size})", color = LeapCamColors.Mint, fontWeight = FontWeight.Bold)
                    }
                } else {
                    TextButton(onClick = {
                        duplicateConfirm = null
                        triggerSend(dup)
                    }) {
                        Text("仍要重传", color = LeapCamColors.Mint, fontWeight = FontWeight.Bold)
                    }
                }
            },
            dismissButton = {
                if (unsent.isNotEmpty()) {
                    TextButton(onClick = {
                        duplicateConfirm = null
                        triggerSend(unsent + dup)
                    }) {
                        Text("全部发送", color = LeapCamColors.TextPrimary)
                    }
                } else {
                    TextButton(onClick = { duplicateConfirm = null }) {
                        Text("取消", color = LeapCamColors.TextSecondary)
                    }
                }
            }
        )
    }
}

@Composable
private fun SmallActionChip(label: String, accent: Boolean, onClick: () -> Unit) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = if (accent) LeapCamColors.MintSoft else LeapCamColors.Surface2,
        border = BorderStroke(1.dp, if (accent) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle),
        modifier = Modifier.clickable(onClick = onClick)
    ) {
        Text(
            text = label,
            color = if (accent) LeapCamColors.Mint else LeapCamColors.TextPrimary,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
        )
    }
}

@Composable
private fun RecordingRowCard(
    recording: RecordingMetadata,
    thumbnailFile: File?,
    selectionMode: Boolean,
    selected: Boolean,
    transferred: Boolean,
    canDelete: Boolean,
    onClick: () -> Unit,
    onDeleteClick: () -> Unit
) {
    val thumbBitmap by produceState<android.graphics.Bitmap?>(initialValue = null, thumbnailFile) {
        value = withContext(Dispatchers.IO) {
            thumbnailFile?.takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.absolutePath) }
        }
    }
    val timeText = remember(recording.createdAt) {
        runCatching {
            Instant.parse(recording.createdAt)
                .atZone(ZoneId.systemDefault())
                .format(DateTimeFormatter.ofPattern("HH:mm:ss"))
        }.getOrElse { "--:--:--" }
    }

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = if (selected) LeapCamColors.Surface2 else LeapCamColors.Surface1,
        border = BorderStroke(1.dp, if (selected) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (selectionMode) {
                Icon(
                    imageVector = if (selected) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,
                    contentDescription = null,
                    tint = if (selected) LeapCamColors.Mint else LeapCamColors.TextTertiary,
                    modifier = Modifier
                        .padding(end = 10.dp)
                        .size(22.dp)
                )
            }

            Box(
                modifier = Modifier
                    .width(88.dp)
                    .height(54.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color(0xFF0A161E)),
                contentAlignment = Alignment.Center
            ) {
                if (thumbBitmap != null) {
                    Image(
                        bitmap = thumbBitmap!!.asImageBitmap(),
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                } else {
                    Icon(
                        imageVector = Icons.Outlined.PlayArrow,
                        contentDescription = null,
                        tint = LeapCamColors.Mint,
                        modifier = Modifier.size(22.dp)
                    )
                }
                Box(
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(4.dp)
                        .clip(RoundedCornerShape(4.dp))
                        .background(Color.Black.copy(alpha = 0.72f))
                        .padding(horizontal = 4.dp, vertical = 1.dp)
                ) {
                    Text(
                        text = MediaLibraryLogic.formatDuration(recording.duration),
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium
                    )
                }
            }

            Spacer(modifier = Modifier.width(12.dp))

            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = timeText,
                    color = LeapCamColors.TextPrimary,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold
                )
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = "${recording.resolution} · ${recording.fps}fps · ${MediaLibraryLogic.formatFileSize(recording.fileSize)}",
                    color = LeapCamColors.TextSecondary,
                    fontSize = 11.sp
                )
                if (recording.markers.isNotEmpty() || transferred) {
                    Spacer(modifier = Modifier.height(5.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (recording.markers.isNotEmpty()) {
                            Surface(
                                shape = RoundedCornerShape(6.dp),
                                color = LeapCamColors.AmberSoft
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.BookmarkBorder,
                                        contentDescription = null,
                                        tint = LeapCamColors.Amber,
                                        modifier = Modifier.size(11.dp)
                                    )
                                    Text(
                                        text = "${recording.markers.size} 个标记",
                                        color = LeapCamColors.Amber,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                }
                            }
                        }
                        if (transferred) {
                            Surface(
                                shape = RoundedCornerShape(6.dp),
                                color = LeapCamColors.MintSoft
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(3.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Outlined.Check,
                                        contentDescription = null,
                                        tint = LeapCamColors.Mint,
                                        modifier = Modifier.size(11.dp)
                                    )
                                    Text(
                                        text = "已传",
                                        color = LeapCamColors.Mint,
                                        fontSize = 10.sp,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (canDelete) {
                IconButton(onClick = onDeleteClick) {
                    Icon(
                        imageVector = Icons.Outlined.DeleteOutline,
                        contentDescription = "删除",
                        tint = LeapCamColors.TextTertiary,
                        modifier = Modifier.size(20.dp)
                    )
                }
            }
        }
    }
}
