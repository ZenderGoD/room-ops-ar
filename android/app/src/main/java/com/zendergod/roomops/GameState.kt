package com.zendergod.roomops

import android.content.Context
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.random.Random

enum class GameMode(val title: String, val subtitle: String, val durationSec: Int) {
    BOT_BREACH("Bot Breach", "Solo AR Drones", 90),
    LIVE_TAG("Live Tag", "Camera Laser Tag", 90),
    AREA_OPS("Area Ops (2–8P)", "Local Wi-Fi · Cross-Play", 90)
}

enum class WeaponType(
    val title: String,
    val subtitle: String,
    val damage: Int,
    val headshotDamage: Int,
    val magSize: Int,
    val fireIntervalMs: Long,
    val reloadSeconds: Float,
    val isAutomatic: Boolean,
    val pellets: Int,
    val accentHex: Long
) {
    RIFLE("ARC-7", "Auto Rifle", 34, 68, 30, 115L, 1.55f, true, 1, 0xFF38BDF8L),
    PISTOL("PULSE-9", "Sidearm", 40, 80, 14, 210L, 1.15f, false, 1, 0xFFFACC15L),
    SHOTGUN("BREACH-12", "Scattergun", 26, 48, 6, 620L, 2.0f, false, 5, 0xFFFB7185L)
}

enum class MatchPhase { MENU, PLAYING, VICTORY, DEFEAT }

data class BotDrone(
    val id: Int,
    val yawDeg: Float,
    val pitchDeg: Float,
    val dist: Float,
    val strafeDir: Float,
    val strafeSpeed: Float,
    val hp: Int,
    val maxHp: Int,
    val attackCooldown: Float,
    val telegraph: Float,
    val hitFlash: Float
)

data class TracerBolt(
    val id: Int,
    val startX: Float,
    val startY: Float,
    val endX: Float,
    val endY: Float,
    val colorHex: Long,
    val life: Float
)

data class SparkBurst(
    val id: Int,
    val x: Float,
    val y: Float,
    val colorHex: Long,
    val life: Float
)

data class HitFeedback(
    val headshot: Boolean,
    val kill: Boolean,
    val label: String,
    val ttl: Float = 0.45f
)

data class GameUiState(
    val phase: MatchPhase = MatchPhase.MENU,
    val mode: GameMode = GameMode.BOT_BREACH,
    val weapon: WeaponType = WeaponType.RIFLE,
    val callsign: String = Build.MODEL.ifBlank { "Android" }.take(16),
    val roomNameInput: String = "",
    val squadMode: Boolean = false,
    val hp: Int = 100,
    val ammo: Int = WeaponType.RIFLE.magSize,
    val isReloading: Boolean = false,
    val reloadProgress: Float = 0f,
    val isAds: Boolean = false,
    val timeRemaining: Int = 90,
    val kills: Int = 0,
    val headshots: Int = 0,
    val score: Int = 0,
    val combo: Int = 0,
    val shotsFired: Int = 0,
    val shotsHit: Int = 0,
    val recoil: Float = 0f,
    val muzzleFlash: Float = 0f,
    val damageFlash: Float = 0f,
    val hitFeedback: HitFeedback? = null,
    val killFeed: List<String> = emptyList(),
    val drones: List<BotDrone> = emptyList(),
    val tracers: List<TracerBolt> = emptyList(),
    val sparks: List<SparkBurst> = emptyList(),
    val detectedPeople: List<DetectedPerson> = emptyList(),
    val selectedTargetId: String? = null,
    val respawnCountdown: Int = 0,
    val cameraYawDeg: Float = 0f,
    val cameraPitchDeg: Float = 0f,
    val swayX: Float = 0f,
    val swayY: Float = 0f,
    val showScoreboard: Boolean = false,
    val finalLeaderboard: List<AreaPlayer> = emptyList()
) {
    val accuracyPercent: Int
        get() = if (shotsFired <= 0) 0 else ((shotsHit * 100f) / shotsFired).toInt().coerceIn(0, 100)
}

