package com.leapcam.android.ui.transfer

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
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.Public
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.leapcam.android.transfer.WirelessTransferManager
import com.leapcam.android.ui.theme.LeapCamColors

@Composable
fun ConnectComputerScreen(
    manager: WirelessTransferManager,
    pendingSelectedIds: List<String>,
    onBack: () -> Unit,
    onOpenQrScanner: () -> Unit,
    onOpenBrowserTransfer: () -> Unit
) {
    val state by manager.uiState.collectAsState()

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
                text = "连接电脑",
                color = LeapCamColors.TextPrimary,
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold
            )
            Spacer(modifier = Modifier.weight(1f))
            if (state.isServerRunning) {
                TextButton(onClick = { manager.stopService() }) {
                    Text("停止服务", color = LeapCamColors.CoralRed, fontSize = 13.sp)
                }
            }
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 扫码直连主卡片
            Surface(
                shape = RoundedCornerShape(18.dp),
                color = LeapCamColors.Surface1,
                border = BorderStroke(1.dp, LeapCamColors.MintBorder)
            ) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            imageVector = Icons.Outlined.QrCodeScanner,
                            contentDescription = null,
                            tint = LeapCamColors.Mint,
                            modifier = Modifier.size(26.dp)
                        )
                        Spacer(modifier = Modifier.width(10.dp))
                        Column {
                            Text(
                                text = "扫电脑二维码直连",
                                color = LeapCamColors.TextPrimary,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.Bold
                            )
                            Text(
                                text = "打开电脑端「手机接收」，扫码自动信任并立即开始传输。",
                                color = LeapCamColors.TextSecondary,
                                fontSize = 12.sp
                            )
                        }
                    }
                    Spacer(modifier = Modifier.height(14.dp))
                    Button(
                        onClick = onOpenQrScanner,
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(46.dp),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = LeapCamColors.Mint,
                            contentColor = Color(0xFF041418)
                        )
                    ) {
                        Icon(Icons.Outlined.QrCodeScanner, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(
                            text = if (pendingSelectedIds.isNotEmpty()) {
                                "扫码连接并传 ${pendingSelectedIds.size} 段"
                            } else {
                                "扫码连接电脑"
                            },
                            fontWeight = FontWeight.Bold,
                            fontSize = 14.sp
                        )
                    }
                }
            }

            // 状态或错误提示
            state.statusMessage?.let { msg ->
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = LeapCamColors.MintSoft,
                    border = BorderStroke(1.dp, LeapCamColors.MintBorder)
                ) {
                    Text(
                        text = msg,
                        color = LeapCamColors.Mint,
                        fontSize = 12.sp,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 10.dp)
                    )
                }
            }
            state.errorMessage?.let { err ->
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = LeapCamColors.CoralSoft,
                    border = BorderStroke(1.dp, LeapCamColors.CoralRed.copy(alpha = 0.6f))
                ) {
                    Text(
                        text = err,
                        color = LeapCamColors.CoralRed,
                        fontSize = 12.sp,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 10.dp)
                    )
                }
            }

            // 待审批配对请求
            if (state.pendingPairings.isNotEmpty()) {
                Text(
                    text = "待确认配对请求",
                    color = LeapCamColors.Amber,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold
                )
                state.pendingPairings.forEach { req ->
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = LeapCamColors.Surface1,
                        border = BorderStroke(1.dp, LeapCamColors.Amber.copy(alpha = 0.5f))
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(req.name, color = LeapCamColors.TextPrimary, fontWeight = FontWeight.SemiBold)
                                Text(req.platform, color = LeapCamColors.TextSecondary, fontSize = 12.sp)
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                TextButton(onClick = { manager.denyPairing(req.id) }) {
                                    Text("拒绝", color = LeapCamColors.CoralRed)
                                }
                                Button(
                                    onClick = { manager.approvePairing(req.id) },
                                    colors = ButtonDefaults.buttonColors(
                                        containerColor = LeapCamColors.Mint,
                                        contentColor = Color(0xFF041418)
                                    ),
                                    shape = RoundedCornerShape(10.dp)
                                ) {
                                    Text("允许并记住", fontWeight = FontWeight.Bold, fontSize = 12.sp)
                                }
                            }
                        }
                    }
                }
            }

            // 已信任电脑列表
            Text(
                text = "已信任电脑",
                color = LeapCamColors.TextSecondary,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium
            )
            if (state.trustedComputers.isEmpty()) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = LeapCamColors.Surface1,
                    border = BorderStroke(1.dp, LeapCamColors.BorderSubtle)
                ) {
                    Text(
                        text = "暂无已信任电脑，扫描电脑端二维码即可自动建立信任。",
                        color = LeapCamColors.TextSecondary,
                        fontSize = 13.sp,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(16.dp)
                    )
                }
            } else {
                state.trustedComputers.forEach { pc ->
                    val isActive = pc.id == state.activeComputer?.id
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = if (isActive) LeapCamColors.Surface2 else LeapCamColors.Surface1,
                        border = BorderStroke(
                            1.dp,
                            if (isActive) LeapCamColors.MintBorder else LeapCamColors.BorderSubtle
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { manager.setActiveComputer(pc.id) }
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                imageVector = if (isActive) Icons.Outlined.CheckCircle else Icons.Outlined.RadioButtonUnchecked,
                                contentDescription = null,
                                tint = if (isActive) LeapCamColors.Mint else LeapCamColors.TextTertiary,
                                modifier = Modifier.size(20.dp)
                            )
                            Spacer(modifier = Modifier.width(12.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = pc.name,
                                    color = LeapCamColors.TextPrimary,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text(
                                    text = if (isActive) "${pc.platform} · 当前默认目标电脑" else pc.platform,
                                    color = if (isActive) LeapCamColors.Mint else LeapCamColors.TextSecondary,
                                    fontSize = 11.sp
                                )
                            }
                            TextButton(onClick = { manager.revokeComputer(pc.id) }) {
                                Text("撤销", color = LeapCamColors.CoralRed, fontSize = 13.sp)
                            }
                        }
                    }
                }
            }

            // 备用：浏览器直接下载入口
            Surface(
                shape = RoundedCornerShape(14.dp),
                color = LeapCamColors.Surface1,
                border = BorderStroke(1.dp, LeapCamColors.BorderSubtle),
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(onClick = onOpenBrowserTransfer)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Public,
                        contentDescription = null,
                        tint = LeapCamColors.TextSecondary,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(10.dp))
                    Text(
                        text = "备用：电脑浏览器直接下载",
                        color = LeapCamColors.TextPrimary,
                        fontSize = 14.sp,
                        modifier = Modifier.weight(1f)
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Outlined.KeyboardArrowRight,
                        contentDescription = null,
                        tint = LeapCamColors.TextTertiary
                    )
                }
            }
            Spacer(modifier = Modifier.height(24.dp))
        }
    }
}
