package com.zendergod.roomops

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import kotlin.math.cos
import kotlin.math.sin

@Composable
fun FpsOverlayCanvas(ui: GameUiState, modifier: Modifier = Modifier) {
    Canvas(modifier = modifier.fillMaxSize()) {
        val w = size.width
        val h = size.height

        // 1. Bot Breach 3D-projected armored tactical drones + edge radar hints
        if (ui.mode == GameMode.BOT_BREACH) {
            var offLeft = false
            var offRight = false
            for (drone in ui.drones.sortedByDescending { it.dist }) {
                val proj = projectDrone(drone, ui.cameraYawDeg, ui.cameraPitchDeg)
                if (proj == null) {
                    val delta = angleDelta(drone.yawDeg, ui.cameraYawDeg)
                    if (delta < 0f) offLeft = true else offRight = true
                    continue
                }
                drawDrone(drone, proj.x * w, proj.y * h, proj.scale * minOf(w, h) * 0.14f)
            }
            if (offLeft) drawEdgeRadarArrow(isLeft = true)
            if (offRight) drawEdgeRadarArrow(isLeft = false)
        }

        // 2. Live Tag / Area Ops ML Kit person lock boxes + gold headshot rings
        if (ui.mode == GameMode.LIVE_TAG || ui.mode == GameMode.AREA_OPS) {
            for (person in ui.detectedPeople) {
                drawPersonLock(person)
            }
        }

        // 3. Neon tracer bolts
        for (bolt in ui.tracers) {
            val c = Color(bolt.colorHex)
            drawLine(
                color = c.copy(alpha = bolt.life.coerceIn(0f, 1f)),
                start = Offset(bolt.startX * w, bolt.startY * h),
                end = Offset(bolt.endX * w, bolt.endY * h),
                strokeWidth = 6f * bolt.life,
                cap = StrokeCap.Round
            )
            drawLine(
                color = Color.White.copy(alpha = (bolt.life * 0.85f).coerceIn(0f, 1f)),
                start = Offset(bolt.startX * w, bolt.startY * h),
                end = Offset(bolt.endX * w, bolt.endY * h),
                strokeWidth = 2.5f * bolt.life,
                cap = StrokeCap.Round
            )
        }

        // 4. Impact spark bursts
        for (burst in ui.sparks) {
            val cx = burst.x * w
            val cy = burst.y * h
            val progress = 1f - burst.life
            val radius = (18f + progress * 58f)
            val c = Color(burst.colorHex).copy(alpha = burst.life.coerceIn(0f, 1f))
            for (i in 0 until 8) {
                val angle = i * (Math.PI / 4.0) + progress * 0.5
                val r0 = radius * 0.35f
                val sx = cx + (cos(angle) * r0).toFloat()
                val sy = cy + (sin(angle) * r0).toFloat()
                val ex = cx + (cos(angle) * radius).toFloat()
                val ey = cy + (sin(angle) * radius).toFloat()
                drawLine(color = c, start = Offset(sx, sy), end = Offset(ex, ey), strokeWidth = 4f * burst.life, cap = StrokeCap.Round)
            }
        }

        // 5. Stylized first-person weapon model
        drawWeaponRig(ui)
    }
}