class GameController(context: Context) {
    val area = LocalAreaTransport(context)
    val sfx = SoundHaptics(context)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val _ui = MutableStateFlow(GameUiState())
    val ui: StateFlow<GameUiState> = _ui.asStateFlow()

    @Volatile private var triggerHeld = false
    @Volatile private var lastShotMs = 0L
    private var loopJob: Job? = null
    private var nextDroneId = 1
    private var nextFxId = 1
    private var soloTimerAccum = 0f
    private var reloadElapsed = 0f

    init {
        area.startBrowsing()

        area.onMatchStarted = {
            beginMatchInternal(GameMode.AREA_OPS)
        }
        area.onTimerTick = { remaining ->
            _ui.update { it.copy(timeRemaining = remaining) }
        }
        area.onMatchEnded = { leaderboard ->
            triggerHeld = false
            val sorted = leaderboard.sortedWith(compareByDescending<AreaPlayer> { it.score }.thenByDescending { it.kills })
            val won = sorted.firstOrNull()?.id == area.localPlayerId
            if (won) sfx.playVictory()
            _ui.update {
                it.copy(
                    phase = if (won) MatchPhase.VICTORY else MatchPhase.DEFEAT,
                    finalLeaderboard = sorted,
                    showScoreboard = false
                )
            }
        }
        area.onAuthoritativeHit = { victimId, dmg, headshot, killed, feed ->
            val isLocalVictim = victimId == area.localPlayerId
            val players = area.players.value
            val me = players.firstOrNull { it.id == area.localPlayerId }
            if (isLocalVictim && dmg > 0) {
                sfx.playDamage()
                _ui.update {
                    it.copy(
                        hp = me?.hp ?: (it.hp - dmg).coerceAtLeast(0),
                        damageFlash = 1f,
                        respawnCountdown = if (killed) 3 else it.respawnCountdown,
                        killFeed = prependFeed(it.killFeed, feed)
                    )
                }
            } else {
                _ui.update {
                    it.copy(
                        hp = me?.hp ?: it.hp,
                        kills = me?.kills ?: it.kills,
                        headshots = me?.headshots ?: it.headshots,
                        score = me?.score ?: it.score,
                        killFeed = prependFeed(it.killFeed, feed)
                    )
                }
            }
        }
    }

    fun isVisionNeeded(): Boolean {
        val st = _ui.value
        return st.phase == MatchPhase.PLAYING && (st.mode == GameMode.LIVE_TAG || st.mode == GameMode.AREA_OPS)
    }

    fun selectMode(mode: GameMode) {
        _ui.update { it.copy(mode = mode) }
    }

    fun selectWeapon(weapon: WeaponType) {
        _ui.update {
            it.copy(
                weapon = weapon,
                ammo = weapon.magSize,
                isReloading = false,
                reloadProgress = 0f
            )
        }
    }

    fun cycleWeapon() {
        val list = WeaponType.entries
        val next = list[(_ui.value.weapon.ordinal + 1) % list.size]
        selectWeapon(next)
        sfx.playReloadTick()
    }

    fun setCallsign(name: String) {
        val cleaned = name.take(16)
        area.localPlayerName = cleaned.ifBlank { "Android" }
        _ui.update { it.copy(callsign = cleaned) }
    }

    fun setRoomNameInput(name: String) {
        _ui.update { it.copy(roomNameInput = name.take(24)) }
    }

    fun setSquadMode(enabled: Boolean) {
        _ui.update { it.copy(squadMode = enabled) }
    }

    fun selectTarget(playerId: String?) {
        _ui.update { it.copy(selectedTargetId = playerId) }
    }

    fun toggleAds() {
        _ui.update { it.copy(isAds = !it.isAds) }
    }

    fun toggleScoreboard() {
        _ui.update { it.copy(showScoreboard = !it.showScoreboard) }
    }

