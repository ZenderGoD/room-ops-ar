package com.zendergod.roomops

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import java.util.concurrent.Executors

private val TacticalColors = darkColorScheme(
    primary = Color(0xFF38BDF8),
    secondary = Color(0xFFFACC15),
    background = Color(0xFF060B14),
    surface = Color(0xFF0F172A),
    onBackground = Color.White,
    onSurface = Color.White
)

class MainActivity : ComponentActivity(), SensorEventListener {
    private lateinit var controller: GameController
    private var sensorManager: SensorManager? = null
    private var gyroSensor: Sensor? = null
    private var lastGyroTsNs: Long = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        controller = GameController(applicationContext)
        sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        gyroSensor = sensorManager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)

        setContent {
            MaterialTheme(colorScheme = TacticalColors) {
                RoomOpsRoot(controller = controller, lifecycleOwner = this@MainActivity)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        lastGyroTsNs = 0L
        gyroSensor?.let { sensor ->
            sensorManager?.registerListener(this, sensor, SensorManager.SENSOR_DELAY_GAME)
        }
    }

    override fun onPause() {
        super.onPause()
        sensorManager?.unregisterListener(this)
        controller.setTriggerHeld(false)
    }

    override fun onDestroy() {
        super.onDestroy()
        controller.dispose()
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type != Sensor.TYPE_GYROSCOPE) return
        if (lastGyroTsNs != 0L) {
            val dt = ((event.timestamp - lastGyroTsNs) / 1_000_000_000f).coerceIn(0f, 0.05f)
            val radToDeg = 57.29578f
            // Rotate camera yaw & pitch naturally with phone movement
            val dYaw = -event.values[1] * radToDeg * dt
            val dPitch = event.values[0] * radToDeg * dt
            controller.onGyro(dYaw, dPitch)
        }
        lastGyroTsNs = event.timestamp
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}

@Composable
private fun RoomOpsRoot(controller: GameController, lifecycleOwner: LifecycleOwner) {
    val context = LocalContext.current
    val ui by controller.ui.collectAsState()
    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        )
    }
    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) {
            permissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF060B14))
    ) {
        if (hasCameraPermission) {
            CameraFeedLayer(
                lifecycleOwner = lifecycleOwner,
                isVisionActive = { controller.isVisionNeeded() },
                onPeople = { controller.onPeopleDetected(it) }
            )
        } else {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color(0xFF0B1324), Color(0xFF060B14))
                        )
                    )
            )
        }

        when (ui.phase) {
            MatchPhase.MENU -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color(0xBB060B14))
                )
                LobbyScreen(
                    controller = controller,
                    ui = ui,
                    hasCameraPermission = hasCameraPermission,
                    onRequestCamera = { permissionLauncher.launch(Manifest.permission.CAMERA) }
                )
            }

            MatchPhase.PLAYING -> {
                FpsOverlayCanvas(ui = ui)
                GameHudOverlay(controller = controller, ui = ui)
            }

            MatchPhase.VICTORY, MatchPhase.DEFEAT -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color(0xD9060B14))
                )
                ResultsScreen(controller = controller, ui = ui)
            }
        }
    }
}

@Composable
private fun CameraFeedLayer(
    lifecycleOwner: LifecycleOwner,
    isVisionActive: () -> Boolean,
    onPeople: (List<DetectedPerson>) -> Unit
) {
    val context = LocalContext.current
    val analysisExecutor = remember { Executors.newSingleThreadExecutor() }
    val tracker = remember { VisionTracker(isVisionActive, onPeople) }

    DisposableEffect(Unit) {
        onDispose {
            tracker.close()
            analysisExecutor.shutdown()
        }
    }

    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = { ctx ->
            val previewView = PreviewView(ctx).apply {
                scaleType = PreviewView.ScaleType.FILL_CENTER
            }
            val providerFuture = ProcessCameraProvider.getInstance(ctx)
            providerFuture.addListener({
                try {
                    val provider = providerFuture.get()
                    val preview = Preview.Builder().build().also {
                        it.surfaceProvider = previewView.surfaceProvider
                    }
                    val analysis = ImageAnalysis.Builder()
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                        .also { it.setAnalyzer(analysisExecutor, tracker) }
                    provider.unbindAll()
                    provider.bindToLifecycle(
                        lifecycleOwner,
                        CameraSelector.DEFAULT_BACK_CAMERA,
                        preview,
                        analysis
                    )
                } catch (_: Exception) {}
            }, ContextCompat.getMainExecutor(ctx))
            previewView
        }
    )
}

