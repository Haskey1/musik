package app.musik.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import app.musik.android.playback.AudioLight
import kotlinx.coroutines.isActive
import kotlin.math.cos
import kotlin.math.sin

/** Soft light drifts even in silence, and brightens without following every PCM peak. */
@Composable
internal fun MusicMist(
    modifier: Modifier,
    tint: Color,
    animate: Boolean,
    readLight: () -> AudioLight = { AudioLight() },
) {
    val sample by rememberUpdatedState(readLight)
    var time by remember { mutableFloatStateOf(0f) }
    var light by remember { mutableStateOf(AudioLight()) }
    LaunchedEffect(animate) {
        if (!animate) return@LaunchedEffect
        var previous = 0L
        while (isActive) {
            withFrameNanos { now ->
                if (previous == 0L || now - previous >= 30_000_000L) {
                    if (previous != 0L) time += ((now - previous) / 1e9).toFloat().coerceAtMost(0.1f)
                    val target = sample()
                    fun smooth(from: Float, to: Float) = from + (to - from) * (if (to > from) 0.30f else 0.13f)
                    light = AudioLight(smooth(light.energy, target.energy), smooth(light.bass, target.bass),
                        smooth(light.attack, target.attack))
                    previous = now
                }
            }
        }
    }
    Canvas(modifier) {
        val meter = if (animate) light else AudioLight()
        val width = size.width
        val height = size.height
        val radius = maxOf(width, height)
        if (radius <= 0f) return@Canvas
        fun glow(color: Color, strength: Float, x: Float, y: Float, spread: Float) {
            drawRect(Brush.radialGradient(
                listOf(color.copy(alpha = strength), color.copy(alpha = strength * 0.32f), Color.Transparent),
                center = Offset(width * x, height * y), radius = radius * spread,
            ))
        }
        glow(tint, 0.43f + meter.bass * 0.20f, 0.70f + 0.12f * sin(time * 0.58f), 0.48f, 0.62f)
        glow(tint.withBrightness(1.55f), 0.20f + meter.energy * 0.27f,
            0.50f + 0.20f * cos(time * 0.38f), 0.81f, 0.46f + meter.bass * 0.07f)
        glow(Color(0xFFFFE6B9), 0.06f + meter.attack * 0.19f,
            0.64f + 0.10f * sin(time * 0.73f), 0.77f - 0.09f * meter.attack, 0.30f)
    }
}
