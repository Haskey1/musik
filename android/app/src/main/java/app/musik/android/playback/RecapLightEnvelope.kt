package app.musik.android.playback

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaDataSource
import android.media.MediaExtractor
import android.media.MediaFormat
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.sqrt

internal class RecapClipSource(private val bytes: ByteArray) : MediaDataSource() {
    override fun getSize() = bytes.size.toLong()
    override fun close() = Unit
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position >= bytes.size) return -1
        val start = position.toInt()
        val count = minOf(size, bytes.size - start)
        bytes.copyInto(buffer, offset, start, start + count)
        return count
    }
}

internal class RecapLightEnvelope(private val samples: List<AudioLight>) {
    fun at(milliseconds: Int): AudioLight = samples.getOrElse(milliseconds / 40) { AudioLight() }

    companion object {
        suspend fun decode(bytes: ByteArray): RecapLightEnvelope {
            val extractor = MediaExtractor()
            var codec: MediaCodec? = null
            try {
                extractor.setDataSource(RecapClipSource(bytes))
                val track = (0 until extractor.trackCount).first {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
                }
                extractor.selectTrack(track)
                val format = extractor.getTrackFormat(track)
                val decoder = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
                codec = decoder
                decoder.configure(format, null, null, 0)
                decoder.start()
                val info = MediaCodec.BufferInfo()
                var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                var floatPcm = false
                var inputEnded = false
                var outputEnded = false
                var idle = 0
                var frames = 0
                var energy = 0f
                var bass = 0f
                var peak = 0f
                var low = 0f
                val output = mutableListOf<AudioLight>()
                fun finishFrame() {
                    val rms = sqrt(energy / frames)
                    output.add(AudioLight((rms * 3f).coerceIn(0f, 1f),
                        (sqrt(bass / frames) * 4f).coerceIn(0f, 1f),
                        ((peak - rms) * 1.8f).coerceIn(0f, 1f)))
                    frames = 0
                    energy = 0f
                    bass = 0f
                    peak = 0f
                }
                while (!outputEnded && idle < 60 && output.size < 750) {
                    currentCoroutineContext().ensureActive()
                    if (!inputEnded) {
                        val input = decoder.dequeueInputBuffer(5_000)
                        if (input >= 0) {
                            val buffer = requireNotNull(decoder.getInputBuffer(input))
                            val size = extractor.readSampleData(buffer, 0)
                            inputEnded = size < 0
                            decoder.queueInputBuffer(input, 0, size.coerceAtLeast(0),
                                if (inputEnded) 0 else extractor.sampleTime,
                                if (inputEnded) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                            if (!inputEnded) extractor.advance()
                        }
                    }
                    val index = decoder.dequeueOutputBuffer(info, 5_000)
                    if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val pcm = decoder.outputFormat
                        rate = pcm.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = pcm.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floatPcm = pcm.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            pcm.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    } else if (index >= 0) {
                        idle = 0
                        val pcm = requireNotNull(decoder.getOutputBuffer(index)).order(ByteOrder.nativeOrder())
                        val bytesPerSample = if (floatPcm) 4 else 2
                        val frameSize = channels * bytesPerSample
                        val coefficient = (650f / rate).coerceIn(0f, 1f)
                        var offset = info.offset
                        while (offset + frameSize <= info.offset + info.size) {
                            val sample = if (floatPcm) pcm.getFloat(offset) else pcm.getShort(offset) / 32768f
                            offset += frameSize
                            low += (sample - low) * coefficient
                            energy += sample * sample
                            bass += low * low
                            peak = maxOf(peak, abs(sample))
                            if (++frames >= rate / 25) finishFrame()
                        }
                        outputEnded = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        decoder.releaseOutputBuffer(index, false)
                    } else {
                        idle++
                    }
                }
                if (frames > 0) finishFrame()
                return RecapLightEnvelope(output)
            } finally {
                codec?.release()
                extractor.release()
            }
        }
    }
}
