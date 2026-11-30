package com.example.chat

import com.cloudwebrtc.webrtc.audio.AudioProcessingAdapter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.sin

/**
 * Changes this phone's voice in a call before it is sent: bigger (lower), smaller
 * (higher), alien, robot, or with an echo. WebRTC hands over each 10 ms of the
 * microphone after its own echo and noise cleanup. The web twin is web/voice_fx.js.
 */
object VoiceFx : AudioProcessingAdapter.ExternalAudioFrameProcessing {
    private const val SIZE = 1 shl 15
    private const val MASK = SIZE - 1

    /** Pitch is moved by reading back through the last this-many seconds. */
    private const val GRAIN = 0.04

    @Volatile var voice = "normal"
        set(value) {
            if (value != field) fresh = true
            field = value
        }

    @Volatile private var fresh = true
    private val heard = FloatArray(SIZE) // the voice as it came in
    private val sent = FloatArray(SIZE) // the voice as it went out, for echoes
    private var at = 0
    private var phase = 0.0
    private var clock = 0.0 // seconds, wrapping each second, for the wobbles
    private var rate = 48000

    override fun initialize(sampleRateHz: Int, numChannels: Int) {
        fresh = true
    }

    override fun reset(newRate: Int) {
        fresh = true
    }

    override fun process(numBands: Int, numFrames: Int, buffer: ByteBuffer) {
        val v = voice
        if (v == "normal" || numFrames <= 0) return
        if (fresh) {
            heard.fill(0f)
            sent.fill(0f)
            phase = 0.0
            fresh = false
        }
        rate = numFrames * 100 // each call is 10 ms
        buffer.order(ByteOrder.nativeOrder())
        // Samples come as floats on the 16-bit scale; older builds sent 16-bit numbers.
        val floats = buffer.capacity() >= numFrames * 4
        for (i in 0 until numFrames) {
            val x = if (floats) buffer.getFloat(i * 4) else buffer.getShort(i * 2).toFloat()
            val y = shape(v, x).coerceIn(-32767f, 32767f)
            if (floats) buffer.putFloat(i * 4, y) else buffer.putShort(i * 2, y.toInt().toShort())
        }
    }

    private fun shape(v: String, x: Float): Float {
        heard[at] = x
        clock = (clock + 1.0 / rate) % 1.0
        val y = when (v) {
            "deep" -> shift(0.7)
            "high" -> shift(1.7)
            "alien" -> shift(1.35 + 0.12 * sin(2 * PI * 5 * clock)) + 0.35f * sent[(at - (0.09 * rate).toInt()) and MASK]
            "robot" -> x * 1.6f * sin(2 * PI * 60 * clock).toFloat()
            "echo" -> x + 0.5f * sent[(at - (0.25 * rate).toInt()) and MASK]
            else -> x
        }
        sent[at] = y
        at = (at + 1) and MASK
        return y
    }

    /**
     * Two read heads slide through what was just heard at [ratio] times the speed
     * it came in; each fades out as it jumps back, while the other is loudest.
     */
    private fun shift(ratio: Double): Float {
        val grain = GRAIN * rate
        phase = (phase + (1 - ratio) / grain).mod(1.0)
        var y = 0.0
        for (k in 0..1) {
            val p = (phase + k * 0.5) % 1.0
            val pos = at - 1 - p * grain
            val i = floor(pos).toInt()
            val f = pos - i
            val s = heard[i and MASK] * (1 - f) + heard[(i + 1) and MASK] * f
            val g = sin(PI * p)
            y += s * g * g
        }
        return y.toFloat()
    }
}
