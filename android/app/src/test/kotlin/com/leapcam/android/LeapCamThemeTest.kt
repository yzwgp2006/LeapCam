package com.leapcam.android

import com.leapcam.android.ui.theme.LeapCamColors
import org.junit.Assert.assertEquals
import org.junit.Test

class LeapCamThemeTest {
    @Test
    fun primaryPaletteMatchesQuietVelocitySpec() {
        assertEquals(0xFF060B0FuL, LeapCamColors.CanvasBg.value shr 32)
        assertEquals(0xFF4EE0C6uL, LeapCamColors.Mint.value shr 32)
        assertEquals(0xFFF5A623uL, LeapCamColors.Amber.value shr 32)
        assertEquals(0xFFF25C54uL, LeapCamColors.CoralRed.value shr 32)
    }
}