    fun hostAreaRoom() {
        val st = _ui.value
        val callsign = st.callsign.trim().ifEmpty { "Android" }
        val room = st.roomNameInput.trim().ifEmpty { "$callsign's Arena" }
        area.startHosting(room, callsign, st.squadMode)
    }

    fun joinAreaRoom(room: DiscoveredRoom) {
        val callsign = _ui.value.callsign.trim().ifEmpty { "Android" }
        area.join(room, callsign)
    }

    fun leaveAreaRoom() {
        area.leaveRoom()
    }

    fun deploy() {
        val st = _ui.value
        if (st.mode == GameMode.AREA_OPS) {
            if (area.role.value == AreaRole.HOSTING) {
                area.hostStartMatch(GameMode.AREA_OPS.durationSec)
            }
            return
        }
        beginMatchInternal(st.mode)
    }

    fun returnToMenu() {
        triggerHeld = false
        loopJob?.cancel()
        loopJob = null
        _ui.update {
            it.copy(
                phase = MatchPhase.MENU,
                showScoreboard = false,
                isAds = false,
                drones = emptyList(),
                tracers = emptyList(),
                sparks = emptyList(),
                detectedPeople = emptyList()
            )
        }
    }

    fun onGyro(dYawDeg: Float, dPitchDeg: Float) {
        if (_ui.value.phase != MatchPhase.PLAYING) return
        _ui.update { st ->
            val newYaw = wrapAngle(st.cameraYawDeg + dYawDeg)
            val newPitch = (st.cameraPitchDeg + dPitchDeg).coerceIn(-55f, 55f)
            val swayScale = if (st.isAds) 0.45f else 1.25f
            st.copy(
                cameraYawDeg = newYaw,
                cameraPitchDeg = newPitch,
                swayX = (st.swayX + dYawDeg * swayScale).coerceIn(-28f, 28f),
                swayY = (st.swayY + dPitchDeg * swayScale).coerceIn(-22f, 22f)
            )
        }
    }

    fun onPeopleDetected(people: List<DetectedPerson>) {
        if (!isVisionNeeded()) return
        _ui.update { it.copy(detectedPeople = people) }
    }

    fun setTriggerHeld(held: Boolean) {
        triggerHeld = held
        if (held) tryFireShot()
    }

    fun startReload() {
        val st = _ui.value
        if (st.phase != MatchPhase.PLAYING || st.isReloading || st.ammo >= st.weapon.magSize) return
        reloadElapsed = 0f
        sfx.playReloadTick()
        _ui.update { it.copy(isReloading = true, reloadProgress = 0f) }
    }

    private fun beginMatchInternal(mode: GameMode) {
        sfx.playDeploy()
        soloTimerAccum = 0f
        reloadElapsed = 0f
        triggerHeld = false
        val initialDrones = if (mode == GameMode.BOT_BREACH) {
            List(3) { spawnDroneAround(0f, spreadBias = (it - 1) * 22f) }
        } else {
            emptyList()
        }
        val weapon = _ui.value.weapon
        _ui.update {
            it.copy(
                phase = MatchPhase.PLAYING,
                mode = mode,
                hp = 100,
                ammo = weapon.magSize,
                isReloading = false,
                reloadProgress = 0f,
                isAds = false,
                timeRemaining = mode.durationSec,
                kills = 0,
                headshots = 0,
                score = 0,
                combo = 0,
                shotsFired = 0,
                shotsHit = 0,
                recoil = 0f,
                muzzleFlash = 0f,
                damageFlash = 0f,
                hitFeedback = null,
                killFeed = listOf(
                    when (mode) {
                        GameMode.BOT_BREACH -> "BREACH ACTIVE · Eliminate tactical drones"
                        GameMode.LIVE_TAG -> "LIVE TAG · Lock onto targets in camera"
                        GameMode.AREA_OPS -> "AREA OPS LIVE · ${area.players.value.size} players connected"
                    }
                ),
                drones = initialDrones,
                tracers = emptyList(),
                sparks = emptyList(),
                respawnCountdown = 0,
                cameraYawDeg = 0f,
                cameraPitchDeg = 0f,
                swayX = 0f,
                swayY = 0f,
                showScoreboard = false,
                finalLeaderboard = emptyList()
            )
        }
        startGameLoop()
    }

