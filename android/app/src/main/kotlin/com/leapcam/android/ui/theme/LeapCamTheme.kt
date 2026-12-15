package com.leapcam.android.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

object LeapCamColors {
    val CanvasBg = Color(0xFF060B0F)
    val Surface1 = Color(0xFF0E171F)
    val Surface2 = Color(0xFF15222D)
    val BorderSubtle = Color(0x1FD6EAF2)
    val Mint = Color(0xFF4EE0C6)
    val MintSoft = Color(0x264EE0C6)
    val MintBorder = Color(0x664EE0C6)
    val Amber = Color(0xFFF5A623)
    val AmberSoft = Color(0x26F5A623)
    val CoralRed = Color(0xFFF25C54)
    val CoralSoft = Color(0x26F25C54)
    val TextPrimary = Color(0xFFF2F7F9)
    val TextSecondary = Color(0xFF8BA1AC)
    val TextTertiary = Color(0xFF5D7380)
}

private val LeapCamDarkScheme = darkColorScheme(
    primary = LeapCamColors.Mint,
    onPrimary = Color(0xFF041418),
    secondary = LeapCamColors.Amber,
    onSecondary = Color(0xFF1A1204),
    error = LeapCamColors.CoralRed,
    background = LeapCamColors.CanvasBg,
    onBackground = LeapCamColors.TextPrimary,
    surface = LeapCamColors.Surface1,
    onSurface = LeapCamColors.TextPrimary,
    surfaceVariant = LeapCamColors.Surface2,
    onSurfaceVariant = LeapCamColors.TextSecondary,
    outline = LeapCamColors.BorderSubtle
)

@Composable
fun LeapCamTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = LeapCamDarkScheme,
        content = content
    )
}