@Composable
private fun LobbyScreen(
    controller: GameController,
    ui: GameUiState,
    hasCameraPermission: Boolean,
    onRequestCamera: () -> Unit
) {
    val role by controller.area.role.collectAsState()
    val discovered by controller.area.discoveredRooms.collectAsState()
    val players by controller.area.players.collectAsState()
    val statusText by controller.area.statusText.collectAsState()
    val rttMs by controller.area.rttMs.collectAsState()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Header
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column {
                Text(
                    text = "ROOM OPS AR",
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Black,
                    letterSpacing = 2.sp,
                    color = Color.White
                )
                Text(
                    text = "Real-World Camera FPS · iOS + Android 2–8P",
                    fontSize = 12.sp,
                    color = Color(0xFF94A3B8)
                )
            }
            Surface(
                color = Color(0xFF0EA5E9).copy(alpha = 0.2f),
                shape = RoundedCornerShape(8.dp),
                border = BorderStroke(1.dp, Color(0xFF38BDF8))
            ) {
                Text(
                    text = "v1.1",
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color(0xFF38BDF8)
                )
            }
        }

        if (!hasCameraPermission) {
            Surface(
                color = Color(0xFF7F1D1D).copy(alpha = 0.7f),
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, Color(0xFFEF4444))
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(12.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Camera needed for live AR view",
                        color = Color.White,
                        fontSize = 13.sp,
                        modifier = Modifier.weight(1f)
                    )
                    Button(onClick = onRequestCamera) { Text("Allow") }
                }
            }
        }

        // Mode Picker
        Text("MODE", fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.5.sp, color = Color(0xFF94A3B8))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            GameMode.entries.forEach { mode ->
                val selected = ui.mode == mode
                Surface(
                    modifier = Modifier
                        .weight(1f)
                        .clickable { controller.selectMode(mode) },
                    shape = RoundedCornerShape(12.dp),
                    color = if (selected) Color(0xFF0EA5E9).copy(alpha = 0.24f) else Color(0xCC0F172A),
                    border = BorderStroke(
                        width = if (selected) 2.dp else 1.dp,
                        color = if (selected) Color(0xFF38BDF8) else Color(0xFF334155)
                    )
                ) {
                    Column(modifier = Modifier.padding(10.dp)) {
                        Text(
                            text = mode.title,
                            fontWeight = FontWeight.Bold,
                            fontSize = 13.sp,
                            color = Color.White,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = mode.subtitle,
                            fontSize = 10.sp,
                            color = Color(0xFF94A3B8),
                            maxLines = 2
                        )
                    }
                }
            }
        }

        // Area Ops 2–8P Local-Area Multiplayer Panel
        if (ui.mode == GameMode.AREA_OPS) {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(14.dp),
                color = Color(0xDD0F172A),
                border = BorderStroke(1.dp, Color(0xFF38BDF8).copy(alpha = 0.5f))
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "AREA RADAR · _roomops-ar._tcp",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color(0xFF38BDF8)
                        )
                        Text(
                            text = if (rttMs != null) "${rttMs}ms" else statusText,
                            fontSize = 11.sp,
                            color = Color(0xFFFACC15),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        OutlinedTextField(
                            value = ui.callsign,
                            onValueChange = { controller.setCallsign(it) },
                            label = { Text("Callsign", fontSize = 11.sp) },
                            singleLine = true,
                            enabled = role == AreaRole.IDLE,
                            modifier = Modifier.weight(1f),
                            colors = OutlinedTextFieldDefaults.colors(
                                focusedBorderColor = Color(0xFF38BDF8),
                                unfocusedBorderColor = Color(0xFF334155),
                                focusedTextColor = Color.White,
                                unfocusedTextColor = Color.White
                            )
                        )
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                text = if (ui.squadMode) "SQUADS" else "FFA",
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                color = Color.White
                            )
                            Spacer(Modifier.width(6.dp))
                            Switch(
                                checked = ui.squadMode,
                                enabled = role == AreaRole.IDLE,
                                onCheckedChange = { controller.setSquadMode(it) }
                            )
                        }
                    }

                    if (role == AreaRole.IDLE) {
                        Button(
                            onClick = { controller.hostAreaRoom() },
                            modifier = Modifier.fillMaxWidth(),
                            colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF0EA5E9))
                        ) {
                            Text("HOST 2–8P ROOM (iPhone + Android)", fontWeight = FontWeight.Bold)
                        }

                        if (discovered.isEmpty()) {
                            Text(
                                text = "Same Wi-Fi or hotspot required for iOS ↔ Android cross-play. Scanning nearby hosts…",
                                fontSize = 12.sp,
                                color = Color(0xFF94A3B8)
                            )
                        } else {
                            discovered.forEach { room ->
                                Surface(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { controller.joinAreaRoom(room) },
                                    shape = RoundedCornerShape(10.dp),
                                    color = Color(0xFF1E293B),
                                    border = BorderStroke(1.dp, Color(0xFF38BDF8).copy(alpha = 0.45f))
                                ) {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(horizontal = 12.dp, vertical = 10.dp),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Column {
                                            Text(room.name, fontWeight = FontWeight.Bold, color = Color.White, fontSize = 14.sp)
                                            Text("${room.modeText} · ${room.playerCountText}", fontSize = 11.sp, color = Color(0xFF94A3B8))
                                        }
                                        Text("JOIN", fontWeight = FontWeight.Black, color = Color(0xFF38BDF8), fontSize = 13.sp)
                                    }
                                }
                            }
                        }
                    } else {
                        // Connected roster
                        Text(
                            text = "SQUAD ROSTER (${players.size}/${AreaConstants.MAX_PLAYERS})",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color(0xFF94A3B8)
                        )
                        players.forEach { p ->
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(Color(0xFF1E293B))
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(
                                    text = p.name + if (p.id == controller.area.localPlayerId) " (You)" else "",
                                    color = Color.White,
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 13.sp
                                )
                                Text(
                                    text = buildString {
                                        if (p.isHost) append("HOST · ")
                                        append(p.team.label)
                                    },
                                    color = if (p.isHost) Color(0xFFFACC15) else Color(0xFF38BDF8),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            OutlinedButton(
                                onClick = { controller.leaveAreaRoom() },
                                modifier = Modifier.weight(1f)
                            ) {
                                Text("LEAVE")
                            }
                            if (role == AreaRole.HOSTING) {
                                Button(
                                    onClick = { controller.deploy() },
                                    modifier = Modifier.weight(1.6f),
                                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF22C55E))
                                ) {
                                    Text("START MATCH", fontWeight = FontWeight.Black, color = Color.Black)
                                }
                            } else {
                                Surface(
                                    modifier = Modifier.weight(1.6f),
                                    shape = RoundedCornerShape(10.dp),
                                    color = Color(0xFF1E293B)
                                ) {
                                    Text(
                                        text = "Waiting for host…",
                                        modifier = Modifier.padding(12.dp),
                                        textAlign = TextAlign.Center,
                                        color = Color(0xFFFACC15),
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.Bold
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // Weapon Picker
        Text("LOADOUT", fontSize = 11.sp, fontWeight = FontWeight.Bold, letterSpacing = 1.5.sp, color = Color(0xFF94A3B8))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            WeaponType.entries.forEach { w ->
                val selected = ui.weapon == w
                val accent = Color(w.accentHex)
                Surface(
                    modifier = Modifier
                        .weight(1f)
                        .clickable { controller.selectWeapon(w) },
                    shape = RoundedCornerShape(12.dp),
                    color = if (selected) accent.copy(alpha = 0.22f) else Color(0xCC0F172A),
                    border = BorderStroke(
                        width = if (selected) 2.dp else 1.dp,
                        color = if (selected) accent else Color(0xFF334155)
                    )
                ) {
                    Column(modifier = Modifier.padding(10.dp)) {
                        Text(w.title, fontWeight = FontWeight.Black, fontSize = 14.sp, color = Color.White)
                        Text(w.subtitle, fontSize = 10.sp, color = Color(0xFF94A3B8))
                        Spacer(Modifier.height(4.dp))
                        Text("DMG ${w.damage} · MAG ${w.magSize}", fontSize = 10.sp, color = accent, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }

        if (ui.mode != GameMode.AREA_OPS) {
            Button(
                onClick = { controller.deploy() },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(54.dp),
                shape = RoundedCornerShape(14.dp),
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF38BDF8))
            ) {
                Text(
                    text = "DEPLOY · ${ui.mode.title.uppercase()}",
                    fontSize = 16.sp,
                    fontWeight = FontWeight.Black,
                    letterSpacing = 1.2.sp,
                    color = Color(0xFF060B14)
                )
            }
        }
    }
}

@Composable
private fun GameHudOverlay(controller: GameController, ui: GameUiState) {
    val areaPlayers by controller.area.players.collectAsState()
    val rttMs by controller.area.rttMs.collectAsState()

    Box(modifier = Modifier.fillMaxSize()) {
        // Red damage edge vignette
        if (ui.damageFlash > 0.02f) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .border(
                        width = (18 * ui.damageFlash).dp,
                        color = Color(0xFFEF4444).copy(alpha = (ui.damageFlash * 0.7f).coerceIn(0f, 0.7f))
                    )
            )
        }

        // Dynamic tactical crosshair + hit feedback at exact screen center
        Box(modifier = Modifier.align(Alignment.Center), contentAlignment = Alignment.Center) {
            val gap = ((if (ui.isAds) 6f else 13f) + ui.recoil * 16f).dp
            val accent = Color(ui.weapon.accentHex)
            Box(
                modifier = Modifier
                    .size(gap * 2 + 12.dp)
                    .border(
                        width = if (ui.isAds) 1.5.dp else 2.dp,
                        color = if (ui.hitFeedback != null) Color(0xFFFACC15) else accent.copy(alpha = 0.85f),
                        shape = CircleShape
                    )
            )
            Box(
                modifier = Modifier
                    .size(5.dp)
                    .clip(CircleShape)
                    .background(if (ui.hitFeedback?.headshot == true) Color(0xFFFACC15) else Color.White)
            )
            ui.hitFeedback?.let { fb ->
                Text(
                    text = fb.label,
                    modifier = Modifier.padding(top = 66.dp),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Black,
                    color = when {
                        fb.headshot -> Color(0xFFFACC15)
                        fb.kill -> Color(0xFF22C55E)
                        else -> Color.White
                    }
                )
            }
        }

        // Top HUD bar
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .safeDrawingPadding()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                // Left: Exit + Timer + HP
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Surface(
                        modifier = Modifier.clickable { controller.returnToMenu() },
                        shape = RoundedCornerShape(8.dp),
                        color = Color(0xAA0F172A),
                        border = BorderStroke(1.dp, Color(0xFF475569))
                    ) {
                        Text(
                            text = "EXIT",
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White
                        )
                    }
                    Surface(
                        shape = RoundedCornerShape(8.dp),
                        color = Color(0xAA0F172A)
                    ) {
                        val mins = ui.timeRemaining / 60
                        val secs = ui.timeRemaining % 60
                        Text(
                            text = "%d:%02d  ·  HP %d".format(mins, secs, ui.hp),
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            fontFamily = FontFamily.Monospace,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (ui.hp > 35) Color(0xFF22C55E) else Color(0xFFEF4444)
                        )
                    }
                }

                // Center/Right: Scoreboard or Score + Weapon Switch
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (ui.mode == GameMode.AREA_OPS) {
                        Surface(
                            modifier = Modifier.clickable { controller.toggleScoreboard() },
                            shape = RoundedCornerShape(8.dp),
                            color = Color(0xAA0F172A),
                            border = BorderStroke(1.dp, Color(0xFF38BDF8))
                        ) {
                            Text(
                                text = "${areaPlayers.size}/8" + (rttMs?.let { " · ${it}ms" } ?: ""),
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                color = Color(0xFF38BDF8)
                            )
                        }
                    } else {
                        Surface(
                            shape = RoundedCornerShape(8.dp),
                            color = Color(0xAA0F172A)
                        ) {
                            Text(
                                text = "K ${ui.kills} · ${ui.score}",
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                fontFamily = FontFamily.Monospace,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                color = Color(0xFFFACC15)
                            )
                        }
                    }

                    Surface(
                        modifier = Modifier.clickable { controller.cycleWeapon() },
                        shape = RoundedCornerShape(8.dp),
                        color = Color(ui.weapon.accentHex).copy(alpha = 0.25f),
                        border = BorderStroke(1.dp, Color(ui.weapon.accentHex))
                    ) {
                        Text(
                            text = ui.weapon.title,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Black,
                            color = Color.White
                        )
                    }
                }
            }

            // Area Ops target rival chips (for 3–8 player rooms)
            if (ui.mode == GameMode.AREA_OPS) {
                val rivals = areaPlayers.filter { it.id != controller.area.localPlayerId }
                if (rivals.size > 1) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        rivals.take(4).forEach { rival ->
                            val picked = ui.selectedTargetId == rival.id
                            Surface(
                                modifier = Modifier.clickable {
                                    controller.selectTarget(if (picked) null else rival.id)
                                },
                                shape = RoundedCornerShape(16.dp),
                                color = if (picked) Color(0xFFEF4444) else Color(0x990F172A),
                                border = BorderStroke(1.dp, if (picked) Color.White else Color(0xFF475569))
                            ) {
                                Text(
                                    text = "${rival.name.take(8)} ${rival.hp}",
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = Color.White
                                )
                            }
                        }
                    }
                }
            }

            // Kill feed
            ui.killFeed.take(3).forEach { line ->
                Text(
                    text = line,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White.copy(alpha = 0.9f),
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .background(Color(0x88060B14))
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                )
            }
        }

        // Respawn overlay in Area Ops
        if (ui.mode == GameMode.AREA_OPS && ui.hp <= 0) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color(0x997F1D1D)),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text("ELIMINATED", fontSize = 30.sp, fontWeight = FontWeight.Black, color = Color.White)
                    Text("Respawning in ${ui.respawnCountdown}s…", fontSize = 15.sp, color = Color(0xFFFACC15))
                }
            }
        }

        // Bottom controls bar
        Row(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .safeDrawingPadding()
                .padding(horizontal = 18.dp, vertical = 16.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.Bottom
        ) {
            // Left: AIM + RELOAD
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(
                    modifier = Modifier
                        .size(58.dp)
                        .clip(CircleShape)
                        .background(if (ui.isAds) Color(0xFF38BDF8) else Color(0xAA0F172A))
                        .border(2.dp, Color(0xFF38BDF8), CircleShape)
                        .clickable { controller.toggleAds() },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = "AIM",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Black,
                        color = if (ui.isAds) Color(0xFF060B14) else Color.White
                    )
                }
                Box(
                    modifier = Modifier
                        .size(58.dp)
                        .clip(CircleShape)
                        .background(Color(0xAA0F172A))
                        .border(2.dp, Color(0xFFFACC15), CircleShape)
                        .clickable { controller.startReload() },
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = if (ui.isReloading) "${(ui.reloadProgress * 100).toInt()}%" else "RLD",
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Black,
                        color = Color(0xFFFACC15)
                    )
                }
            }

            // Center: Ammo readout
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = Color(0xBB0F172A),
                border = BorderStroke(1.dp, Color(0xFF334155))
            ) {
                Column(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Text(
                        text = if (ui.isReloading) "RELOADING" else "${ui.ammo} / ${ui.weapon.magSize}",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Black,
                        color = if (ui.ammo <= 4) Color(0xFFEF4444) else Color.White
                    )
                    Text(ui.weapon.title, fontSize = 10.sp, color = Color(ui.weapon.accentHex), fontWeight = FontWeight.Bold)
                }
            }

            // Right: Hold-to-fire tactical trigger
            Box(
                modifier = Modifier
                    .size(84.dp)
                    .clip(CircleShape)
                    .background(Color(0xCCEF4444))
                    .border(3.dp, Color.White, CircleShape)
                    .pointerInput(Unit) {
                        awaitEachGesture {
                            awaitFirstDown(requireUnconsumed = false)
                            controller.setTriggerHeld(true)
                            waitForUpOrCancellation()
                            controller.setTriggerHeld(false)
                        }
                    },
                contentAlignment = Alignment.Center
            ) {
                Text("FIRE", fontSize = 16.sp, fontWeight = FontWeight.Black, color = Color.White, letterSpacing = 1.sp)
            }
        }

        // Mid-match Scoreboard overlay
        if (ui.showScoreboard && ui.mode == GameMode.AREA_OPS) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color(0xCC060B14))
                    .clickable { controller.toggleScoreboard() },
                contentAlignment = Alignment.Center
            ) {
                Surface(
                    modifier = Modifier
                        .fillMaxWidth(0.9f)
                        .padding(16.dp),
                    shape = RoundedCornerShape(16.dp),
                    color = Color(0xFF0F172A),
                    border = BorderStroke(1.dp, Color(0xFF38BDF8))
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text("AREA SCOREBOARD", fontWeight = FontWeight.Black, fontSize = 16.sp, color = Color(0xFF38BDF8))
                        LeaderboardRows(areaPlayers, controller.area.localPlayerId)
                        Text("Tap anywhere to resume", fontSize = 11.sp, color = Color(0xFF94A3B8), textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
        }
    }
}