private fun DrawScope.drawDrone(drone: BotDrone, cx: Float, cy: Float, r: Float) {
    val bodyColor = if (drone.hitFlash > 0.1f) Color(0xFFFFFFFF) else Color(0xFF1E293B)
    val rimColor = when {
        drone.telegraph > 0.2f -> Color(0xFFEF4444)
        drone.hitFlash > 0.1f -> Color(0xFFFACC15)
        else -> Color(0xFF38BDF8)
    }

    // Twin stabilizer wings
    drawRoundRect(
        color = Color(0xFF0F172A),
        topLeft = Offset(cx - r * 1.15f, cy - r * 0.16f),
        size = Size(r * 2.30f, r * 0.32f),
        cornerRadius = CornerRadius(r * 0.12f, r * 0.12f)
    )
    drawRoundRect(
        color = rimColor.copy(alpha = 0.7f),
        topLeft = Offset(cx - r * 1.15f, cy - r * 0.16f),
        size = Size(r * 2.30f, r * 0.32f),
        cornerRadius = CornerRadius(r * 0.12f, r * 0.12f),
        style = Stroke(width = 2.5f)
    )

    // Armored chassis
    drawRoundRect(
        color = bodyColor,
        topLeft = Offset(cx - r * 0.62f, cy - r * 0.45f),
        size = Size(r * 1.24f, r * 0.90f),
        cornerRadius = CornerRadius(r * 0.24f, r * 0.24f)
    )
    drawRoundRect(
        color = rimColor,
        topLeft = Offset(cx - r * 0.62f, cy - r * 0.45f),
        size = Size(r * 1.24f, r * 0.90f),
        cornerRadius = CornerRadius(r * 0.24f, r * 0.24f),
        style = Stroke(width = 3.5f)
    )

    // Glowing optical core (pulses crimson before firing)
    val eyeRadius = r * (0.22f + drone.telegraph * 0.14f)
    drawCircle(
        brush = Brush.radialGradient(
            colors = listOf(Color(0xFFFFE4E6), Color(0xFFEF4444), Color.Transparent),
            center = Offset(cx, cy),
            radius = eyeRadius * 1.8f
        ),
        radius = eyeRadius * 1.8f,
        center = Offset(cx, cy)
    )
    drawCircle(color = Color(0xFFEF4444), radius = eyeRadius, center = Offset(cx, cy))

    // Gold headshot sensor orb above chassis
    val headCenter = Offset(cx, cy - r * 0.68f)
    drawCircle(
        color = Color(0xFFFACC15).copy(alpha = 0.28f),
        radius = r * 0.30f,
        center = headCenter
    )
    drawCircle(
        color = Color(0xFFFACC15),
        radius = r * 0.18f,
        center = headCenter
    )

    // Floating HP bar
    val barW = r * 1.35f
    val barH = (r * 0.12f).coerceAtLeast(6f)
    val barLeft = cx - barW / 2f
    val barTop = cy - r * 1.08f
    val frac = (drone.hp.toFloat() / drone.maxHp.coerceAtLeast(1)).coerceIn(0f, 1f)
    drawRoundRect(
        color = Color.Black.copy(alpha = 0.65f),
        topLeft = Offset(barLeft, barTop),
        size = Size(barW, barH),
        cornerRadius = CornerRadius(barH / 2f, barH / 2f)
    )
    drawRoundRect(
        color = if (frac > 0.4f) Color(0xFF22C55E) else Color(0xFFEF4444),
        topLeft = Offset(barLeft, barTop),
        size = Size(barW * frac, barH),
        cornerRadius = CornerRadius(barH / 2f, barH / 2f)
    )
}

private fun DrawScope.drawEdgeRadarArrow(isLeft: Boolean) {
    val y = size.height * 0.5f
    val x = if (isLeft) 34f else size.width - 34f
    val dir = if (isLeft) -1f else 1f
    val path = Path().apply {
        moveTo(x + dir * 18f, y)
        lineTo(x - dir * 10f, y - 16f)
        lineTo(x - dir * 10f, y + 16f)
        close()
    }
    drawPath(path = path, color = Color(0xFFEF4444).copy(alpha = 0.85f))
}

private fun DrawScope.drawPersonLock(person: DetectedPerson) {
    val l = person.left * size.width
    val t = person.top * size.height
    val r = person.right * size.width
    val b = person.bottom * size.height
    val boxW = (r - l).coerceAtLeast(24f)
    val boxH = (b - t).coerceAtLeast(24f)
    val corner = minOf(boxW, boxH) * 0.22f
    val cyan = Color(0xFF38BDF8)

    // Tactical corner brackets
    drawLine(cyan, Offset(l, t), Offset(l + corner, t), 4f)
    drawLine(cyan, Offset(l, t), Offset(l, t + corner), 4f)
    drawLine(cyan, Offset(r, t), Offset(r - corner, t), 4f)
    drawLine(cyan, Offset(r, t), Offset(r, t + corner), 4f)
    drawLine(cyan, Offset(l, b), Offset(l + corner, b), 4f)
    drawLine(cyan, Offset(l, b), Offset(l, b - corner), 4f)
    drawLine(cyan, Offset(r, b), Offset(r - corner, b), 4f)
    drawLine(cyan, Offset(r, b), Offset(r, b - corner), 4f)

    // Gold headshot target ring
    val hx = person.headX * size.width
    val hy = person.headY * size.height
    val hr = (boxW * 0.24f).coerceIn(22f, 64f)
    drawCircle(
        color = Color(0xFFFACC15),
        radius = hr,
        center = Offset(hx, hy),
        style = Stroke(width = 3.5f)
    )
    drawCircle(
        color = Color(0xFFFACC15).copy(alpha = 0.16f),
        radius = hr,
        center = Offset(hx, hy)
    )
}

