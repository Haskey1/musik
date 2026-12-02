package app.musik.android.playback

import androidx.media3.common.C
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.sqrt

internal data class AudioLight(val energy: Float = 0f, val bass: Float = 0f, val attack: Float = 0f)

/** Audio thread writes a small snapshot. Only visible artwork reads it. */
internal class AudioLightMeter {
    @Volatile private var last = AudioLight()
    @Volatile private var readAt = 0L
    @Volatile private var measuredAt = 0L
    private var low = 0f

    fun snapshot(): AudioLight {
        val now = System.nanoTime()
        readAt = now
        return if (now - measuredAt < 220_000_000L) last else AudioLight()
    }

    fun measure(buffer: ByteBuffer, encoding: Int, channels: Int, sampleRate: Double) {
        val now = System.nanoTime()
        if (now - readAt > 800_000_000L || now - measuredAt < 30_000_000L) return
        val isFloat = encoding == C.ENCODING_PCM_FLOAT
        val bytes = if (isFloat) 4 else 2
        val frameSize = bytes * channels
        val pcm = buffer.duplicate().order(ByteOrder.nativeOrder())
        val frames = (pcm.remaining() / frameSize).coerceAtMost(1024)
        if (frames == 0) return
        val smoothing = (650 / sampleRate).toFloat().coerceIn(0f, 1f)
        var energy = 0f
        var bass = 0f
        var peak = 0f
        var offset = pcm.position()
        repeat(frames) {
            val sample = if (isFloat) pcm.getFloat(offset) else pcm.getShort(offset) / 32768f
            offset += frameSize
            low += (sample - low) * smoothing
            energy += sample * sample
            bass += low * low
            peak = maxOf(peak, abs(sample))
        }
        val rms = sqrt(energy / frames)
        last = AudioLight(
            (rms * 3f).coerceIn(0f, 1f),
            (sqrt(bass / frames) * 4f).coerceIn(0f, 1f),
            ((peak - rms) * 1.8f).coerceIn(0f, 1f),
        )
        measuredAt = now
    }
}
