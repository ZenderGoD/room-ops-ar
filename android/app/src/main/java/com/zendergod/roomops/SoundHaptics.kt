package com.zendergod.roomops

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin

/** Procedural zero-asset tactical SFX + VibrationEffect haptics matching iOS SoundHaptics. */
class SoundHaptics(context: Context) {
    private val sampleRate = 44100
    private val pool = Executors.newSingleThreadExecutor()
    private val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
    } else {
        @Suppress("DEPRECATION")
        context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
    }

    fun playShot(weapon: WeaponType) {
        when (weapon) {
            WeaponType.RIFLE -> { vibrate(22, 180); playPcm(makeGunshot(0.11, 140.0, 0.65f)) }
            WeaponType.PISTOL -> { vibrate(16, 150); playPcm(makeGunshot(0.09, 210.0, 0.55f)) }
            WeaponType.SHOTGUN -> { vibrate(42, 255); playPcm(makeGunshot(0.22, 85.0, 0.85f)) }
        }
    }

    fun playHit(headshot: Boolean, killed: Boolean) {
        vibrate(if (headshot || killed) 30 else 12, if (headshot) 220 else 140)
        val freqs = when {
            headshot -> doubleArrayOf(1280.0, 1920.0)
            killed -> doubleArrayOf(880.0, 1180.0)
            else -> doubleArrayOf(1050.0)
        }
        playPcm(makeTone(freqs, if (headshot || killed) 0.11 else 0.045, 0.42f))
    }

    fun playReloadTick() {
        vibrate(14, 120)
        playPcm(makeTone(doubleArrayOf(420.0, 620.0), 0.07, 0.28f))
    }

    fun playReloadDone() {
        vibrate(20, 160)
        playPcm(makeTone(doubleArrayOf(520.0, 820.0), 0.09, 0.32f))
    }

    fun playDamage() {
        vibrate(48, 255)
        playPcm(makeGunshot(0.16, 68.0, 0.35f))
    }

    fun playDeploy() {
        vibrate(20, 140)
        playPcm(makeTone(doubleArrayOf(440.0, 660.0, 880.0), 0.18, 0.30f))
    }

    fun playVictory() {
        vibrate(45, 220)
        playPcm(makeTone(doubleArrayOf(523.25, 659.25, 783.99, 1046.5), 0.36, 0.35f))
    }

    private fun vibrate(ms: Long, amp: Int) {
        try {
            vibrator?.vibrate(VibrationEffect.createOneShot(ms, amp.coerceIn(1, 255)))
        } catch (_: Exception) {}
    }

    private fun playPcm(samples: ShortArray) {
        pool.execute {
            try {
                val track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_GAME)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setSampleRate(sampleRate)
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(samples.size * 2)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build()
                track.write(samples, 0, samples.size)
                track.play()
                Thread.sleep((samples.size * 1000L / sampleRate) + 40L)
                track.release()
            } catch (_: Exception) {}
        }
    }

    private fun makeGunshot(duration: Double, punchHz: Double, crackGain: Float): ShortArray {
        val count = (sampleRate * duration).toInt()
        val out = ShortArray(count)
        var state = 0x12345678
        for (i in 0 until count) {
            val t = i.toDouble() / sampleRate
            val env = exp(-t * (28.0 / maxOf(0.08, duration * 2.5))).toFloat()
            val body = (sin(2.0 * PI * punchHz * exp(-t * 14.0) * t) * exp(-t * 22.0) * 0.85).toFloat()
            state = state * 0x0019660D + 0x3C6EF35F
            val noise = (((state ushr 16) and 0xFFFF) / 32768.0f - 1.0f) * crackGain * env
            val v = ((body + noise) * 0.75f).coerceIn(-0.95f, 0.95f)
            out[i] = (v * Short.MAX_VALUE).toInt().toShort()
        }
        return out
    }

    private fun makeTone(freqs: DoubleArray, duration: Double, gain: Float): ShortArray {
        val count = (sampleRate * duration).toInt()
        val out = ShortArray(count)
        val seg = maxOf(1, count / maxOf(1, freqs.size))
        for (i in 0 until count) {
            val idx = minOf(freqs.size - 1, i / seg)
            val localT = (i % seg).toDouble() / sampleRate
            val localDur = seg.toDouble() / sampleRate
            val env = sin(minOf(1.0, localT / maxOf(0.004, localDur)) * PI).toFloat()
            val v = (sin(2.0 * PI * freqs[idx] * localT).toFloat() * env * gain).coerceIn(-0.95f, 0.95f)
            out[i] = (v * Short.MAX_VALUE).toInt().toShort()
        }
        return out
    }
}