    private fun startGameLoop() {
        loopJob?.cancel()
        loopJob = scope.launch {
            var lastNs = System.nanoTime()
            while (isActive && _ui.value.phase == MatchPhase.PLAYING) {
                delay(16L)
                val nowNs = System.nanoTime()
                val dt = ((nowNs - lastNs) / 1_000_000_000f).coerceIn(0.004f, 0.05f)
                lastNs = nowNs

                if (triggerHeld && _ui.value.weapon.isAutomatic) {
                    tryFireShot()
                }
                stepSimulation(dt)
            }
        }
    }

    private fun stepSimulation(dt: Float) {
        val current = _ui.value
        if (current.phase != MatchPhase.PLAYING) return

        // Reload progress
        var isReloading = current.isReloading
        var reloadProgress = current.reloadProgress
        var ammo = current.ammo
        if (isReloading) {
            reloadElapsed += dt
            reloadProgress = (reloadElapsed / current.weapon.reloadSeconds).coerceIn(0f, 1f)
            if (reloadProgress >= 1f) {
                isReloading = false
                reloadProgress = 0f
                ammo = current.weapon.magSize
                sfx.playReloadDone()
            }
        }

        // Decay visual kick/flashes
        val recoil = (current.recoil - dt * 6.5f).coerceAtLeast(0f)
        val muzzleFlash = (current.muzzleFlash - dt * 15f).coerceAtLeast(0f)
        var damageFlash = (current.damageFlash - dt * 2.4f).coerceAtLeast(0f)
        val swayX = current.swayX * (1f - (dt * 7f).coerceAtMost(0.9f))
        val swayY = current.swayY * (1f - (dt * 7f).coerceAtMost(0.9f))
        val hitFb = current.hitFeedback?.let { fb ->
            val rem = fb.ttl - dt
            if (rem > 0f) fb.copy(ttl = rem) else null
        }

        val tracers = current.tracers.mapNotNull { t ->
            val rem = t.life - dt * 7.5f
            if (rem > 0f) t.copy(life = rem) else null
        }
        val sparks = current.sparks.mapNotNull { s ->
            val rem = s.life - dt * 3.8f
            if (rem > 0f) s.copy(life = rem) else null
        }

        var hp = current.hp
        var phase = current.phase
        var timeRemaining = current.timeRemaining
        var killFeed = current.killFeed
        var drones = current.drones
        var respawnCountdown = current.respawnCountdown

        // Solo modes timer
        if (current.mode != GameMode.AREA_OPS) {
            soloTimerAccum += dt
            if (soloTimerAccum >= 1f) {
                soloTimerAccum -= 1f
                timeRemaining = (timeRemaining - 1).coerceAtLeast(0)
                if (timeRemaining == 0) {
                    phase = MatchPhase.VICTORY
                    sfx.playVictory()
                }
            }
        } else {
            // Sync local HP & respawn from authoritative Area Ops player list
            val me = area.players.value.firstOrNull { it.id == area.localPlayerId }
            if (me != null) {
                hp = me.hp
                respawnCountdown = if (me.hp <= 0) maxOf(1, respawnCountdown) else 0
            }
        }

        // Bot Breach AI
        if (current.mode == GameMode.BOT_BREACH && phase == MatchPhase.PLAYING) {
            val updatedDrones = drones.map { d ->
                var yaw = wrapAngle(d.yawDeg + d.strafeDir * d.strafeSpeed * dt)
                var dir = d.strafeDir
                if (Random.nextFloat() < dt * 0.35f) dir = -dir
                val bobPitch = (d.pitchDeg + (Random.nextFloat() - 0.5f) * 8f * dt).coerceIn(-18f, 18f)
                var atkCd = d.attackCooldown - dt
                var tele = d.telegraph
                val flash = (d.hitFlash - dt * 5f).coerceAtLeast(0f)

                if (atkCd <= 0.75f && atkCd > 0f) {
                    tele = (1f - atkCd / 0.75f).coerceIn(0f, 1f)
                } else if (atkCd <= 0f) {
                    // Drone shoots player
                    val relYaw = abs(angleDelta(yaw, current.cameraYawDeg))
                    if (relYaw < 75f) {
                        hp = (hp - 12).coerceAtLeast(0)
                        damageFlash = 1f
                        sfx.playDamage()
                        if (hp <= 0) {
                            phase = MatchPhase.DEFEAT
                            killFeed = prependFeed(killFeed, "DRONE ELIMINATED YOU")
                        }
                    }
                    atkCd = Random.nextFloat() * 2.2f + 2.4f
                    tele = 0f
                }
                d.copy(
                    yawDeg = yaw,
                    pitchDeg = bobPitch,
                    strafeDir = dir,
                    attackCooldown = atkCd,
                    telegraph = tele,
                    hitFlash = flash
                )
            }.toMutableList()

            if (updatedDrones.size < 4 && Random.nextFloat() < dt * 0.9f) {
                updatedDrones.add(spawnDroneAround(current.cameraYawDeg))
            }
            drones = updatedDrones
        }

        _ui.update {
            it.copy(
                phase = phase,
                hp = hp,
                ammo = ammo,
                isReloading = isReloading,
                reloadProgress = reloadProgress,
                timeRemaining = timeRemaining,
                recoil = recoil,
                muzzleFlash = muzzleFlash,
                damageFlash = damageFlash,
                swayX = swayX,
                swayY = swayY,
                hitFeedback = hitFb,
                tracers = tracers,
                sparks = sparks,
                drones = drones,
                killFeed = killFeed,
                respawnCountdown = respawnCountdown
            )
        }
    }