@Composable
private fun ResultsScreen(controller: GameController, ui: GameUiState) {
    val isVictory = ui.phase == MatchPhase.VICTORY
    Column(
        modifier = Modifier
            .fillMaxSize()
            .safeDrawingPadding()
            .verticalScroll(rememberScrollState())
            .padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Spacer(Modifier.height(16.dp))
        Text(
            text = if (isVictory) "VICTORY" else "MATCH OVER",
            fontSize = 36.sp,
            fontWeight = FontWeight.Black,
            letterSpacing = 3.sp,
            color = if (isVictory) Color(0xFFFACC15) else Color(0xFFEF4444)
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            StatTile("SCORE", "${ui.score}", Modifier.weight(1f))
            StatTile("KILLS", "${ui.kills}", Modifier.weight(1f))
            StatTile("HEADSHOTS", "${ui.headshots}", Modifier.weight(1f))
            StatTile("ACC", "${ui.accuracyPercent}%", Modifier.weight(1f))
        }

        if (ui.finalLeaderboard.isNotEmpty()) {
            Surface(
                modifier = Modifier.fillMaxWidth(),
                shape = RoundedCornerShape(14.dp),
                color = Color(0xFF0F172A),
                border = BorderStroke(1.dp, Color(0xFF334155))
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("FINAL STANDINGS", fontSize = 12.sp, fontWeight = FontWeight.Bold, color = Color(0xFF38BDF8))
                    LeaderboardRows(ui.finalLeaderboard, controller.area.localPlayerId)
                }
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            OutlinedButton(
                onClick = { controller.returnToMenu() },
                modifier = Modifier.weight(1f).height(50.dp)
            ) {
                Text("LOBBY", fontWeight = FontWeight.Bold)
            }
            if (ui.mode != GameMode.AREA_OPS || controller.area.role.value == AreaRole.HOSTING) {
                Button(
                    onClick = { controller.deploy() },
                    modifier = Modifier.weight(1.4f).height(50.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF38BDF8))
                ) {
                    Text("PLAY AGAIN", fontWeight = FontWeight.Black, color = Color(0xFF060B14))
                }
            }
        }
    }
}