private fun DrawScope.drawWeaponRig(ui: GameUiState) {
    val w = size.width
    val h = size.height
    val accent = Color(ui.weapon.accentHex)

    val baseX = if (ui.isAds) w * 0.50f else w * 0.72f
    val baseY = if (ui.isAds) h * 0.86f else h * 0.87f
    val reloadDrop = if (ui.isReloading) sin(ui.reloadProgress * Math.PI).toFloat() * h * 0.12f else 0f
    val cx = baseX + ui.swayX * 1.4f
    val cy = baseY + ui.swayY * 1.1f + ui.recoil * 34f + reloadDrop
    val tiltDeg = (if (ui.isAds) 0f else -11f) + (if (ui.isReloading) 18f else 0f) - ui.recoil * 4f
    val scale = minOf(w, h) * (if (ui.isAds) 0.0022f else 0.0020f)

    // Golden muzzle flash star
    if (ui.muzzleFlash > 0.05f) {
        val mx = cx - (if (ui.isAds) 0f else 36f * scale)
        val my = cy - 160f * scale
        val r = (48f + ui.muzzleFlash * 55f) * scale
        drawCircle(
            brush = Brush.radialGradient(
                colors = listOf(Color.White, Color(0xFFFACC15), Color(0xFFFF6B35).copy(alpha = 0.4f), Color.Transparent),
                center = Offset(mx, my),
                radius = r
            ),
            radius = r,
            center = Offset(mx, my)
        )
    }

    rotate(degrees = tiltDeg, pivot = Offset(cx, cy)) {
        val barrelW = when (ui.weapon) {
            WeaponType.SHOTGUN -> 44f * scale
            WeaponType.PISTOL -> 28f * scale
            WeaponType.RIFLE -> 34f * scale
        }
        val barrelH = when (ui.weapon) {
            WeaponType.SHOTGUN -> 165f * scale
            WeaponType.PISTOL -> 115f * scale
            WeaponType.RIFLE -> 185f * scale
        }
        // Barrel
        drawRoundRect(
            color = Color(0xFF0F172A),
            topLeft = Offset(cx - barrelW / 2f, cy - barrelH),
            size = Size(barrelW, barrelH),
            cornerRadius = CornerRadius(8f * scale, 8f * scale)
        )
        // Receiver body
        val bodyW = 92f * scale
        val bodyH = 148f * scale
        drawRoundRect(
            color = Color(0xFF1E293B),
            topLeft = Offset(cx - bodyW / 2f, cy - bodyH * 0.55f),
            size = Size(bodyW, bodyH),
            cornerRadius = CornerRadius(14f * scale, 14f * scale)
        )
        drawRoundRect(
            color = Color(0xFF475569),
            topLeft = Offset(cx - bodyW / 2f, cy - bodyH * 0.55f),
            size = Size(bodyW, bodyH),
            cornerRadius = CornerRadius(14f * scale, 14f * scale),
            style = Stroke(width = 2.5f)
        )
        // Glowing accent energy rails
        drawRoundRect(
            color = accent,
            topLeft = Offset(cx - bodyW * 0.38f, cy - bodyH * 0.42f),
            size = Size(7f * scale, bodyH * 0.62f),
            cornerRadius = CornerRadius(4f * scale, 4f * scale)
        )
        drawRoundRect(
            color = accent,
            topLeft = Offset(cx + bodyW * 0.38f - 7f * scale, cy - bodyH * 0.42f),
            size = Size(7f * scale, bodyH * 0.62f),
            cornerRadius = CornerRadius(4f * scale, 4f * scale)
        )
        // Holographic reflex sight frame + glowing dot
        val sightW = 46f * scale
        val sightH = 32f * scale
        val sightTop = cy - bodyH * 0.78f
        drawRoundRect(
            color = Color(0xFF334155),
            topLeft = Offset(cx - sightW / 2f, sightTop),
            size = Size(sightW, sightH),
            cornerRadius = CornerRadius(6f * scale, 6f * scale),
            style = Stroke(width = 3.5f)
        )
        drawCircle(
            color = accent,
            radius = 4.5f * scale,
            center = Offset(cx, sightTop + sightH / 2f)
        )
    }
}
