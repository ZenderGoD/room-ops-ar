package com.zendergod.roomops

import androidx.annotation.OptIn
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.pose.PoseDetection
import com.google.mlkit.vision.pose.PoseLandmark
import com.google.mlkit.vision.pose.defaults.PoseDetectorOptions

data class DetectedPerson(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
    val headX: Float,
    val headY: Float
)

/**
 * Throttled (~12.5 Hz) on-device ML Kit Pose analyzer for real-world person & headshot tracking.
 * Only executes inference when Live Tag or Area Ops (2-8P) is active.
 */
class VisionTracker(
    private val isActiveProvider: () -> Boolean,
    private val onPeople: (List<DetectedPerson>) -> Unit
) : ImageAnalysis.Analyzer {

    private val detector = PoseDetection.getClient(
        PoseDetectorOptions.Builder()
            .setDetectorMode(PoseDetectorOptions.STREAM_MODE)
            .build()
    )

    @Volatile private var lastRunMs: Long = 0
    @Volatile private var busy = false

    @OptIn(ExperimentalGetImage::class)
    override fun analyze(imageProxy: ImageProxy) {
        val now = System.currentTimeMillis()
        if (!isActiveProvider() || busy || now - lastRunMs < 80L) {
            imageProxy.close()
            return
        }
        val mediaImage = imageProxy.image
        if (mediaImage == null) {
            imageProxy.close()
            return
        }
        busy = true
        lastRunMs = now
        val rotation = imageProxy.imageInfo.rotationDegrees
        val imgW = if (rotation == 90 || rotation == 270) imageProxy.height.toFloat() else imageProxy.width.toFloat()
        val imgH = if (rotation == 90 || rotation == 270) imageProxy.width.toFloat() else imageProxy.height.toFloat()
        val input = InputImage.fromMediaImage(mediaImage, rotation)

        detector.process(input)
            .addOnSuccessListener { pose ->
                val lms = pose.allPoseLandmarks.filter { it.inFrameLikelihood >= 0.45f }
                if (lms.size >= 4 && imgW > 0f && imgH > 0f) {
                    val minX = (lms.minOf { it.position.x } / imgW).coerceIn(0f, 1f)
                    val maxX = (lms.maxOf { it.position.x } / imgW).coerceIn(0f, 1f)
                    val minY = (lms.minOf { it.position.y } / imgH).coerceIn(0f, 1f)
                    val maxY = (lms.maxOf { it.position.y } / imgH).coerceIn(0f, 1f)
                    val nose = pose.getPoseLandmark(PoseLandmark.NOSE)
                    val hx = ((nose?.position?.x ?: ((minX + maxX) * 0.5f * imgW)) / imgW).coerceIn(0f, 1f)
                    val hy = ((nose?.position?.y ?: ((minY + (maxY - minY) * 0.14f) * imgH)) / imgH).coerceIn(0f, 1f)
                    onPeople(listOf(DetectedPerson(minX, minY, maxX, maxY, hx, hy)))
                } else {
                    onPeople(emptyList())
                }
            }
            .addOnCompleteListener {
                busy = false
                imageProxy.close()
            }
    }

    fun close() {
        try { detector.close() } catch (_: Exception) {}
    }
}