    private fun tryFireShot() {
        val st = _ui.value
        if (st.phase != MatchPhase.PLAYING || st.isReloading) return
        if (st.mode == GameMode.AREA_OPS && st.hp <= 0) return

        val now = System.currentTimeMillis()
        if (now - lastShotMs < st.weapon.fireIntervalMs) return
        if (st.ammo <= 0) {
            startReload()
            return
        }
        lastShotMs = now
        sfx.playShot(st.weapon)

        val originX = if (st.isAds) 0.50f else 0.72f
        val originY = if (st.isAds) 0.78f else 0.80f
        val newTracers = st.tracers.toMutableList()
        val newSparks = st.sparks.toMutableList()

        val spread = if (st.weapon == WeaponType.SHOTGUN) 0.055f else if (st.isAds) 0.006f else 0.015f
        repeat(st.weapon.pellets) {
            val tx = (0.5f + (Random.nextFloat() - 0.5f) * 2f * spread).coerceIn(0.1f, 0.9f)
            val ty = (0.5f + (Random.nextFloat() - 0.5f) * 2f * spread).coerceIn(0.1f, 0.9f)
            newTracers.add(TracerBolt(nextFxId++, originX, originY, tx, ty, st.weapon.accentHex, 1f))
        }

        var shotsHitInc = 0
        var killsInc = 0
        var hsInc = 0
        var scoreInc = 0
        var combo = st.combo
        var hitFeedback = st.hitFeedback
        var killFeed = st.killFeed
        var drones = st.drones

        when (st.mode) {
            GameMode.BOT_BREACH -> {
                val updated = drones.toMutableList()
                var bestIdx = -1
                var bestIsHead = false
                var bestDist = Float.MAX_VALUE
                var hitScreenX = 0.5f
                var hitScreenY = 0.5f

                for (i in updated.indices) {
                    val d = updated[i]
                    val proj = projectDrone(d, st.cameraYawDeg, st.cameraPitchDeg) ?: continue
                    val headR = proj.scale * 0.048f + spread
                    val bodyHalfW = proj.scale * 0.095f + spread
                    val bodyHalfH = proj.scale * 0.075f + spread
                    val headY = proj.y - proj.scale * 0.095f
                    val dHead = hypot(0.5f - proj.x, 0.5f - headY)
                    val inBody = abs(0.5f - proj.x) <= bodyHalfW && abs(0.5f - proj.y) <= bodyHalfH

                    if ((dHead <= headR || inBody) && d.dist < bestDist) {
                        bestIdx = i
                        bestIsHead = dHead <= headR
                        bestDist = d.dist
                        hitScreenX = proj.x
                        hitScreenY = if (bestIsHead) headY else proj.y
                    }
                }

                if (bestIdx >= 0) {
                    val target = updated[bestIdx]
                    val perShotDmg = if (bestIsHead) st.weapon.headshotDamage else st.weapon.damage
                    val totalDmg = if (st.weapon == WeaponType.SHOTGUN) (perShotDmg * 2.4f).toInt() else perShotDmg
                    val newHp = (target.hp - totalDmg).coerceAtLeast(0)
                    val killed = newHp == 0
                    shotsHitInc = 1
                    combo += 1
                    val pts = (if (bestIsHead) 150 else 75) + (if (killed) 100 else 0) + (combo.coerceAtMost(6) * 15)
                    scoreInc += pts
                    if (bestIsHead) hsInc += 1
                    if (killed) {
                        killsInc += 1
                        updated.removeAt(bestIdx)
                        updated.add(spawnDroneAround(st.cameraYawDeg))
                        killFeed = prependFeed(
                            killFeed,
                            if (bestIsHead) "HEADSHOT DRONE +$pts" else "DRONE DESTROYED +$pts"
                        )
                    } else {
                        updated[bestIdx] = target.copy(hp = newHp, hitFlash = 1f)
                    }
                    newSparks.add(
                        SparkBurst(
                            id = nextFxId++,
                            x = hitScreenX,
                            y = hitScreenY,
                            colorHex = if (bestIsHead) 0xFFFACC15L else 0xFFFF6B35L,
                            life = 1f
                        )
                    )
                    sfx.playHit(bestIsHead, killed)
                    hitFeedback = HitFeedback(
                        headshot = bestIsHead,
                        kill = killed,
                        label = when {
                            killed && bestIsHead -> "HEADSHOT KILL +$pts"
                            killed -> "ELIMINATED +$pts"
                            bestIsHead -> "HEADSHOT -$totalDmg"
                            else -> "HIT -$totalDmg"
                        }
                    )
                    drones = updated
                } else {
                    combo = 0
                }
            }

            GameMode.LIVE_TAG, GameMode.AREA_OPS -> {
                val hitPerson = evaluateVisionHit(st.detectedPeople, spread)
                if (hitPerson != null) {
                    val (isHead, px, py) = hitPerson
                    val dmg = if (isHead) st.weapon.headshotDamage else st.weapon.damage
                    shotsHitInc = 1
                    combo += 1
                    newSparks.add(
                        SparkBurst(
                            id = nextFxId++,
                            x = px,
                            y = py,
                            colorHex = if (isHead) 0xFFFACC15L else 0xFF38BDF8L,
                            life = 1f
                        )
                    )
                    sfx.playHit(isHead, false)
                    if (st.mode == GameMode.LIVE_TAG) {
                        val pts = if (isHead) 150 else 75
                        scoreInc += pts
                        killsInc += if (isHead) 1 else 0
                        if (isHead) hsInc += 1
                        hitFeedback = HitFeedback(isHead, isHead, if (isHead) "HEADSHOT TAG +$pts" else "BODY TAG +$pts")
                        killFeed = prependFeed(killFeed, if (isHead) "LIVE HEADSHOT +$pts" else "LIVE TAG +$pts")
                    } else {
                        area.reportShotHit(st.selectedTargetId, dmg, isHead)
                        hitFeedback = HitFeedback(isHead, false, if (isHead) "HEADSHOT -$dmg" else "TAG -$dmg")
                    }
                } else {
                    combo = 0
                }
            }
        }

        val nextAmmo = (st.ammo - 1).coerceAtLeast(0)
        _ui.update {
            it.copy(
                ammo = nextAmmo,
                shotsFired = it.shotsFired + 1,
                shotsHit = it.shotsHit + shotsHitInc,
                kills = it.kills + killsInc,
                headshots = it.headshots + hsInc,
                score = it.score + scoreInc,
                combo = combo,
                recoil = (it.recoil + if (st.weapon == WeaponType.SHOTGUN) 1.0f else 0.42f).coerceAtMost(1.4f),
                muzzleFlash = 1f,
                tracers = newTracers.takeLast(14),
                sparks = newSparks.takeLast(10),
                drones = drones,
                hitFeedback = hitFeedback,
                killFeed = killFeed
            )
        }
        if (nextAmmo == 0) startReload()
    }