@Composable
private fun StatTile(label: String, value: String, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier,
        shape = RoundedCornerShape(12.dp),
        color = Color(0xFF0F172A),
        border = BorderStroke(1.dp, Color(0xFF334155))
    ) {
        Column(
            modifier = Modifier.padding(10.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Text(value, fontSize = 20.sp, fontWeight = FontWeight.Black, color = Color.White)
            Text(label, fontSize = 10.sp, color = Color(0xFF94A3B8), fontWeight = FontWeight.Bold)
        }
    }
}

@Composable
private fun LeaderboardRows(players: List<AreaPlayer>, localId: String) {
    val sorted = players.sortedWith(compareByDescending<AreaPlayer> { it.score }.thenByDescending { it.kills })
    sorted.forEachIndexed { idx, p ->
        val isMe = p.id == localId
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .background(if (isMe) Color(0xFF0EA5E9).copy(alpha = 0.25f) else Color(0xFF1E293B))
                .padding(horizontal = 10.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "#${idx + 1} ${p.name}" + if (isMe) " (You)" else "",
                fontWeight = if (isMe) FontWeight.Black else FontWeight.SemiBold,
                color = Color.White,
                fontSize = 13.sp
            )
            Text(
                text = "${p.kills}K / ${p.deaths}D · ${p.score}pts",
                fontFamily = FontFamily.Monospace,
                color = Color(0xFFFACC15),
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold
            )
        }
    }
}