    private fun evaluateVisionHit(people: List<DetectedPerson>, spread: Float): Triple<Boolean, Float, Float>? {
        val tol = 0.045f + spread
        for (p in people) {
            val headR = ((p.right - p.left) * 0.24f).coerceIn(0.055f, 0.14f) + spread
            if (hypot(0.5f - p.headX, 0.5f - p.headY) <= headR) {
                return Triple(true, p.headX, p.headY)
            }
            if (0.5f in (p.left - tol)..(p.right + tol) && 0.5f in (p.top - tol)..(p.bottom + tol)) {
                return Triple(false, 0.5f, 0.5f)
            }
        }
        return null
    }

    private fun spawnDroneAround(centerYaw: Float, spreadBias: Float? = null): BotDrone {
        val offset = spreadBias ?: ((Random.nextFloat() - 0.5f) * 110f)
        val dist = Random.nextFloat() * 3.0f + 2.4f
        return BotDrone(
            id = nextDroneId++,
            yawDeg = wrapAngle(centerYaw + offset),
            pitchDeg = (Random.nextFloat() - 0.5f) * 18f,
            dist = dist,
            strafeDir = if (Random.nextBoolean()) 1f else -1f,
            strafeSpeed = Random.nextFloat() * 14f + 10f,
            hp = 100,
            maxHp = 100,
            attackCooldown = Random.nextFloat() * 2.0f + 2.5f,
            telegraph = 0f,
            hitFlash = 0f
        )
    }

    private fun prependFeed(feed: List<String>, line: String): List<String> {
        if (line.isBlank()) return feed
        return (listOf(line) + feed).take(4)
    }

    fun dispose() {
        loopJob?.cancel()
        scope.cancel()
        area.stopAll()
    }
}

data class ProjectedDrone(val x: Float, val y: Float, val scale: Float, val relYaw: Float)

fun projectDrone(drone: BotDrone, camYaw: Float, camPitch: Float): ProjectedDrone? {
    val relYaw = angleDelta(drone.yawDeg, camYaw)
    val relPitch = drone.pitchDeg - camPitch
    if (abs(relYaw) > 48f || abs(relPitch) > 36f) return null
    val sx = 0.5f + (relYaw / 62f)
    val sy = 0.5f - (relPitch / 44f)
    val scale = (3.4f / drone.dist).coerceIn(0.45f, 1.55f)
    return ProjectedDrone(sx, sy, scale, relYaw)
}

fun wrapAngle(deg: Float): Float {
    var a = deg % 360f
    if (a > 180f) a -= 360f
    if (a < -180f) a += 360f
    return a
}

fun angleDelta(target: Float, origin: Float): Float = wrapAngle(target - origin)
